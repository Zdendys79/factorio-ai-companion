-- A way home off every danger, bent as often as it needs (factorio-ai docs/combat.md 3.6; P28: the
-- helpers come home to guard the base) -- for commands/nest_gather.lua, whose straight and once-turned
-- ways serve where one danger stands between.
--
-- Why: several nests side by side leave no way with one turn, though known safe ground leads round them
-- all: she held out there and then ran through the reach of worms.
-- What:
-- - points(cid, e, from, to, walk): the waypoints of a way of her body `e` from `from` to `to` (`to` last)
--   over known ground, no leg of it entering a keep-off that bars `walk` (combat_flight.way_enters), or nil:
--   the shortest over a grid of STEP tiles, its needless turns left out. At most CELLS places are looked at,
--   one companion searches a tick: another asking in it gets nil and true (no answer yet, asked again
--   at her next look), she herself the same answer again; with none found she looks again RETRY ticks later
--   or once she stands AWAY tiles off.
-- storage.safe_way[cid] = {tick, x, y, way} of her last search (`way` nil: none found); storage.safe_way_at =
-- the tick of the last search of any.
local u = require("commands.init")
local flight_way = require("commands.combat_flight")
local ground = require("commands.combat_flight_ground")

local M = {}

M.STEP = 16 -- tiles between two places: well under the narrowest danger's width (a small worm's 2 x 27)
M.CELLS = 1500 -- places one search goes on from at most: a way of some 600 tiles round
M.AWAY = 4 * M.STEP
M.RETRY = 1800 -- ticks: a search with no way at its end costs the game some 40 ms

local TURNS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }

-- Whether the straight leg `a` -> `b` leads over known ground and into no keep-off.
local function clear(e, a, b, walk)
  if flight_way.way_enters(e, { a, b }, walk) then
    return false
  end
  for _, q in ipairs(ground.samples(a, b)) do
    if not ground.known(e, q) then
      return false
    end
  end
  return true
end

-- The place of the grid cell (`i`, `j`) round `from`, or nil: her body has no room there, or it was
-- never seen.
local function place(e, from, i, j)
  local at = { x = from.x + i * M.STEP, y = from.y + j * M.STEP }
  local spot = ground.known(e, at) and ground.stand_near(e, at)
  return spot and { x = spot.x, y = spot.y, i = i, j = j } or nil
end

-- The open place with the shortest way through it, taken off `open`.
local function take_nearest(open)
  local best
  for key, node in pairs(open) do
    if not best or node.whole < open[best].whole or (node.whole == open[best].whole and key < best) then
      best = key
    end
  end
  local node = best and open[best]
  if node then
    open[best] = nil
  end
  return node
end

-- The places next to `node` she can walk to, opened or their way shortened.
local function spread(e, search, node)
  for _, turn in ipairs(TURNS) do
    local i, j = node.i + turn[1], node.j + turn[2]
    local key = i .. "," .. j
    local next_one = search.places[key]
    if next_one == nil then
      next_one = place(e, search.from, i, j) or false
      search.places[key] = next_one
    end
    local tiles = next_one and node.tiles + u.distance(node, next_one)
    if tiles and tiles < (next_one.tiles or math.huge) and clear(e, node, next_one, search.walk) then
      next_one.tiles, next_one.before = tiles, node
      next_one.whole = tiles + u.distance(next_one, search.to)
      search.open[key] = next_one
    end
  end
end

-- The last place of the shortest way from which `to` is reached straight, or nil.
local function found(e, search)
  for _ = 1, M.CELLS do
    local node = take_nearest(search.open)
    if not node then
      return nil
    elseif u.distance(node, search.to) <= 2 * M.STEP and clear(e, node, search.to, search.walk) then
      return node
    end
    spread(e, search, node)
  end
  return nil
end

-- The way through `last` to the search's end, each turn left out that a straight leg saves.
local function straightened(e, search, last)
  local all = { { x = search.to.x, y = search.to.y } }
  while last do
    table.insert(all, 1, { x = last.x, y = last.y })
    last = last.before
  end
  local points, at = {}, 1
  while at < #all do
    local far = #all
    while far > at + 1 and not clear(e, all[at], all[far], search.walk) do
      far = far - 1
    end
    points[#points + 1], at = all[far], far
  end
  return points
end

-- Whether her last search `known` still answers from `from`: a way found for its tick, none for RETRY ticks.
local function holds(known, from)
  local until_tick = known.tick + (known.way and 1 or M.RETRY)
  return game.tick < until_tick and u.distance(known, from) < M.AWAY
end

-- The way `way` as a list of its own: a walk drops the waypoints it reached.
local function copied(way)
  local points = {}
  for i, w in ipairs(way) do
    points[i] = { x = w.x, y = w.y }
  end
  return points
end

function M.points(cid, e, from, to, walk)
  storage.safe_way = storage.safe_way or {}
  local known = storage.safe_way[cid]
  if known and holds(known, from) then
    return known.way and copied(known.way)
  elseif storage.safe_way_at == game.tick then
    return nil, true
  end
  storage.safe_way_at = game.tick
  local start = { x = from.x, y = from.y, i = 0, j = 0, tiles = 0, whole = 0 }
  local search = { from = start, to = to, walk = walk }
  search.places, search.open = { ["0,0"] = start }, { ["0,0"] = start }
  local last = found(e, search)
  local way = last and straightened(e, search, last) or nil
  storage.safe_way[cid] = { tick = game.tick, x = from.x, y = from.y, way = way }
  return way and copied(way)
end

return M
