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
-- - each camp whose whole place she sees judged (roam_book.look: one seen empty is gone, the units that
--   stand in one counted for it);
-- - whether what she watches is a threat to her now (combat_still.threat: asked at every look, in
--   every state; one that is not is booked), its answer the read's and the watch's `threat`;
-- - a threat she cannot kill in her watch (in every state: a heal reads no farther than her gun
--   or her sight, and a group coming from her watch's edge is fled from then), or with no fight of
--   hers (`rec` nil) a threat in the read: the look decides on all she watches (`wide`, its
--   spawners the read's) -- never on one biter of a wave.
local threat = require("commands.combat_threat")
local roam_book = require("commands.roam_book")
local still = require("commands.combat_still")
local rule = require("commands.combat_engage_rule")

local M = {}

function M.read(cid, e, rec, kit, nums, guard)
  local kinds = nums and nums.by_name
  local reach = threat.read_reach(guard, nums, rec and rec.state ~= "heal")
  local group, wide, found = threat.read(e, kinds, reach, rule.skipped(cid, rec))
  -- (judged on every unit that joins the fight: a spawner's call for help of one of its units)
  group, wide = threat.joined(e, group, wide, kinds)
  roam_book.look(e.surface.index, e.position, wide.units, cid)
  local why = #wide.units > 0 and still.threat(cid, e, wide) or nil
  local outnumbered = why and not rule.killable(e, wide, kit, nums)
  if outnumbered or (not rec and #group.units + #group.worms > 0) then
    group, wide.spawners = wide, group.spawners
  end
  group.threat, wide.threat = why, why
  return group, wide, found
end

return M
