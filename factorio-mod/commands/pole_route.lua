-- AI Companion -- pole routes planned by the mod (factorio-ai docs/power_lines.md, design
-- 1-2 and 5; Zdendys's decision 9: the mod connects a new production itself, never
-- where a planned building stands).
--
-- A route search is not tied to a companion: a queue of its own (storage.pole_routes by
-- id), worked in turn on the mod's nth tick -- each search its share of
-- EXPAND_PER_PASS expansions a pass --, its whole state (open heap, labels, the
-- placeability cache) in storage, so a save during a search loads with it. It plans,
-- it lays nothing: Python lays the route as a plan of small poles.
--
-- A* over pole spots (tile centres): the fewest poles (each tile keeps its labels of
-- cost and pole count that no other beats in both, so max_poles never loses a route);
-- a hop within the wire reach of both poles (prototype get_max_wire_distance, less
-- HOP_MARGIN); a spot where the pole can be placed, now or once she cleared the trees and rocks on
-- it (clearable.placeable: a chain goes straight through a wood, the lay fells them), never an
-- avoided tile, none kept for a later build (commands/kept_ground.lua; a prepared pole place
-- excepted) and no endangered one (a seen nest's or a camp's danger:
-- task_pool_hold_refusal.place_danger); a spot on ground nobody saw is unknown, not refused: the
-- plan may cross it and is made again from what is seen when a pole does not stand there (P28);
-- a resource tile costs RESOURCE_COST more (line mining sweeps the deposits). Starts: every pole on a
-- generator's network with room for a wire (fewer than the prototype's
-- auto_connect_up_to_n_wires copper connections; a full one may still cover a supply
-- goal itself), or one named pole. Done when a pole spot is within `reach` of the goal
-- (a wire to the goal pole, or a supply reach).
--
-- /fac_pole_route_start <json> -- {goal = {pole = {x, y}} (its spot never taken) |
--   {supply = {x, y}, reach = r > 0}, from = {pole = {x, y}} | {plant = true} (the
--   default: the plant's poles), avoid = {{x, y}, ...}, max_poles >= 1,
--   pole = name (a 1x1 pole, or a 2x2 one on a STRIDE_BIG lattice for a pole goal;
--   default small-electric-pole), goal.wire = the goal pole's wire reach (default a small
--   pole's: the last hop spans the shorter of the two), resource_cost = c >= 0
--   (default RESOURCE_COST; 0 to plan as if no deposit lay there), units_max >= 1 (a
--   shorter deadline, at most DEADLINE_UNITS)} -> {id} or {error}
-- /fac_pole_route_status <id> -> {id, status = "running"|"done", worked (passes),
--   units (budget units got: starts seeded, nodes expanded, dead labels popped), expanded,
--   route = {{x, y}, ...} (an empty route comes as the JSON {}), start = {x, y}, danger (the
--   spots a danger excluded), cause = the first of them and its danger (step_cause.lua),
--   reason = "ok"|"no_route"|"node_cap"|
--   "deadline"|"no_start" (the named pole missing or full, no plant pole with room)|
--   "error" (the mod failed, logged)|"cancelled"} or {error = "unknown id"}
-- /fac_pole_route_cancel <id>|all -- ends a search ("cancelled") or drops every one
local u = require("commands.init")
local base_map = require("commands.base_map")
local clearable = require("commands.clearable")
local reserved_tiles = require("commands.reserved_tiles")
local State = require("commands.pole_route_state")
local keep_off = require("commands.keep_off")
local kept_ground = require("commands.kept_ground")
local build_area = require("commands.build_area")
local seen_map = require("commands.seen_map")

local M = {}

local EXPAND_PER_PASS = 24 -- expansions a pass, shared in turn by the searches
local NODE_CAP = 40000 -- expansions of one search at most ("node_cap")
-- (STRIDE_BIG, DEADLINE_UNITS, MAX_POLES, HOP_MARGIN, RESOURCE_COST: pole_route_state.lua)
local REPLY_TTL = 36000 -- ticks a search waits unasked / a reply after its last read
local PROFILE_EVERY = 200 -- every Nth pass is timed and logged
local SAME_SPOT = 0.6 -- how far from a named spot the centre of its pole may lie
local key = State.key
local finish = State.finish

-- heap order: the lowest f, then the lowest h (nearer the goal)
local function less(a, b)
  return a.f < b.f or (a.f == b.f and a.h < b.h)
end

local function heap_push(h, n)
  h[#h + 1] = n
  local i = #h
  while i > 1 do
    local p = math.floor(i / 2)
    if not less(n, h[p]) then
      break
    end
    h[i], h[p] = h[p], h[i]
    i = p
  end
end

local function heap_pop(h)
  local top = h[1]
  local last = table.remove(h)
  local n = #h
  if n > 0 then
    h[1] = last
    local i = 1
    while true do
      local l, r, m = 2 * i, 2 * i + 1, i
      if l <= n and less(h[l], h[m]) then
        m = l
      end
      if r <= n and less(h[r], h[m]) then
        m = r
      end
      if m == i then
        break
      end
      h[i], h[m] = h[m], h[i]
      i = m
    end
  end
  return top
end

-- The tile offsets of one hop (within `hop`), computed once per reach (not in storage:
-- the same on every peer).
local HOPS = {}
local function hops_of(hop, stride)
  stride = stride or 1
  local hk = hop .. "/" .. stride
  local out = HOPS[hk]
  if out then
    return out
  end
  out = {}
  local r = math.ceil(hop)
  for dx = -r, r do
    for dy = -r, r do
      if
        (dx ~= 0 or dy ~= 0)
        and dx * dx + dy * dy <= hop * hop
        and dx % stride == 0
        and dy % stride == 0
      then
        out[#out + 1] = { dx, dy }
      end
    end
  end
  HOPS[hk] = out
  return out
end

local function dist(ax, ay, bx, by)
  return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end

-- Whether a pole has room for one more copper wire (the prototype's limit, read).
local function room(p)
  local c = p.get_wire_connector(defines.wire_connector_id.pole_copper, false)
  return (c and c.connection_count or 0) < (p.prototype.auto_connect_up_to_n_wires or 5)
end

local function start_of(e)
  return {
    e.position.x,
    e.position.y,
    e.prototype.get_max_wire_distance(),
    e.prototype.get_supply_area_distance() or 0,
    room(e),
    e.electric_network_id,
  }
end

-- The pole standing at the spot (x, y) -- the nearest within SAME_SPOT --, or nil.
local function pole_at(surf, x, y)
  return base_map.nearest(surf, { x = x, y = y }, SAME_SPOT, "electric-pole", game.forces.player)
end

-- The poles a route may start from: one named pole (the nearest at that spot), or every
-- pole on a generator's network. [{x, y, wire, supply, room}] -- one without room for
-- a wire may still cover a supply goal itself, it starts no route.
local function starts_of(surf, s)
  if s.from then
    local pole = pole_at(surf, s.from[1], s.from[2])
    return pole and { start_of(pole) } or {}
  end
  local out, nets = {}, {}
  local player = game.forces.player
  for _, g in ipairs(base_map.find { surface = surf, type = "generator", force = player }) do
    if g.electric_network_id then
      nets[g.electric_network_id] = true
    end
  end
  for _, p in ipairs(base_map.find { surface = surf, type = "electric-pole", force = player }) do
    if p.electric_network_id and nets[p.electric_network_id] then
      out[#out + 1] = start_of(p)
    end
  end
  return out
end

-- Whether a tile of the pole's footprint at (tx, ty) is avoided, kept for a later build
-- (ctx.kept: kept_ground.look) or in one of the search's own boxes.
local function footprint_barred(s, tx, ty, ctx)
  local size = s.size or 1
  for ix = 0, size - 1 do
    for iy = 0, size - 1 do
      local cx, cy = tx + ix + 0.5, ty + iy + 0.5
      if
        s.avoid[key(tx + ix, ty + iy)]
        or keep_off.covers(cx, cy, s.keep_off)
        or kept_ground.owner_at(ctx.kept, cx, cy)
      then
        return true
      end
    end
  end
  return false
end

-- Whether the whole footprint at (tx, ty) lies on chunks seen (seen_map: nothing else is read, P28).
local function footprint_seen(surf, s, tx, ty)
  local last = (s.size or 1) - 1
  for ix = 0, last do
    for iy = 0, last do
      if not seen_map.is_seen(surf.index, tx + ix, ty + iy) then
        return false
      end
    end
  end
  return true
end

-- What the seen ground at the pole's `centre` says: false, 1 or 2 (placeable's answers).
local function ground_answer(surf, s, centre, off)
  if not clearable.placeable(surf, s.name, centre, nil, "player") then
    return false
  end
  local ore = surf.count_entities_filtered { type = "resource", position = centre, radius = off }
  return ore > 0 and 2 or 1
end

-- Whether a new pole may stand on tile (tx, ty): false, 1 (free, or not seen yet), or 2 (a
-- resource tile, at an added cost). Cached for the search: a tile reserved, kept off or seen after
-- it was first asked is not noticed by this search (the lay's next search sees it).
local function placeable(surf, s, tx, ty, ctx)
  local k = key(tx, ty)
  local v = s.free[k]
  if v ~= nil then
    return v
  end
  local off = s.off or 0.5
  v = not footprint_barred(s, tx, ty, ctx)
  local cx, cy = tx + off, ty + off
  -- (never outside the build area but in the oil reach, off its rail corridor: build_area)
  v = v and not build_area.outside(s.name, { x = cx, y = cy }, nil)
  v = v and not State.in_danger(surf, s, { x = cx, y = cy })
  if v and footprint_seen(surf, s, tx, ty) then
    v = ground_answer(surf, s, { x = cx, y = cy }, off)
  elseif v then
    v = 1
  end
  s.free[k] = v
  return v
end

-- A label (cost g, poles p) for tile (tx, ty) reached from `par` (a node index, or -i
-- for start i), unless a label there is as good in both; the labels it beats are
-- dropped. Both are kept because a pole limit with a resource cost needs them: the
-- cheaper way to a tile may use more poles than a dearer one.
local function add_label(s, tx, ty, g, p, par)
  -- h: the whole poles still needed at least (every hop costs >= 1 and covers <= hop):
  -- admissible and consistent; whole, so every node within one pole of the best has
  -- the same f and the tie goes to the one nearest the goal (n.h, the distance left)
  -- -- a fractional h opened a band ~80 tiles wide round a 424-tile line (21864
  -- expansions, live)
  local off = s.off or 0.5
  local hn = math.max(0, dist(tx + off, ty + off, s.goal[1], s.goal[2]) - s.reach)
  local need = math.ceil(hn / s.hop - 1e-9)
  -- a label that cannot reach the goal within max_poles is never kept (live: a pole
  -- limit at the shortest count expanded 7763 nodes against 1265 without it)
  if p + need > s.max_poles then
    return
  end
  local k = key(tx, ty)
  local ls = s.labels[k]
  if ls then
    for _, i in ipairs(ls) do
      local o = s.nodes[i]
      if o.g <= g and o.p <= p then
        return
      end
    end
  end
  local kept = {}
  for _, i in ipairs(ls or {}) do
    local o = s.nodes[i]
    if g <= o.g and p <= o.p then
      s.dead[i] = true
    else
      kept[#kept + 1] = i
    end
  end
  local i = #s.nodes + 1
  local n = { f = g + need, h = hn, g = g, p = p, x = tx, y = ty, par = par, i = i }
  s.nodes[i] = n
  kept[#kept + 1] = i
  s.labels[k] = kept
  heap_push(s.heap, n)
end

-- Start i's first hops: every spot within the wire of both poles.
local function seed(surf, s, i, ctx)
  local st = s.starts[i]
  local r = math.min(st[3], s.wire) - State.HOP_MARGIN
  for dx = -math.ceil(r), math.ceil(r) do
    for dy = -math.ceil(r), math.ceil(r) do
      local off = s.off or 0.5
      local tx, ty = math.floor(st[1] + dx - off + 0.5), math.floor(st[2] + dy - off + 0.5)
      local stride = s.stride or 1
      if tx % stride == 0 and ty % stride == 0 and dist(tx + off, ty + off, st[1], st[2]) <= r then
        local v = placeable(surf, s, tx, ty, ctx)
        if v then
          add_label(s, tx, ty, v == 2 and 1 + s.rcost or 1, 1, -i)
        end
      end
    end
  end
end

-- Whether a start pole itself reaches the goal (a wire to the goal pole, or its own
-- supply area over the supply point).
-- For a {pole} goal whose pole stands (`goal_net`, its network id): only a start on
-- that same network -- a pole within wire reach is not wired to it when one of the two
-- was full as the other was placed (a pole wires itself only when it is placed: live
-- review, line mining's re-chain); a goal not standing yet (the count search): by
-- distance and room.
local function start_reaches(s, st, goal_net)
  local d = dist(st[1], st[2], s.goal[1], s.goal[2])
  if s.kind == "pole" then
    if goal_net ~= nil then
      return goal_net == st[6]
    end
    return st[5] and d <= math.min(s.reach, st[3] - State.HOP_MARGIN)
  end
  return d <= math.min(s.reach, st[4])
end

-- The network id of the pole standing on the goal spot of a {pole} goal (pole_at; -1 when it
-- has none: no start is on it), false when none stands, nil for
-- a supply goal.
local function goal_network(surf, s)
  if s.kind ~= "pole" then
    return nil
  end
  local pole = pole_at(surf, s.goal[1], s.goal[2])
  if not pole then
    return false
  end
  return pole.electric_network_id or -1
end

-- The search's first pass: a start pole that reaches the goal itself ends it (the
-- nearest: an empty route); else its starts with room for a wire kept (none: ended).
-- True when the search ended.
local function resolve_starts(surf, s)
  local all, best, bd = starts_of(surf, s), nil, math.huge
  local net = goal_network(surf, s)
  if net == false then
    net = nil
  end
  for _, st in ipairs(all) do
    local d = dist(st[1], st[2], s.goal[1], s.goal[2])
    if d < bd and start_reaches(s, st, net) then
      best, bd = st, d
    end
  end
  if best then
    finish(s, "ok", {}, { best[1], best[2] })
    return true
  end
  s.starts = {}
  for _, st in ipairs(all) do
    if st[5] then
      s.starts[#s.starts + 1] = st
    end
  end
  if #s.starts == 0 then
    finish(s, "no_start")
    return true
  end
  return false
end

-- The search ended at node `n` (the goal reached): its route back to its start.
local function finish_route(s, n)
  local route, i = {}, n.i
  while i > 0 do
    local m = s.nodes[i]
    table.insert(route, 1, { m.x + (s.off or 0.5), m.y + (s.off or 0.5) })
    i = m.par
  end
  local st = s.starts[-i]
  finish(s, "ok", route, { st[1], st[2] })
end

-- The node `n` expanded: a label for every placeable spot one hop away.
local function expand(surf, s, n, hops, ctx)
  s.expanded = s.expanded + 1
  if n.p >= s.max_poles then
    return
  end
  for _, o in ipairs(hops) do
    local tx, ty = n.x + o[1], n.y + o[2]
    local v = placeable(surf, s, tx, ty, ctx)
    if v then
      add_label(s, tx, ty, n.g + (v == 2 and 1 + s.rcost or 1), n.p + 1, n.i)
    end
  end
end

-- One budget unit: a start seeded, or the best node popped (the goal: ended; a dead
-- label: skipped; else expanded). True when the search ended.
local function step(surf, s, hops, ctx)
  s.units = (s.units or 0) + 1
  if s.units > (s.units_max or State.DEADLINE_UNITS) then
    finish(s, "deadline")
    return true
  end
  if s.seeded < #s.starts then
    s.seeded = s.seeded + 1
    seed(surf, s, s.seeded, ctx)
    return false
  end
  if #s.heap == 0 then
    finish(s, "no_route")
    return true
  end
  if s.expanded >= NODE_CAP then
    finish(s, "node_cap")
    return true
  end
  local n = heap_pop(s.heap)
  if s.dead[n.i] then
    return false
  end
  if n.h == 0 then
    finish_route(s, n)
    return true
  end
  expand(surf, s, n, hops, ctx)
  return false
end

-- One search's share of a pass: `budget` units -- a start seeded, a node expanded or a
-- dead label popped. The deadline counts the units the search itself got (in passes,
-- many searches sharing a pass would leave each too few to reach the node cap).
local function work(surf, s, budget, ctx)
  s.worked = s.worked + 1
  if not s.starts and resolve_starts(surf, s) then
    return
  end
  local hops = hops_of(s.hop, s.stride)
  for _ = 1, budget do
    if step(surf, s, hops, ctx) then
      return
    end
  end
end

-- The running searches (ids), the stale ones dropped: a search nobody asked about and a
-- reply not read for REPLY_TTL ticks.
local function sort_out(book, tick)
  local running, stale = {}, {}
  for id, s in pairs(book) do
    s.seen_tick = s.seen_tick or tick
    local since = s.seen_tick
    if s.status ~= "running" then
      since = math.max(since, s.done_tick or tick)
    end
    if tick - since > REPLY_TTL then
      stale[#stale + 1] = id
    elseif s.status == "running" then
      running[#running + 1] = id
    end
  end
  for _, id in ipairs(stale) do
    log("[pole_route] search " .. id .. " dropped: nobody asked for it in " .. REPLY_TTL .. " ticks")
    book[id] = nil
  end
  return running
end

-- The search `id`'s share worked; one that fails is ended with "error" and logged.
local function work_guarded(surf, book, id, share, ctx)
  local s = book[id]
  local ok, err = xpcall(work, u.traced, surf, s, share, ctx)
  if not ok then
    u.fault("search " .. id .. ": " .. tostring(err), "pole_route")
    finish(s, "error")
  end
end

-- The nth-tick pass: the running searches get their shares in turn (at most
-- EXPAND_PER_PASS searches a pass, the rest the next passes); a search nobody asked
-- about and a reply not read for REPLY_TTL ticks are dropped. A search that fails is
-- ended with "error" and logged -- the others go on.
function M.tick()
  local book = storage.pole_routes
  if not book or next(book) == nil then
    return
  end
  local running = sort_out(book, game.tick)
  if #running == 0 then
    return
  end
  table.sort(running)
  local n = math.min(#running, EXPAND_PER_PASS)
  local share = math.floor(EXPAND_PER_PASS / n)
  local first = (storage.pole_route_turn or 0) % #running
  storage.pole_route_turn = first + n
  storage.pole_route_passes = (storage.pole_route_passes or 0) + 1
  local prof = storage.pole_route_passes % PROFILE_EVERY == 0 and helpers.create_profiler()
  local surf = game.surfaces[1]
  -- (a pole may take a place prepared for one)
  local ctx = { kept = kept_ground.look(reserved_tiles.is_pole_site) }
  for j = 0, n - 1 do
    work_guarded(surf, book, running[(first + j) % #running + 1], share, ctx)
  end
  if prof then
    prof.stop()
    log({ "", "[pole_route] pass of ", n, " searches x ", share, " expansions: ", prof })
  end
end

commands.add_command("fac_pole_route_start", nil, function(cmd)
  u.safe_command(function()
    local ok, p = pcall(helpers.json_to_table, cmd.parameter or "")
    if not ok or type(p) ~= "table" then
      u.json_response({ error = "bad json: " .. tostring(p) })
      return
    end
    local s, err = State.new_search(p)
    if not s then
      u.json_response({ error = err })
      return
    end
    storage.pole_routes = storage.pole_routes or {}
    storage.pole_route_next = (storage.pole_route_next or 0) + 1
    local id = storage.pole_route_next
    storage.pole_routes[id] = s
    u.json_response({ id = id })
  end)
end)

commands.add_command("fac_pole_route_status", nil, function(cmd)
  u.safe_command(function()
    local id = tonumber(u.words(cmd.parameter)[1])
    local s = id and storage.pole_routes and storage.pole_routes[id]
    if not s then
      u.json_response({ error = "unknown id" })
      return
    end
    s.seen_tick = game.tick
    u.json_response({
      id = id,
      status = s.status,
      worked = s.worked,
      units = s.units,
      expanded = s.expanded,
      route = s.route,
      start = s.start,
      reason = s.reason,
      danger = s.danger,
      cause = s.cause,
    })
  end)
end)

commands.add_command("fac_pole_route_cancel", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)[1]
    storage.pole_routes = storage.pole_routes or {}
    if w == "all" then
      local n = 0
      for _ in pairs(storage.pole_routes) do
        n = n + 1
      end
      storage.pole_routes = {}
      u.json_response({ dropped = n })
      return
    end
    local s = tonumber(w) and storage.pole_routes[tonumber(w)]
    if not s then
      u.json_response({ error = "unknown id" })
      return
    end
    if s.status == "running" then
      finish(s, "cancelled")
    end
    u.json_response({ id = tonumber(w), status = s.status, reason = s.reason })
  end)
end)

return M
