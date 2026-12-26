-- How many gun turrets a side of the base has and needs, and which magazine they fire (factorio-ai
-- docs/combat.md 3.6; P28: at least three gun turrets, more for more units).
--
-- Why: the next wave leaves from the crowd standing at the nest that faces the side; a row of turrets
-- counted enough whatever stands there falls to the first wave larger than it kills. The crowd says it
-- before the attack, the waves the nest sent say it once the crowd has left or was never in sight. Units
-- whose resistance swallows a plain shot are no matter of more turrets: twice the turrets do hardly more to
-- them, a stronger magazine in the same ones does.
-- What:
-- - of_nest(surface, at, fired): the need against the nest at `at`: {turrets, magazine, research}.
--   turrets: the fewest gun turrets that lose none of them (turrets_alone: no companion beside them) to, of
--   each kind, the largest of the number last seen round the nest (nest_crowd, within the nest's own units'
--   area), GROWTH of the most one of its waves showed (nest_waves) and the wave the pollution its spawners
--   absorb buys now (pollution_wave), all firing `fired` (nil: the plain magazine). With no unit known:
--   nil, the need is unknown, or 0 when the nest's ground is in sight and empty. Never more than stand side
--   by side (combat_tools.side_by_side): one farther off does not reach what comes at the others.
--   magazine: the one they are to fire (magazine_against), nil with no unit known. research: the damage
--   researches to be started now (combat_tools.damage_techs) while even that one's shot is swallowed by a
--   kind of the crowd, else nil;
-- - of_wave(surface, wave, fired): the same for the nest the wave (nest_waves) came from; while no nest is
--   seen, the need against GROWTH of that wave itself;
-- - of_unseen(surface, fired): the same for the nest nobody saw that absorbs the base's pollution: what that
--   buys now (pollution_wave.unseen_crowd);
-- - guard_of(surface, p, reckon): the guards of the place `p` (guards_at's count) and its need by
--   `reckon(fired)`, the need with turrets that all fire `fired`: {turrets, least, magazine, research,
--   loaded (how many of the guards had their first load: guards_at)}.
--   turrets: each guard gives its share of the need with the rounds in it (the plain ones while it has none),
--   and as many such guards are needed as make the shares one: a single one loaded with weaker rounds is
--   one weaker guard, not a whole side of them. least: the turrets needed even once each fires `magazine`,
--   0 while no magazine hurts the units: further ones only stand in for rounds the packs bring;
-- - reach(): the tiles from which a gun turret guards a place (first_group.reach);
-- - guards_at(surface, p): the one count of the base's guards: the players' ammo turrets that reach `p` but
--   the fights' own (clearing_turrets.units: they are picked up again); how many of them hold each
--   magazine ({[magazine] = turrets}, none for an empty one); and how many had their first load
--   (first_group.had_load);
-- - standing_at(surface, p): the loaded ones of them that reach `p`, beside which the companions defend the
--   base there: {count, rounds, magazine (the weakest)}, or nil with none -- a fight's own turrets are its
--   members' part;
-- - loaded_at(surface, p): what a fight at `p` is fought beside: the loaded ones of the turrets that reach
--   it, the fights' own too -- how many, the rounds in them, their weakest magazine (nil: none);
--   a turret's load is read by arms_kept.loaded alone, ammo no gun turret fires (arms_kept.FIRED) is none.
-- What a place of the base needs against every nest it faces: commands/base_fronts.lua (asked_at).
-- Every attack and front of one /fac_threats asks it, most of them of one nest: each nest and wave is
-- reckoned once a tick for each magazine fired.
local clearing_turrets = require("commands.clearing_turrets")
local kept = require("commands.arms_kept")
local crowds = require("commands.nest_crowd")
local first_group = require("commands.first_group")
local nest_book = require("commands.nest_book")
local nest_waves = require("commands.nest_waves")
local pollution_wave = require("commands.pollution_wave")
local seen_map = require("commands.seen_map")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")

local M = {}

M.GROWTH = 1.4 -- of a wave seen, what the next is met with: turrets, no production (not P26's margin)
local reckoned = { tick = nil, needs = {} } -- (this tick's answers, by nest or wave and magazine fired)

-- Whether the shot of `turret` hurts every kind of the units `crowd` (name -> count).
local function hurts_all(turret, crowd)
  for name in pairs(crowd) do
    if tools.hardly_hurts(turret, prototypes.entity[name]) then
      return false
    end
  end
  return true
end

-- The magazine to fire at the units `crowd`: the weakest whose shot, with the damage research done, hurts
-- every kind of it, else the strongest; and the damage researches wanted then.
local function magazine_against(force, crowd)
  for _, magazine in ipairs(kept.MAGAZINES) do
    if hurts_all(tools.turret(force, magazine), crowd) then
      return magazine, nil
    end
  end
  local strongest = kept.MAGAZINES[#kept.MAGAZINES]
  return strongest, tools.damage_techs(force, strongest)
end

-- `crowd` (name -> count) with, of each kind, no fewer than `share` of `least`.
local function at_least(crowd, least, share)
  for name, count in pairs(least) do
    crowd[name] = math.max(crowd[name] or 0, math.ceil(share * count))
  end
  return crowd
end

-- The need of turrets firing `fired` against the units `crowd` (module header), empty for no unit.
local function against(crowd, fired)
  if next(crowd) == nil then
    return {}
  end
  local force = game.forces.player
  local magazine, research = magazine_against(force, crowd)
  local turret = tools.turret(force, fired)
  local count = units.turrets_alone(turret, crowd, tools.side_by_side(turret))
  return { turrets = count, magazine = magazine, research = research }
end

-- This tick's need booked as `key` for turrets firing `fired` (nil: the plain magazine): `reckon(fired)`'s,
-- asked once.
local function once_a_tick(key, fired, reckon)
  if reckoned.tick ~= game.tick then
    reckoned = { tick = game.tick, needs = {} }
  end
  fired = fired or kept.AMMO
  key = key .. ":" .. fired
  reckoned.needs[key] = reckoned.needs[key] or reckon(fired)
  return reckoned.needs[key]
end

function M.of_nest(surface, at, fired)
  local key = string.format("nest:%d:%.1f,%.1f", surface.index, at.x, at.y)
  return once_a_tick(key, fired, function(magazine)
    local parts = nest_book.members(surface.index, at) or { at }
    local _, centre = nest_book.extent(parts)
    local radius = nest_book.spread(parts, centre) + threat.WATCH
    local known = crowds.last_seen(surface, { x = centre.x, y = centre.y, radius = radius })
    known = at_least(known, nest_waves.crowd(surface.index, parts), M.GROWTH)
    local need = against(at_least(known, pollution_wave.crowd(surface, parts), 1), magazine)
    if not need.turrets and seen_map.in_sight(surface, centre.x, centre.y) then
      need.turrets = 0
    end
    return need
  end)
end

function M.of_wave(surface, wave, fired)
  local nest = nest_waves.nest_of(wave)
  if nest then
    return M.of_nest(surface, nest, fired)
  end
  return once_a_tick("wave:" .. wave.id, fired, function(magazine)
    return against(at_least({}, wave.crowd, M.GROWTH), magazine)
  end)
end

function M.of_unseen(surface, fired)
  return once_a_tick("unseen:" .. surface.index, fired, function(magazine)
    return against(pollution_wave.unseen_crowd(surface), magazine)
  end)
end

M.reach = first_group.reach

-- The players' ammo turrets that reach `p`.
local function reaching(surface, p)
  return surface.find_entities_filtered({
    type = "ammo-turret",
    force = "player",
    position = { x = p.x, y = p.y },
    radius = M.reach(),
  })
end

-- What `turrets` are loaded with: how many of them hold each kind of magazine, and how many of it.
local function loads_of(turrets)
  local holders, magazines = {}, {}
  for _, turret in ipairs(turrets) do
    local held, magazine = kept.loaded(turret)
    if kept.stronger(magazine) then -- (one a gun turret fires)
      holders[magazine] = (holders[magazine] or 0) + 1
      magazines[magazine] = (magazines[magazine] or 0) + held
    end
  end
  return holders, magazines
end

-- The base's own of the turrets that reach `p` (module header: guards_at).
local function guards_of_base(surface, p)
  local fights, guards = clearing_turrets.units(), {}
  for _, turret in ipairs(reaching(surface, p)) do
    guards[#guards + 1] = not fights[turret.unit_number] and turret or nil
  end
  return guards
end

function M.guards_at(surface, p)
  local guards, loaded = guards_of_base(surface, p), 0
  for _, turret in ipairs(guards) do
    loaded = loaded + (first_group.had_load(turret) and 1 or 0)
  end
  return #guards, (loads_of(guards)), loaded
end

-- The part of its need that `count` guards give, `holders` of them with each magazine (guard_of).
local function share_given(count, holders, reckon)
  local share, empty = 0, count
  for _, magazine in ipairs(kept.FIRED) do
    local turrets = holders[magazine] or 0
    if turrets > 0 then
      share, empty = share + turrets / reckon(magazine).turrets, empty - turrets
    end
  end
  return empty > 0 and share + empty / reckon(kept.AMMO).turrets or share
end

function M.guard_of(surface, p, reckon)
  local count, holders, loaded = M.guards_at(surface, p)
  local plain = reckon(kept.AMMO)
  local need = { turrets = plain.turrets, magazine = plain.magazine, research = plain.research }
  need.loaded = loaded
  if not need.magazine then -- (no unit known: nothing to share)
    return count, need
  end
  need.least = need.research and 0 or reckon(need.magazine).turrets
  if count > 0 then
    need.turrets = math.ceil(count / share_given(count, holders, reckon) - 1e-6)
  end
  return count, need
end

-- How many of `turrets` are loaded, the rounds in them and their weakest magazine (nil: none).
local function fire_of(turrets)
  local holders, magazines = loads_of(turrets)
  local count, rounds, weakest = 0, 0, nil
  for _, magazine in ipairs(kept.FIRED) do
    if holders[magazine] then
      count, weakest = count + holders[magazine], weakest or magazine
      rounds = rounds + magazines[magazine] * prototypes.item[magazine].magazine_size
    end
  end
  return count, rounds, weakest
end

function M.loaded_at(surface, p)
  return fire_of(reaching(surface, p))
end

function M.standing_at(surface, p)
  local count, rounds, magazine = fire_of(guards_of_base(surface, p))
  return count > 0 and { count = count, rounds = rounds, magazine = magazine } or nil
end

return M
