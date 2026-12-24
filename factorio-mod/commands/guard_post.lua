-- Where a guard waits between two fights (factorio-ai docs/combat.md 3.6; P28: the units are killed at
-- the turrets, she keeps the base safe).
--
-- Why: idle where her last fight ended, or at the middle of the base, she stands on the next wave's
-- course with no turret in reach, and the wave finds her alone. Under the turrets that face the threat
-- she has her refuge before the wave comes, and the group has her gun.
-- What:
-- - at(e, danger): the place ({x, y, turret, refuge}) her body `e` waits at against `danger` ({x, y,
--   radius}, its way in from `from`, when known): behind the base's armed turret nearest to it (`turret`:
--   its unit number, `refuge`: its place), seen from where it comes -- or nil, the base having none that is
--   off that danger, off every seen nest's, camp's and wave's ground, and reached by a way that leads no
--   deeper into the danger. The
--   base's turrets are those with a building of ours in their fire: neither a fight's own nor one left at
--   a nest;
-- - last_threat(e): what the base faces while nothing hits it: the place the newest attack in the book
--   (commands/attack_book.lua) hit first, else the seen nest nearest the base; nil with neither.
-- Who goes there, and when: commands/combat_defend.lua (her home call from a danger) and
-- commands/scout_spiral.lua (her spiral held).
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local base_map = require("commands.base_map")
local clearing_turrets = require("commands.clearing_turrets")
local flight_way = require("commands.combat_flight")
local geometry = require("commands.geometry")
local ground = require("commands.combat_flight_ground")
local nest_book = require("commands.nest_book")
local tools = require("commands.combat_tools")

local M = {}

M.BEHIND = flight_way.STAND / 2 -- tiles behind the turret: within its refuge, out of its line

-- Whether the turret `turret` guards the base: ammo in it, a building of ours in its fire.
local function guards_base(turret)
  local range = prototypes.entity[turret.name].attack_parameters.range
  return tools.armed(turret) and base_map.ours_at(turret.surface, turret.position, range)
end

-- Whether she may wait at `q` while `danger` stands (module header).
local function is_off(e, q, danger)
  if ground.in_danger(e, q) or ground.camp_danger(e, q) then
    return false
  end
  return danger.radius == 0
    or (u.distance(q, danger) > danger.radius and not ground.leg_enters(e.position, q, danger, danger.radius))
end

function M.at(e, danger)
  local fights = clearing_turrets.units()
  local turret = base_map.nearest(e.surface, danger, nil, "ammo-turret", e.force, function(one)
    return not fights[one.unit_number] and is_off(e, one.position, danger) and guards_base(one)
  end)
  if not turret then
    return nil
  end
  local dx, dy = geometry.heading(danger.from or danger, turret.position)
  local place = { x = turret.position.x + dx * M.BEHIND, y = turret.position.y + dy * M.BEHIND }
  place = ground.stand_near(e, place) or place -- (the walker moves a goal off a building)
  return { x = place.x, y = place.y, turret = turret.unit_number, refuge = turret.position }
end

-- The newest attack on surface `si` in the book, as a threat; nil with none.
local function last_attack(si)
  local book = attack_book.book()
  for i = #book.order, 1, -1 do
    local rec = book.attacks[book.order[i]]
    if rec and rec.surface == si and rec.hx then
      return { x = rec.hx, y = rec.hy, radius = 0, from = rec.sx and { x = rec.sx, y = rec.sy } or nil }
    end
  end
  return nil
end

function M.last_threat(e)
  local si = e.surface.index
  local attack = last_attack(si)
  if attack then
    return attack
  end
  local nest = nest_book.closest(si, e.force.get_spawn_position(e.surface))
  return nest and { x = nest.x, y = nest.y, radius = 0 }
end

return M
