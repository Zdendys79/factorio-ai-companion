-- A camp's stands, one reckoning for the order and for the fight (factorio-ai docs/combat.md 3.5;
-- P28: a camp's units fall to gun turrets beside the companions' guns).
--
-- Why: the order (nest_safety.judge_camp) and each member's stand at the camp (combat_stand)
-- count the same turrets beside the same guns -- one reckoning, nest_safety.camp_fight -- so a
-- member sent to a camp stands there with the turrets and the rounds the order counted on.
-- What:
-- - shares(group, count, holds): member cid -> the turrets of `count` her stand sets down (in the
--   group's order, as many as she holds -- `holds(m)` --, at most STAND_TURRETS a member), and
--   how many of `count` the stands hold together;
-- - magazines(rounds, count, magazine): the magazines each of `count` turrets is loaded with for
--   its share of the `rounds` they fire.
local backline = require("commands.nest_backline")

local M = {}

function M.shares(group, count, holds)
  local out, left = {}, count
  for _, m in ipairs(group) do
    local n = math.max(0, math.min(backline.STAND_TURRETS, holds(m), left))
    out[m.cid], left = n, left - n
  end
  return out, count - left
end

function M.magazines(rounds, count, magazine)
  return math.ceil(rounds / count / magazine - 1e-9)
end

return M
