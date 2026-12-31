-- The fronts of the base (factorio-ai docs/combat.md 3.6; P28): the sides a wave comes at.
--
-- Why: a nest the pollution reaches sends a wave soon. It comes at the base where its way ends: at the
-- working building nearest the nest as long as nothing else is known -- it goes for what pollutes, past
-- the radars and poles far out --, and where that nest's waves were seen to strike. What sent a wave
-- sends the next one, whether anybody saw the nest or not: a side known by its open attack alone was
-- forgotten as that one closed, no turret there. A turret stands for every side it reaches, so its
-- magazine is the one those sides are reckoned with, whatever nest lies nearest to it.
-- What:
-- - list(surface) -> how many chunks of seen nests the pollution reaches or nears within FRONT, and the
-- fronts, one {x, y, ex, ey, turrets, loaded, needs, least, magazine, research, waves} each: the nest, the
-- base's building of that side (ex, ey), the turrets that guard it, how many of them had their first load,
-- those it needs against that nest with the rounds in them and once they fire the magazine they are to
-- (guard_need.guard_of), that magazine, what makes even that one hurt the crowd and how many waves the nest
-- was seen to send (nest_waves.lua). A nest's sides are the building nearest the first hit of each of its
-- waves, one a chunk of the base, the latest struck first, then the working building (WORKING) nearest
-- it, for each of its chunks the pollution nears: the order its wall goes to them (factorio-ai
-- defence_sides.asking). All of them name the nest by one structure of it (named). A nest that sent waves
-- has its fronts wherever the pollution is. A wave whose nest is not known yet (nest_waves.lua) has its
-- own, one a chunk where it struck first, named by its first hit and told with its number (wave: its
-- attacks tell the same, attack_book.lua), their need the one asked at that place (asked_at), until its
-- nest is known and has them. A nest nobody saw that absorbs the base's pollution
-- (pollution_wave.unseen_nest) sends its wave within minutes, sooner than a look finds it and a group
-- stands: it has a front (unseen = true) at each working building nearest some ground nobody saw beside the
-- polluted one, that beside the most pollution first, until that ground is seen; the controller asks turrets
-- for one of them at a time (factorio-ai unseen_side.py).
-- None before the first research from packs (AFTER): the opening's plates
-- and hands go into that, her look alone into the nest. The base's turrets are no side: a group would
-- move its own side outward;
-- - nearest(surface, p) -> the side of the base toward the seen spawner nearest `p`, {x, y, turrets} (the
--   base's working building there, the turrets that guard it), or nil: none seen, or nothing stands --
--   where turrets go before any front is known;
-- - works(surface) -> the places to guard that no nest needs to face, {x, y, turrets (that guard it), plant}:
--   the boilers once the first electric drill stands (plant = true: the base lives on their power, whoever
--   strikes them), and where her burner units mine: a deposit without a line has no line's guard ring. One
--   for all of a kind within a turret's reach of it, the first built of them;
-- - faces(si, part) -> the front of the last list the nest of the seen structure `part` on surface `si` has
--   (its book entry), or nil;
-- - asked_at(surface, p, fired) -> the need of the place `p` of the base with turrets firing `fired`, as
--   guard_need.of_nest tells it ({turrets, magazine, research}): the most turrets and the strongest magazine
--   any nest it faces asks -- the nest of each front of the last list and of each wave (nest_waves.struck)
--   whose side a turret at `p` reaches, else the seen spawner nearest to `p`; nil for what is not known. The
--   one answer for an attacked side (attack_book.lua) and for the turrets that guard it
--   (upkeep_turret.lua loads that magazine; factorio-ai defence_sides.py has the research done).
-- storage.base_fronts = {{surface, x, y (the side), nest = {x, y}, waves}}: the last list's of known nests.
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local CENTRE = require("commands.cleared_tally").CENTRE
local chunk_key = require("commands.map_keys").chunk_key
local guard_need = require("commands.guard_need")
local nest_book = require("commands.nest_book")
local nest_waves = require("commands.nest_waves")
local pollution_wave = require("commands.pollution_wave")

local M = {}

local AFTER = "automation" -- the research that ends the opening

-- What works for the base, by its type: its edge, as the principle checker's rim has it (factorio-ai
-- principle_check_read.RIM_LUA).
M.WORKING = {
  ["mining-drill"] = true,
  furnace = true,
  ["assembling-machine"] = true,
  lab = true,
  boiler = true,
  generator = true,
  ["offshore-pump"] = true,
}

M.FRONT = 64 -- tiles: a nest this near the pollution's edge (two chunks) is reached within minutes

-- Whether the pollution stands within FRONT tiles of the place `at`: one look a chunk.
local function polluted_near(surface, at)
  for dx = -M.FRONT, M.FRONT, 32 do
    for dy = -M.FRONT, M.FRONT, 32 do
      if surface.get_pollution({ at.x + dx, at.y + dy }) > 0 then
        return true
      end
    end
  end
  return false
end

-- For each of `places` ({x, y}) the base's building on `surface` nearest it (base_map's entries) -- of the
-- types `among`, all but the turrets with none named --, by its place in the list; none yet: empty. One pass
-- over the base for all of them.
local function edges_toward(surface, places, among)
  local best, nearest = {}, {}
  for _, entry in pairs((storage.base_map or {}).entries or {}) do
    local counts = entry.surface == surface.index and entry.type ~= "ammo-turret"
    if counts and (not among or among[entry.type]) then
      for i, place in ipairs(places) do
        local d = (entry.x - place.x) ^ 2 + (entry.y - place.y) ^ 2
        if d < (nearest[i] or math.huge) then
          best[i], nearest[i] = entry, d
        end
      end
    end
  end
  return best
end

-- The one of (x, y), or nil: none yet.
local function edge_toward(surface, x, y)
  return edges_toward(surface, { { x = x, y = y } })[1]
end

-- Where a wave from each of `places` comes at the base (module header): the working building nearest it,
-- while none stands any building; empty with nothing standing.
local function goals_from(surface, places)
  local working = edges_toward(surface, places, M.WORKING)
  return next(working) and working or edges_toward(surface, places)
end

-- The one of (x, y), or nil.
local function goal_from(surface, x, y)
  return goals_from(surface, { { x = x, y = y } })[1]
end

-- Whether one of `places` lies within `reach` of `p`.
local function any_within(places, p, reach)
  for _, place in ipairs(places) do
    if u.distance(place, p) <= reach then
      return true
    end
  end
  return false
end

-- The structure a nest of the records `parts` is named by: the one booked first, so its fronts keep one name
-- while it stands, whichever of its chunks the pollution reaches.
local function named(parts)
  local first = parts[1]
  for _, part in ipairs(parts) do
    first = part.unit < first.unit and part or first
  end
  return first
end

function M.nearest(surface, p)
  local spawner = nest_book.closest(surface.index, p, nest_book.SPAWNER)
  local edge = spawner and goal_from(surface, spawner.x, spawner.y)
  return edge and { x = edge.x, y = edge.y, turrets = (guard_need.guards_at(surface, edge)) } or nil
end

-- The base's building `edge` as a front of `source`, {x, y, waves (how many it sent), need(fired) (its
-- need with turrets firing `fired`)}, added to `fronts`; its number (`wave`) or `unseen` told with it: its
-- nest not known.
local function tell(fronts, surface, source, edge)
  local side = { x = source.x, y = source.y, ex = edge.x, ey = edge.y }
  side.waves, side.wave, side.unseen = source.waves, source.wave, source.unseen
  local guards, need = guard_need.guard_of(surface, edge, source.need)
  side.turrets, side.loaded = guards, need.loaded
  side.needs, side.least = need.turrets, need.least
  side.magazine, side.research = need.magazine, need.research
  fronts[#fronts + 1] = side
end

-- The side of the base nearest `place` told as a front of `source` (tell) once a chunk of `taken`, its
-- place's and its building's.
local function add(fronts, taken, surface, source, place)
  local chunk = chunk_key(place.x, place.y)
  local edge = not taken[chunk] and edge_toward(surface, place.x, place.y)
  if not edge then
    return
  end
  local own = chunk_key(edge.x, edge.y)
  local told = taken[own]
  taken[chunk], taken[own] = true, true
  if not told then
    tell(fronts, surface, source, edge)
  end
end

-- The fronts of the nest whose structure is `at` added to `fronts` (module header); `sides`: by each
-- structure of the nests looked at, the chunks taken.
local function add_nest(fronts, sides, surface, at)
  local parts, taken = nest_book.members(surface.index, at), sides[at.unit] or {}
  for _, part in ipairs(parts) do
    sides[part.unit] = taken
  end
  local sent, firsts = nest_waves.sent(surface.index, parts)
  local nest = named(parts)
  local source = { x = nest.x, y = nest.y, waves = sent }
  function source.need(fired)
    return guard_need.of_nest(surface, nest, fired)
  end
  for _, first in ipairs(firsts) do
    add(fronts, taken, surface, source, first)
  end
  add(fronts, taken, surface, source, goal_from(surface, at.x, at.y) or at)
end

-- The fronts of the `waves` whose nest is not known yet added to `fronts` (module header).
local function add_unknown(fronts, surface, waves)
  local taken = {}
  for _, wave in ipairs(waves) do
    for _, first in ipairs(nest_waves.firsts(wave)) do
      local source = { x = wave.hits[1].x, y = wave.hits[1].y, waves = wave.count or 1, wave = wave.id }
      function source.need(fired)
        return M.asked_at(surface, first, fired)
      end
      add(fronts, taken, surface, source, first)
    end
  end
end

-- The fronts of the nest nobody saw that absorbs the pollution added to `fronts` (module header).
local function add_unseen(fronts, surface)
  local told, holes = {}, pollution_wave.clouded(surface, CENTRE)
  if not (holes[1] and game.forces.player.technologies[AFTER].researched) then
    return
  end
  local sources = {}
  for i, hole in ipairs(holes) do
    sources[i] = { x = hole.cx * 32 + 16, y = hole.cy * 32 + 16, waves = 0, unseen = true }
    sources[i].need = function(fired)
      return guard_need.of_unseen(surface, fired)
    end
  end
  local goals = goals_from(surface, sources)
  for i, source in ipairs(sources) do
    local edge = goals[i]
    if edge and not told[edge] then
      told[edge] = true
      tell(fronts, surface, source, edge)
    end
  end
end

function M.list(surface)
  local count, fronts, sides, unknown = 0, {}, {}, {}
  for _, chunk in pairs((storage.nest_book or {})[surface.index] or {}) do
    local _, at = next(chunk)
    if at and polluted_near(surface, at) then
      count = count + 1
      add_nest(fronts, sides, surface, at)
    end
  end
  for _, wave in ipairs(nest_waves.struck(surface.index, CENTRE, math.huge)) do
    local at = nest_waves.nest_of(wave)
    if at then
      add_nest(fronts, sides, surface, at)
    else
      unknown[#unknown + 1] = wave
    end
  end
  storage.base_fronts = {}
  for i, front in ipairs(fronts) do
    local nest = { x = front.x, y = front.y }
    storage.base_fronts[i] =
      { surface = surface.index, x = front.ex, y = front.ey, nest = nest, waves = front.waves }
  end
  add_unknown(fronts, surface, unknown)
  add_unseen(fronts, surface)
  return count, fronts
end

-- The base's buildings of the type `kind` on `surface`, the first built first.
local function built(surface, kind)
  local found = {}
  for unit, entry in pairs((storage.base_map or {}).entries or {}) do
    if entry.surface == surface.index and entry.type == kind then
      found[#found + 1] = { unit = unit, entry = entry }
    end
  end
  table.sort(found, function(a, b)
    return a.unit < b.unit
  end)
  return found
end

-- The places of the buildings `found` (built) added to `places`, one for all within a turret's reach of it;
-- `plant`: told with each.
local function add_places(places, surface, found, plant)
  local own, reach = {}, guard_need.reach()
  for _, one in ipairs(found) do
    local at = one.entry
    if not any_within(own, at, reach) then
      own[#own + 1] = { x = at.x, y = at.y, turrets = (guard_need.guards_at(surface, at)), plant = plant }
      places[#places + 1] = own[#own]
    end
  end
end

function M.works(surface)
  local places, burners, drills = {}, {}, built(surface, "mining-drill")
  for _, drill in ipairs(drills) do
    if prototypes.entity[drill.entry.name].burner_prototype then
      burners[#burners + 1] = drill
    end
  end
  if #burners < #drills then
    add_places(places, surface, built(surface, "boiler"), true)
  end
  add_places(places, surface, burners)
  return places
end

function M.faces(si, part)
  for _, member in ipairs(nest_book.members(si, part) or {}) do
    for _, front in ipairs(storage.base_fronts or {}) do
      if front.surface == si and front.nest.x == member.x and front.nest.y == member.y then
        return front
      end
    end
  end
  return nil
end

-- The nests (their places) and the waves a guard at `p` faces (asked_at): two lists, empty with none known.
local function faced(surface, p)
  local reach, nests = guard_need.reach(), {}
  for _, front in ipairs(storage.base_fronts or {}) do
    if front.surface == surface.index and u.distance(front, p) <= reach then
      nests[#nests + 1] = front.nest
    end
  end
  local waves = nest_waves.struck(surface.index, p, reach)
  if #nests + #waves == 0 then
    nests[1] = nest_book.closest(surface.index, p, nest_book.SPAWNER)
  end
  return nests, waves
end

function M.asked_at(surface, p, fired)
  local asked = {}
  local function ask(need)
    asked.turrets = need.turrets and math.max(asked.turrets or 0, need.turrets) or asked.turrets
    asked.magazine = arms_kept.stronger(asked.magazine, need.magazine)
    asked.research = asked.research or need.research -- (every nest's is the strongest magazine's)
  end
  local nests, waves = faced(surface, p)
  for _, nest in ipairs(nests) do
    ask(guard_need.of_nest(surface, nest, fired))
  end
  for _, wave in ipairs(waves) do
    ask(guard_need.of_wave(surface, wave, fired))
  end
  return asked
end

return M
