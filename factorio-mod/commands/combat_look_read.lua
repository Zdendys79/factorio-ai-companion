-- What one look of the combat loop reads round her (factorio-ai docs/combat.md 3.4, 3.7;
-- commands/combat_loop.lua's look; split out of it).
--
-- Why: every look starts from the same read -- the threats in her read reach, the units that joined
-- the fight, the camps seen empty, and whether a group she cannot kill is fled from -- before it
-- decides; one place for that read keeps the loop to its decisions.
-- What: read(cid, e, rec, kit, nums, guard) -> group, wide, found:
-- - her read reach (combat_threat.read_reach: a fight -- not healing -- reads her watch; idle and
--   heal her gun's range, or her sight as a guard or unarmed); the read (`rule.skipped`: her
--   clearing's own structures) and the units that joined it (combat_threat.joined);
-- - each camp whose whole place she sees counted (roam_book.look: one seen empty is gone);
-- - with no fight of hers (`rec` nil) and a threat in the read, or a group she cannot kill and
--   flees at sight (roam_book.fled_on_sight: a booked camp only once in her SIGHT), the fight
--   starts on all she watches (`wide`, its spawners the read's): never one biter of a wave.
local threat = require("commands.combat_threat")
local roam_book = require("commands.roam_book")
local rule = require("commands.combat_engage_rule")

local M = {}

function M.read(cid, e, rec, kit, nums, guard)
  local kinds = nums and nums.by_name
  local reach = threat.read_reach(guard, nums, rec and rec.state ~= "heal")
  local group, wide, found = threat.read(e, kinds, reach, rule.skipped(cid, rec))
  -- (judged on every unit that joins the fight: a spawner's call for help of one of its units)
  group, wide = threat.joined(e, group, wide, kinds)
  roam_book.look(e.surface.index, e.position, wide.units)
  local outnumbered = roam_book.fled_on_sight(e.surface.index, wide) and not rule.killable(e, wide, kit, nums)
  if not rec and (#group.units + #group.worms > 0 or outnumbered) then
    group, wide.spawners = wide, group.spawners
  end
  return group, wide, found
end

return M
