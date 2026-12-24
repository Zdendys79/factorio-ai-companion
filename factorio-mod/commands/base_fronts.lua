-- The fronts of the base (factorio-ai docs/combat.md 3.6; P28): the sides a wave comes at.
--
-- Why: a nest the pollution reaches sends a wave soon. It comes at the base where its way ends: at the
-- building nearest the nest as long as nothing else is known, and where that nest's waves were seen to
-- strike. A turret stands for every side it reaches, so its magazine is the one those sides are reckoned
-- with, whatever nest lies nearest to it.
-- What:
-- - list(surface) -> how many chunks of seen nests the pollution reaches or nears within FRONT, and the
-- fronts, one {x, y, ex, ey, turrets, needs, least, magazine, research, waves} each: the nest, the base's
-- building of that side (ex, ey), the turrets that guard it and those it needs against that nest with the
-- rounds in them and once they fire the magazine they are to (guard_need.guard_of), that magazine, what makes
-- even that one hurt the crowd and how many waves the nest was seen to send (nest_waves.lua). A nest's
-- sides are the building nearest it, for each of its chunks the pollution nears, and the building nearest
-- the first hit of each of its waves, one a chunk of the base. The base's turrets are no side: a group
-- would move its own side outward;
-- - asked_at(surface, p, fired) -> the need of the place `p` of the base with turrets firing `fired`, as
--   guard_need.of_nest tells it ({turrets, magazine, research}): the most turrets and the strongest magazine
--   any nest it faces asks -- the nest of each front of the last list and of each wave (nest_waves.struck)
--   whose side a turret at `p` reaches, else the seen nest nearest to `p`; nil for what is not known. The
--   one answer for an attacked side (attack_book.lua) and for the turrets that guard it
--   (upkeep_turret.lua loads that magazine; factorio-ai defence_sides.py has the research done).
-- storage.base_fronts = {{surface, x, y (the side), nest = {x, y}}}: the last list's.
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local chunk_key = require("commands.map_keys").chunk_key
local guard_need = require("commands.guard_need")
local nest_book = require("commands.nest_book")
local nest_waves = require("commands.nest_waves")

local M = {}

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

-- The base's building on `surface` nearest (x, y) (base_map's entries), or nil: none yet.
local function edge_toward(surface, x, y)
  local best, nearest = nil, math.huge
  for _, entry in pairs((storage.base_map or {}).entries or {}) do
    local d = (entry.x - x) ^ 2 + (entry.y - y) ^ 2
    if entry.surface == surface.index and entry.type ~= "ammo-turret" and d < nearest then
      best, nearest = entry, d
    end
  end
  return best
end

-- The side of the base nearest `place` as a front of the nest at `at`, which sent `waves`, added to `fronts`
-- once a chunk of `taken`, its place's and its building's.
local function add(fronts, taken, surface, at, place, waves)
  local chunk = chunk_key(place.x, place.y)
  local edge = not taken[chunk] and edge_toward(surface, place.x, place.y)
  if not edge then
    return
  end
  local own = chunk_key(edge.x, edge.y)
  local told = taken[own]
  taken[chunk], taken[own] = true, true
  if told then
    return
  end
  local side = { x = at.x, y = at.y, ex = edge.x, ey = edge.y, waves = waves }
  local guards, need = guard_need.guard_of(surface, edge, function(fired)
    return guard_need.of_nest(surface, at, fired)
  end)
  side.turrets, side.needs, side.least = guards, need.turrets, need.least
  side.magazine, side.research = need.magazine, need.research
  fronts[#fronts + 1] = side
end

-- The fronts of the nest whose structure is `at` added to `fronts` (module header); `sides`: by each
-- structure of the nests looked at, the chunks taken.
local function add_nest(fronts, sides, surface, at)
  local parts, taken = nest_book.members(surface.index, at), sides[at.unit] or {}
  for _, part in ipairs(parts) do
    sides[part.unit] = taken
  end
  local sent, firsts = nest_waves.sent(surface.index, parts)
  add(fronts, taken, surface, at, edge_toward(surface, at.x, at.y) or at, sent)
  for _, first in ipairs(firsts) do
    add(fronts, taken, surface, at, first, sent)
  end
end

function M.list(surface)
  local count, fronts, sides = 0, {}, {}
  for _, chunk in pairs((storage.nest_book or {})[surface.index] or {}) do
    local _, at = next(chunk)
    if at and polluted_near(surface, at) then
      count = count + 1
      add_nest(fronts, sides, surface, at)
    end
  end
  storage.base_fronts = {}
  for i, front in ipairs(fronts) do
    local nest = { x = front.x, y = front.y }
    storage.base_fronts[i] = { surface = surface.index, x = front.ex, y = front.ey, nest = nest }
  end
  return count, fronts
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
    nests[1] = nest_book.closest(surface.index, p)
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
