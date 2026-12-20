-- The nest book (factorio-ai docs/combat.md 3.5; P28: what the program knows of the map is only
-- what was seen -- an enemy base on the unseen map is never read). Every spawner and worm in a
-- chunk the companions, the radars or a player saw (commands/seen_map.lua: each newly seen chunk
-- is looked into once), an expansion base built where it is in sight now (on_biter_base_built;
-- elsewhere it is found when its chunk is seen next), a structure dropped when it is destroyed
-- in any way (on_object_destroyed). Kept per surface and chunk, with an index by unit:
--   storage.nest_book[surface index]["cx,cy"][unit_number] = {unit, name, type, x, y, seen}
--   storage.nest_units[unit_number] = {surface index, "cx,cy"}
-- Read grouped into nests (structures within NEST_GAP tiles of one another), and by the scout's
-- spiral: a waypoint keeps off a seen spawner by SPAWNER_KEEP, off a seen worm by its range +
-- WORM_MARGIN.
--
-- /fac_nests [surface_index]  -> {structures, nests = {{x, y, x1, y1, x2, y2 (its structures'
--                                box), spawners, worms, kinds = {[name] = count}, reach (largest
--                                keep-off), danger (largest combat_numbers.danger: the siting
--                                rule's), seen (first tick), pollution, units (its structures'
--                                unit numbers, ascending: the nest's identity while any stands)}}}
-- danger_at(si, p)             -> the seen structure whose danger p lies within, or nil
-- members(si, p)               -> the structure records of the nest at point p (nest_clear.lua)
local u = require("commands.init")
local seen_map = require("commands.seen_map")
local numbers = require("commands.combat_numbers")

local M = {}

M.NEST_GAP = 16 -- tiles between two structures of one nest
M.SPAWNER_KEEP = 16 -- tiles a waypoint keeps from a seen spawner
M.WORM_MARGIN = 8 -- tiles beyond a seen worm's range a waypoint keeps
M.NEAR_CHUNKS = 2 -- chunks round a point looked into: a keep-off up to 64 tiles
M.SCAN_CHUNKS = 64 -- newly seen chunks looked into a look
M.EVERY = 15 -- ticks between two looks
local STRUCTURES = { "unit-spawner", "turret" }
local IS_STRUCTURE = { ["unit-spawner"] = true, turret = true }
local ENEMY = "enemy"

local function chunk_key(x, y)
  return math.floor(x / 32) .. "," .. math.floor(y / 32)
end

-- The book made for a save that has none (a new game, or one made before the book): every
-- chunk seen so far queued to be looked into.
function M.ensure()
  storage.nest_units = storage.nest_units or {}
  if storage.nest_book then
    return
  end
  storage.nest_book = {}
  storage.seen_new = storage.seen_new or {}
  for si, seen in pairs(storage.seen_chunks or {}) do
    for key in pairs(seen) do
      storage.seen_new[#storage.seen_new + 1] = { si, key }
    end
  end
end

-- The book of surface `si`.
function M.book(si)
  M.ensure()
  storage.nest_book[si] = storage.nest_book[si] or {}
  return storage.nest_book[si]
end

-- Whether `e` is an enemy structure the book keeps.
local function is_nest_part(e)
  return e ~= nil and e.valid and e.unit_number ~= nil and IS_STRUCTURE[e.type] and e.force.name == ENEMY
end

-- Structure `e` booked (seen first at `tick`; a structure booked already keeps its first sight),
-- registered so its destruction of any kind takes it out.
local function enter(e, tick)
  local book = M.book(e.surface.index)
  local key = chunk_key(e.position.x, e.position.y)
  book[key] = book[key] or {}
  if book[key][e.unit_number] then
    return
  end
  book[key][e.unit_number] = {
    unit = e.unit_number,
    name = e.name,
    type = e.type,
    x = e.position.x,
    y = e.position.y,
    seen = tick,
  }
  storage.nest_units[e.unit_number] = { e.surface.index, key }
  script.register_on_object_destroyed(e)
end

-- The enemy structures in chunk `key` of surface `si` booked.
local function look_into(si, key)
  local surface = game.surfaces[si]
  local cx, cy = key:match("^(%-?%d+),(%-?%d+)$")
  if not (surface and cx) then
    return
  end
  local x, y = tonumber(cx) * 32, tonumber(cy) * 32
  local area = { { x, y }, { x + 32, y + 32 } }
  for _, e in pairs(surface.find_entities_filtered({ area = area, force = ENEMY, type = STRUCTURES })) do
    enter(e, game.tick)
  end
end

function M.tick()
  if game.tick % M.EVERY ~= 0 then
    return
  end
  M.ensure()
  local new = storage.seen_new
  for _ = 1, M.SCAN_CHUNKS do
    local item = new and table.remove(new)
    if not item then
      return
    end
    look_into(item[1], item[2])
  end
end

-- on_biter_base_built: a new structure booked only where it is in sight now (P28: no one
-- watching, it is found when its chunk is seen next).
function M.on_base_built(ev)
  local e = ev.entity
  if is_nest_part(e) and seen_map.in_sight(e.surface, e.position.x, e.position.y) then
    enter(e, game.tick)
  end
end

-- on_object_destroyed (control.lua dispatches): a booked structure gone, however, leaves the book.
function M.on_destroyed(ev)
  local where = ev.useful_id and storage.nest_units and storage.nest_units[ev.useful_id]
  if not where then
    return
  end
  storage.nest_units[ev.useful_id] = nil
  local book = M.book(where[1])
  local chunk = book[where[2]]
  if chunk then
    chunk[ev.useful_id] = nil
    if next(chunk) == nil then
      book[where[2]] = nil
    end
  end
end

-- Tiles a waypoint keeps from structure `rec`: a worm's range + WORM_MARGIN, a spawner's SPAWNER_KEEP.
function M.keep_off(rec)
  local proto = prototypes.entity[rec.name]
  local attack = rec.type == "turret" and proto and proto.attack_parameters
  return attack and attack.range + M.WORM_MARGIN or M.SPAWNER_KEEP
end

-- Every booked structure in the chunks within `span` chunks of (x, y) on surface `si`, given to `visit`.
local function each_near(si, x, y, span, visit)
  local book = storage.nest_book and storage.nest_book[si]
  if not book then
    return
  end
  local cx, cy = math.floor(x / 32), math.floor(y / 32)
  for dx = -span, span do
    for dy = -span, span do
      for _, rec in pairs(book[(cx + dx) .. "," .. (cy + dy)] or {}) do
        visit(rec)
      end
    end
  end
end

-- The nearest seen structure (up to NEAR_CHUNKS chunks away) that point `p` on surface `si` lies
-- within `reach(rec)` tiles of, or nil.
function M.within(si, p, reach)
  local nearest, best = nil, math.huge
  each_near(si, p.x, p.y, M.NEAR_CHUNKS, function(rec)
    local distance = u.distance(p, rec)
    if distance <= reach(rec) and distance < best then
      nearest, best = rec, distance
    end
  end)
  return nearest
end

-- The nearest seen structure on surface `si` whose danger (combat_numbers.danger: the siting
-- rule's) point `p` lies within, or nil.
function M.danger_at(si, p)
  return M.within(si, p, function(rec)
    return numbers.danger(rec.name)
  end)
end

-- Whether point `p` on surface `si` lies within the keep-off of a seen structure.
function M.near(si, p)
  return M.within(si, p, M.keep_off) ~= nil
end

-- The nest of `first`: every structure linked to it by steps of at most NEST_GAP tiles.
local function gather(si, first, taken)
  local members, open = {}, { first }
  taken[first.unit] = true
  while #open > 0 do
    local rec = table.remove(open)
    members[#members + 1] = rec
    each_near(si, rec.x, rec.y, 1, function(other)
      if not taken[other.unit] and u.distance(rec, other) <= M.NEST_GAP then
        taken[other.unit] = true
        open[#open + 1] = other
      end
    end)
  end
  return members
end

-- The structures of the nest one of whose structures lies within NEST_GAP of point `p` on
-- surface `si` (the nearest such), or nil.
function M.members(si, p)
  local first = M.within(si, p, function()
    return M.NEST_GAP
  end)
  return first and gather(si, first, {}) or nil
end

-- One nest's summary.
local function summary(surface, members)
  local out =
    { x = 0, y = 0, spawners = 0, worms = 0, kinds = {}, reach = 0, danger = 0, seen = math.huge, units = {} }
  out.x1, out.y1, out.x2, out.y2 = math.huge, math.huge, -math.huge, -math.huge
  for _, rec in ipairs(members) do
    out.x, out.y = out.x + rec.x / #members, out.y + rec.y / #members
    out.x1, out.y1 = math.min(out.x1, rec.x), math.min(out.y1, rec.y)
    out.x2, out.y2 = math.max(out.x2, rec.x), math.max(out.y2, rec.y)
    out.danger = math.max(out.danger, numbers.danger(rec.name))
    if rec.type == "unit-spawner" then
      out.spawners = out.spawners + 1
    else
      out.worms = out.worms + 1
    end
    out.kinds[rec.name] = (out.kinds[rec.name] or 0) + 1
    out.reach = math.max(out.reach, M.keep_off(rec))
    out.seen = math.min(out.seen, rec.seen)
    out.units[#out.units + 1] = rec.unit
  end
  table.sort(out.units)
  out.pollution = surface and surface.get_pollution({ out.x, out.y }) or 0
  return out
end

-- The nests of surface `si` and the number of structures booked.
function M.nests(si)
  local nests, taken, count = {}, {}, 0
  local surface = game.surfaces[si]
  for _, chunk in pairs(M.book(si)) do
    for _, rec in pairs(chunk) do
      count = count + 1
      if not taken[rec.unit] then
        nests[#nests + 1] = summary(surface, gather(si, rec, taken))
      end
    end
  end
  table.sort(nests, function(a, b)
    return a.x < b.x or (a.x == b.x and a.y < b.y)
  end)
  return nests, count
end

commands.add_command("fac_nests", nil, function(cmd)
  u.safe_command(function()
    local si = tonumber(u.words(cmd.parameter)[1]) or 1
    local nests, count = M.nests(si)
    u.json_response({ surface = si, structures = count, nests = nests })
  end)
end)

return M
