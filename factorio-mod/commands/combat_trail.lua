-- A companion's trail (factorio-ai docs/combat.md 3.7; commands/combat_flight.lua): the ground she walked
-- unthreatened out of a fight and on a clearing's walk.
--
-- Why: the way she came by is the one way out she knows to have been free: an unarmed, homeward or stuck
-- flight tries it first.
-- What:
-- - note(cid, e): her place noted once she is GAP from the trail's newest point, its newest POINTS kept;
-- - ways(cid, p, reach): the trail as ways from `p`, the oldest point first (her way in), each {dx, dy,
--   length} at most `reach` long; none within ARRIVE.
-- storage.combat_trail[cid] = {{x, y}...}, the oldest first
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")

local M = {}

M.GAP = threat.SIGHT -- tiles between two points of her trail (each within her sight of the last)
M.POINTS = 4 -- points of her trail kept: her last 128 tiles (GAP x 4)

function M.ways(cid, p, reach)
  local out = {}
  for _, q in ipairs(storage.combat_trail and storage.combat_trail[cid] or {}) do
    local dx, dy, length = geometry.heading(p, q)
    if length > u.ARRIVE then
      out[#out + 1] = { dx, dy, math.min(reach, length) }
    end
  end
  return out
end

function M.note(cid, e)
  storage.combat_trail = storage.combat_trail or {}
  local trail = storage.combat_trail[cid] or {}
  storage.combat_trail[cid] = trail
  local last = trail[#trail]
  if last and u.distance(last, e.position) < M.GAP then
    return
  end
  trail[#trail + 1] = { x = e.position.x, y = e.position.y }
  if #trail > M.POINTS then
    table.remove(trail, 1)
  end
end

return M
