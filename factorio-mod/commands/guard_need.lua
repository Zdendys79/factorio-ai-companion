-- How many gun turrets a side of the base needs, and which magazine they fire (factorio-ai docs/combat.md
-- 3.6; P28: at least three gun turrets, more for more units).
--
-- Why: the next wave leaves from the crowd standing at the nest that faces the side; a row of turrets
-- counted enough whatever stands there falls to the first wave larger than it kills. The last wave seen
-- says it one attack too late. Units whose resistance swallows a plain shot are no matter of more turrets:
-- twice the turrets do hardly more to them, a stronger magazine in the same ones does.
-- What:
-- - of_nest(surface, at, fired): the need against the crowd last seen round the nest at `at` (nest_crowd,
--   within the nest's own units' area): {turrets, magazine, research}. turrets: the fewest gun turrets that
--   lose none of them to it (turrets_alone: no companion beside them), each kind of it in its own number,
--   firing `fired`, the magazine the turrets there hold (nil: none loaded yet, the plain one) -- fewer do
--   with a stronger one only once it is in them; 0 with no unit known there. Never more than stand side
--   by side (combat_tools.side_by_side): one farther off does not reach what comes at the others.
--   magazine: the one they are to fire (magazine_against), nil with no unit known. research: the damage
--   researches to be started now (combat_tools.damage_techs) while even that one's shot is swallowed by a
--   kind of the crowd, else nil;
-- - guards_at(surface, p): the one count of the base's guards: the players' ammo turrets that reach `p` but
--   the fights' own (clearing_turrets.units: they are picked up again); and the weakest magazine one of
--   them holds, nil while none is loaded;
-- - facing(surface, p, fired): of_nest's answer for the seen nest nearest to `p`, a place of the
--   base; a need of none when no nest was seen on that surface.
-- Who loads that magazine: commands/upkeep_turret.lua; who has the research done: factorio-ai
-- defence_sides.py.
-- Every attack and front of one /fac_threats asks it, most of them of one nest: each nest is reckoned
-- once a tick for each magazine fired.
local kept = require("commands.arms_kept")
local clearing_turrets = require("commands.clearing_turrets")
local crowds = require("commands.nest_crowd")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")

local M = {}

local NONE = { turrets = 0 }
local reckoned = { tick = nil, by_nest = {} } -- (this tick's answers, by surface, nest and magazine fired)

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

local function reckon(surface, at, fired)
  local parts = nest_book.members(surface.index, at) or { at }
  local _, centre = nest_book.extent(parts)
  local radius = nest_book.spread(parts, centre) + threat.WATCH
  local crowd = crowds.last_seen(surface, { x = centre.x, y = centre.y, radius = radius })
  if next(crowd) == nil then
    return NONE
  end
  local force = game.forces.player
  local magazine, research = magazine_against(force, crowd)
  local turret = tools.turret(force, fired)
  local count = units.turrets_alone(turret, crowd, tools.side_by_side(turret))
  return { turrets = count, magazine = magazine, research = research }
end

function M.of_nest(surface, at, fired)
  if reckoned.tick ~= game.tick then
    reckoned = { tick = game.tick, by_nest = {} }
  end
  fired = fired or kept.AMMO
  local key = string.format("%d:%.1f,%.1f:%s", surface.index, at.x, at.y, fired)
  local need = reckoned.by_nest[key] or reckon(surface, at, fired)
  reckoned.by_nest[key] = need
  return need
end

-- The tiles round a place a gun turret guards: its range, the prototype's the game loaded.
local function guard_radius()
  return prototypes.entity["gun-turret"].attack_parameters.range
end

function M.guards_at(surface, p)
  local fights, count, fired = clearing_turrets.units(), 0, {}
  local reaching = surface.find_entities_filtered({
    type = "ammo-turret",
    force = "player",
    position = { x = p.x, y = p.y },
    radius = guard_radius(),
  })
  for _, turret in ipairs(reaching) do
    if not fights[turret.unit_number] then
      count = count + 1
      local _, magazine = kept.loaded(turret)
      fired[magazine or ""] = true
    end
  end
  for _, magazine in ipairs(kept.MAGAZINES) do
    if fired[magazine] then
      return count, magazine
    end
  end
  return count, nil
end

function M.facing(surface, p, fired)
  local nest = nest_book.closest(surface.index, p)
  return nest and M.of_nest(surface, nest, fired) or NONE
end

return M
