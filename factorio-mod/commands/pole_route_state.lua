-- AI Companion -- the state of one pole route search (commands/pole_route.lua): made from
-- the parameters of /fac_pole_route_start (each checked, an error named), and ended with
-- its reason. Also the tile key and the constants the search and its parameters share, and the
-- dangers its spots lay in.
local landfill_tile = require("commands.landfill_tile")
local hold_refusal = require("commands.task_pool_hold_refusal")
local step_cause = require("commands.step_cause")

local M = {}

M.HOP_MARGIN = 0.1 -- a hop stays this far inside the wire reach
M.DEADLINE_UNITS = 80000 -- budget units a search itself got at most ("deadline";
-- a start seeded, a node expanded or a dead label popped)
local STRIDE_BIG = 4 -- a 2x2 pole's spots: every STRIDE_BIG-th tile each way
local MAX_POLES = 120 -- poles of a route at most unless the caller says
local RESOURCE_COST = 0.5 -- added poles' worth for a spot on a resource tile
local KB, KW = 1048576, 2097152 -- a tile's numeric key: (x + KB) * KW + (y + KB)
local MAX_KEEP_OFF = 64 -- a search's own kept-off boxes at most (one RCON command line)

function M.key(x, y)
  return (x + KB) * KW + (y + KB)
end
local key = M.key

-- A number of a parameter: nil when absent, false when not a number in [lo, inf).
local function num_param(v, lo)
  if v == nil then
    return nil
  end
  local n = tonumber(v)
  return n and n >= lo and n or false
end

-- A position {x, y} on the map (within the tile keys' range), or nil.
local function xy(t)
  if type(t) ~= "table" then
    return nil
  end
  local x, y = tonumber(t[1]), tonumber(t[2])
  if x and y and math.abs(x) < 1000000 and math.abs(y) < 1000000 then
    return x, y
  end
end

-- The goal's kind ("pole" or "supply") and point, or nil and an error.
local function goal_of(p)
  if type(p) ~= "table" or type(p.goal) ~= "table" then
    return nil, "no goal"
  end
  local kind = p.goal.pole ~= nil and "pole" or "supply"
  local gx, gy = xy(p.goal[kind])
  if not gx then
    return nil, "goal needs pole = {x, y} or supply = {x, y}"
  end
  return kind, gx, gy
end

-- The route's pole: its name, size (1 or 2 tiles) and wire reach, or nil and an error.
local function pole_of(p)
  local name = p.pole or "small-electric-pole"
  local proto = type(name) == "string" and prototypes.entity[name]
  if not proto or proto.type ~= "electric-pole" then
    return nil, "not a pole: " .. tostring(name)
  end
  -- a route's spots: a 1x1 pole's tile, or a 2x2 pole's top-left tile (its centre on
  -- the tile corner: +1) -- every tile of it checked (a big pole for long lines:
  -- factorio-ai docs/iron_outpost.md, 32-tile wire)
  local size = proto.tile_width
  if proto.tile_height ~= size or (size ~= 1 and size ~= 2) then
    return nil, "not a 1x1 or 2x2 pole: " .. name
  end
  return name, size, proto.get_max_wire_distance()
end

-- How near a route's last pole must come to the goal, or nil and an error.
local function reach_of(p, kind, wire)
  -- (a wire spans the shorter of its two poles' reaches: a big pole's last hop to a
  -- small goal pole is the goal's reach -- review; goal.wire for a goal of another kind,
  -- else a small pole's)
  local goal_wire = tonumber(p.goal.wire) or prototypes.entity["small-electric-pole"].get_max_wire_distance()
  local reach = math.min(wire, goal_wire) - M.HOP_MARGIN
  if kind == "supply" then
    reach = tonumber(p.goal.reach)
    if not reach or reach <= 0 then
      return nil, "a supply goal needs reach > 0"
    end
  end
  return reach
end

-- The places of the poles of a plant being built (p.from.to_come: {{x, y}, ...}) booked in
-- s.to_come, none ever taken by the route; an error, or nil.
local function to_come_into(s, p)
  local places = type(p.from) == "table" and p.from.to_come or {}
  if type(places) ~= "table" then
    return "from.to_come: {{x, y}, ...}"
  end
  for _, place in ipairs(places) do
    local x, y = xy(place)
    if not x then
      return "from.to_come: {{x, y}, ...}, each on the map"
    end
    s.to_come[#s.to_come + 1] = { x, y }
    s.avoid[key(math.floor(x), math.floor(y))] = true
  end
  return nil
end

-- The named start pole {x, y} (nil: the plant's poles), or false and an error.
local function from_of(p)
  if p.from == nil then
    return nil
  end
  if type(p.from) ~= "table" then
    return false, "from: {pole = {x, y}} or {plant = true}"
  end
  if p.from.pole ~= nil then
    local fx, fy = xy(p.from.pole)
    if not fx then
      return false, "from.pole needs {x, y}"
    end
    return { fx, fy }
  elseif p.from.plant ~= true then
    return false, "from: {pole = {x, y}} or {plant = true}"
  end
  return nil
end

-- The search's limits max_poles, resource_cost, units_max (each nil when absent), or an
-- error as the fourth value.
local function limits_of(p)
  local max_poles, rcost = num_param(p.max_poles, 1), num_param(p.resource_cost, 0)
  if max_poles == false then
    return nil, nil, nil, "max_poles must be a number >= 1"
  end
  if rcost == false then
    return nil, nil, nil, "resource_cost must be a number >= 0"
  end
  local units_max = num_param(p.units_max, 1)
  if units_max == false then
    return nil, nil, nil, "units_max must be a number >= 1"
  end
  return max_poles, rcost, units_max
end

-- The avoided tiles of `p` booked in s.avoid; an error, or nil.
local function avoid_into(s, p)
  if p.avoid ~= nil and type(p.avoid) ~= "table" then
    return "avoid: {{x, y}, ...}"
  end
  for _, t in pairs(p.avoid or {}) do
    local ax, ay = xy(t)
    if not ax then
      return "avoid: {{x, y}, ...}, each on the map"
    end
    s.avoid[key(math.floor(ax), math.floor(ay))] = true
  end
  return nil
end

-- A search's own kept-off boxes (p.keep_off: {{x1, y1, x2, y2}, ...}, each corner on the
-- map, at most MAX_KEEP_OFF): the ground no pole of this search takes, beside the shared
-- keep-off register -- the register is read each pass, so a box of one search set there
-- for its whole run would bar every other search too.
local function keep_off_into(s, p)
  if p.keep_off == nil then
    return nil
  end
  if type(p.keep_off) ~= "table" or #p.keep_off > MAX_KEEP_OFF then
    return "keep_off: {{x1, y1, x2, y2}, ...}, at most " .. MAX_KEEP_OFF
  end
  for _, b in ipairs(p.keep_off) do
    local x1, y1 = xy(type(b) == "table" and { b[1], b[2] } or nil)
    local x2, y2 = xy(type(b) == "table" and { b[3], b[4] } or nil)
    if not (x1 and x2) then
      return "keep_off: {{x1, y1, x2, y2}, ...}, each corner on the map"
    end
    s.keep_off[#s.keep_off + 1] = { math.min(x1, x2), math.min(y1, y2), math.max(x1, x2), math.max(y1, y2) }
  end
  return nil
end

-- The ground no pole of the search takes, and the places its start's poles come to; an error, or nil.
local function ground_into(s, p)
  return avoid_into(s, p) or keep_off_into(s, p) or to_come_into(s, p)
end

-- A new search's state from its parameters, or nil and an error.
function M.new_search(p)
  local kind, gx, gy = goal_of(p)
  if not kind then
    return nil, gx
  end
  local name, size, wire = pole_of(p)
  if not name then
    return nil, size
  end
  local reach, rerr = reach_of(p, kind, wire)
  if not reach then
    return nil, rerr
  end
  local from, ferr = from_of(p)
  if from == false then
    return nil, ferr
  end
  local max_poles, rcost, units_max, lerr = limits_of(p)
  if lerr then
    return nil, lerr
  end
  local s = {
    goal = { gx, gy },
    kind = kind,
    name = name,
    wire = wire,
    hop = wire - M.HOP_MARGIN,
    size = size,
    off = size / 2,
    -- (a big pole's spots on a lattice of STRIDE_BIG tiles: its 32-tile wire
    -- needs no tile-exact spot, and the whole-tile search round a lake ran out
    -- of nodes -- factorio-ai probe_pole_line_2026_11_18)
    -- (a supply goal: whole tiles -- its point may lie between lattice centres,
    -- review)
    stride = (size == 2 and kind == "pole") and STRIDE_BIG or 1,
    reach = reach,
    from = from,
    to_come = {},
    max_poles = math.floor(max_poles or MAX_POLES),
    rcost = rcost or RESOURCE_COST,
    avoid = {},
    keep_off = {},
    heap = {},
    nodes = {},
    labels = {},
    dead = {},
    free = {},
    seeded = 0,
    worked = 0,
    units = 0,
    expanded = 0,
    -- water filled under a pole (P35): once landfill is researched; the spots on it wait here until
    -- dry ground gives no route
    fill = landfill_tile.open(game.forces.player),
    wet = {},
    units_max = units_max and math.min(math.floor(units_max), M.DEADLINE_UNITS),
    status = "running",
    seen_tick = game.tick,
  }
  local aerr = ground_into(s, p)
  if aerr then
    return nil, aerr
  end
  -- the goal pole's own spot (a pole planned there) is never a route's
  if kind == "pole" then
    s.avoid[key(math.floor(gx), math.floor(gy))] = true
  end
  return s
end

-- Whether the pole's `centre` lies in a danger: counted in the search `s`, the first one kept as its
-- cause (step_cause.lua) -- a route none was found for names it, its danger's end frees it (P28).
function M.in_danger(surf, s, centre)
  local why, danger = hold_refusal.place_danger(surf.index, centre)
  if not why then
    return false
  end
  s.danger = (s.danger or 0) + 1
  s.cause = s.cause or step_cause.danger(step_cause.IN_IT, centre, danger)
  return true
end

-- The search ended: its reason, route and start kept, its working state dropped.
function M.finish(s, reason, route, start)
  s.status, s.reason, s.route, s.start = "done", reason, route or {}, start
  s.heap, s.nodes, s.labels, s.dead, s.free, s.wet = nil, nil, nil, nil, nil, nil
  s.avoid, s.starts = nil, nil
  s.done_tick = game.tick
end

return M
