-- Whether the base has its first whole turret group (factorio-ai P28: the defence first, arming is part of
-- the opening; docs/combat.md 3.9 "Arming in the opening").
--
-- Why: the companions' own magazines and gear are topped up above every build, and while no group stood
-- their plates were the first group's: the group was never made and the next wave met a base with no
-- turret. The iron for arms has one order while no whole group stands: her gun's magazines and her light
-- armour (arms_kept.first_load), then the group turret by turret with its first magazines, then the rest of
-- her keep.
-- What:
-- - had_load(turret): whether `turret` holds ammo or did at an earlier look: the one definition of a loaded
--   turret of the base, for the group here and for each side (guard_need.guards_at). One a fight emptied
--   still counts: its magazines are the turret upkeep's, first of all that is made, and a count that fell
--   with every fight would turn the order of the builds round and back;
-- - stands(e): whether GROUP gun turrets of the base (a fight's own are none: clearing_turrets) that had
--   their load reach one place on the surface of `e` (its force's): two at each of two sides hold neither.
--   The one answer, here and for the program (/fac_threats `group_stands`);
-- - reach(): the tiles from which a gun turret guards a place, its range;
-- - goes_first(e): whether an open task of any helper sets a gun turret up (arms_kept.sets_turret) while
--   no whole group stands. No hold: it ends with that task, whose submitter bounds it.
local arms_kept = require("commands.arms_kept")
local base_map = require("commands.base_map")
local clearing_turrets = require("commands.clearing_turrets")
local geometry = require("commands.geometry")
local task_book = require("commands.task_book")
local tools = require("commands.combat_tools")

local M = {}

-- storage.loaded_turrets = {[unit_number] = the turret}: had_load's book
M.GROUP = 4 -- the turrets of a group (factorio-ai src/rl/defence_arming.py GROUP)

-- The gun turrets of the force of `e` on its surface.
local function gun_turrets(e)
  local out = {}
  for _, turret in ipairs(base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })) do
    if turret.name == arms_kept.TURRET then
      out[#out + 1] = turret
    end
  end
  return out
end

function M.had_load(turret)
  storage.loaded_turrets = storage.loaded_turrets or {}
  local book, unit = storage.loaded_turrets, turret.unit_number
  if not book[unit] and tools.armed(turret) then
    book[unit] = turret
  end
  return book[unit] ~= nil
end

-- The turrets that stand no more out of had_load's book.
local function forget_fallen()
  for unit, turret in pairs(storage.loaded_turrets or {}) do
    if not turret.valid then
      storage.loaded_turrets[unit] = nil
    end
  end
end

function M.reach()
  return prototypes.entity[arms_kept.TURRET].attack_parameters.range
end

function M.stands(e)
  forget_fallen()
  local fights, places = clearing_turrets.units(), {}
  for _, turret in ipairs(gun_turrets(e)) do
    if not fights[turret.unit_number] and M.had_load(turret) then
      places[#places + 1] = turret.position
    end
  end
  return #places >= M.GROUP and geometry.gathered(places, M.GROUP, M.reach())
end

function M.goes_first(e)
  for _, t in task_book.open_of() do
    if arms_kept.sets_turret(t.steps) then
      return not M.stands(e)
    end
  end
  return false
end

return M
