-- How a companion's rest after a fight ends (factorio-ai docs/combat.md 3.4; commands/combat_loop.lua's
-- heal; P28).
--
-- Why: a rest ends healed, unhurt or out of time, and a few steps out of a group's way in the middle of
-- it (commands/combat_aside.lua) make no new rest: begun afresh after each, it would keep her from her
-- work for as long as units run about far off.
-- What (`rec`: her loop's record, nil in none; `group`: her look's read):
-- - under_way(rec): whether she rests now -- healing, or stepping aside in the middle of it, until the
--   rest's own end: whoever would send her to a fight asks this;
-- - only_waits(rec, e): whether that rest heals nothing more -- she is healed and waits out the units she
--   fled --: a companion who needs her comes before it;
-- - why_over(rec, e): "healed" after a wound in this fight, else "unhurt";
-- - calm(rec, e, group): whether her fight ends calm: no unit saw her in it (rec.came), she is unhurt,
--   and no unit is in her read nor a threat to her (`group.threat`);
-- - deadline(rec, e, least): the tick her rest ends at the latest -- nil in one under way: its own --:
--   the time a heal of her body takes, `least` at least; of a rest her steps aside interrupted
--   (rec.rest_ends) the one it had (B2).
local threat = require("commands.combat_threat")

local M = {}

function M.under_way(rec)
  if not rec then
    return false
  end
  return rec.state == "heal" or (rec.state == "aside" and rec.rest_ends ~= nil and game.tick <= rec.rest_ends)
end

function M.only_waits(rec, e)
  return rec ~= nil and rec.state == "heal" and e.health >= threat.HEAL_SHARE * e.max_health
end

function M.why_over(rec, e)
  local low = math.min(rec and rec.low or e.health, e.health)
  return low < e.max_health and "healed" or "unhurt"
end

function M.calm(rec, e, group)
  return rec ~= nil and not rec.came and group ~= nil and not group.threat and #group.units == 0
    and M.why_over(rec, e) == "unhurt"
end

function M.deadline(rec, e, least)
  if rec and rec.state == "heal" then
    return nil
  end
  return rec and rec.state == "aside" and rec.rest_ends or math.max(game.tick + threat.heal_ticks(e), least)
end

return M
