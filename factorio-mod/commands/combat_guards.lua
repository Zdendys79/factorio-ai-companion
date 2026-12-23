-- Who guards and who is a refuge in a fight (factorio-ai docs/combat.md 3.4, 3.7).
--
-- Why: a builder's flight runs to a guard companion to fight beside her; whether a companion
-- guards (her role) and whether she may be joined are one question of the roles, asked by the
-- combat loop's flights and errands and by the charting spiral.
-- What:
--   guards(c)            -- whether companion `c` guards (combat_threat.ROLES: her role's)
--   may_join(other, c)   -- whether a builder may run to the guard `c` (companion `other`): a guard
--                           not fighting herself
--   may_arm(other, c)    -- whether the guard `c` is a refuge to fight beside: joinable and armed
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")

local M = {}

function M.guards(c)
  local role = threat.role(c)
  return role ~= nil and role.guard
end

function M.may_join(other, c)
  return M.guards(c) and not (storage.combat_loop and storage.combat_loop[other])
end

function M.may_arm(other, c)
  return M.may_join(other, c) and arms.armed(c.entity) ~= nil
end

return M
