-- Room made on a build's footprint by the companion who stands on it (factorio-ai P7, P21).
--
-- Why: a companion waiting for parts, or feeding a machine, stands where she stopped; another one's piece
-- on that very tile is refused for as long as she waits, and the whole build fails for a step of hers.
-- What: ask(cid, q) -- every companion but the builder `cid` who stands still on the footprint of the
-- build `q` ({entity, position, direction}) walks to the nearest free spot off it, within her own work's
-- reach; true when one was sent, false when one stands there and has no spot to go to, nil when none
-- stands there. One who walks or fights leaves by herself: she is not asked. Nor are the
-- players: they are no companions.
local u = require("commands.init")
local body_collision = require("commands.body_collision")
local hand_mining = require("commands.hand_mining")
local stand_spot = require("commands.stand_spot")
local targeting = require("commands.task_pool_targeting")
local walks = require("commands.walk")

local M = {}

-- tiles between the footprint and the spot she walks to: her body's half side, how far short of a spot a
-- walk may stop, and room to spare
local CLEAR = 1.2

-- The test of a spot for the character `e`: off the footprint of `q` by CLEAR, and her work's place
-- `anchor` (nil: none) within `within` tiles -- a pool `step`: one it may be done from.
local function off_footprint(q, e, anchor, within, step)
  local x1, y1, x2, y2 = body_collision.box_at(prototypes.entity[q.entity], q.position, q.direction)
  return function(spot)
    local off = spot.x < x1 - CLEAR or spot.x > x2 + CLEAR or spot.y < y1 - CLEAR or spot.y > y2 + CLEAR
    if not off or anchor == nil then
      return off
    end
    if step then
      return targeting.in_reach(e, step, anchor, spot)
    end
    return u.distance(spot, anchor) <= within
  end
end

-- `other` sent off the footprint of `q`: false, told, when no spot is free.
local function send_off(other, c, q)
  local anchor, within, what, step = stand_spot.work_of(other, c)
  local e = c.entity
  local ok = off_footprint(q, e, anchor, within, step)
  local spot = stand_spot.free_widening(e.surface, e.position, stand_spot.SEARCH_RADIUS, ok, e)
  local place = string.format("a %s's footprint at (%.1f,%.1f)", q.entity, q.position.x, q.position.y)
  if not spot then
    local line = "companion %d stands on %s during %s and no free spot off it is within her work's reach"
    u.log_error(string.format(line, other, place, what), "make_room")
    return false
  end
  hand_mining.stop(other, e)
  -- (onto the spot itself: it may be nearer to her than a walk's usual end)
  local walk = stand_spot.walk_onto(e, spot)
  walk.step_off_until = u.approach_deadline(e.position, spot)
  walks.set(other, walk, "step off")
  local line = "[ai-companion] companion %d stood on %s during %s -- she makes room, to (%.1f,%.1f)"
  log(string.format(line, other, place, what, spot.x, spot.y))
  return true
end

function M.ask(cid, q)
  local sent = nil
  for other in pairs(storage.companions or {}) do
    local c = other ~= cid and u.get_companion(other) or nil
    local bars = c and body_collision.blocks(c.entity, q.entity, q.position, q.direction)
    if bars and stand_spot.is_still(other, c) then
      sent = send_off(other, c, q) or sent or false
    end
  end
  return sent
end

return M
