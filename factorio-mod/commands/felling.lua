-- One thing she stands within reach of brought down by her own hands -- a tree, a rock, a building
-- picked up: the one act every job runs that clears its way or its site so (the clearing of a site
-- clearing.lua, her walk's walk_clearing.lua, a backline's spots and turrets nest_backline_fell.lua,
-- nest_backline_place.lua).
--
-- Why: the room for what it yields and the bound of its mining come with the act, so no job mines on
-- at what cannot come down (with no room the engine keeps mining it for ever). What a thing that
-- stays up means -- room made, passed, another spot -- and her walk to it are the job's.
-- What:
--   REACH                       -- tiles: from this near a tree comes down
--   MINE_TICKS                  -- the longest she mines one thing
--   reach_point(target, from)   -- the point of `target` she reaches it at from `from`
--   ran(clock, target)          -- how long a job has been at `target` without a break
--   mine(cid, e, clock, target, spot, most) -- one cycle of it
-- This module requires no job's module (the room test is upkeep_room's): the fight's modules load
-- it too.
local clearable = require("commands.clearable")
local hand_mining = require("commands.hand_mining")
local Room = require("commands.upkeep_room")

local M = {}

-- (the engine's own mining reach is ~2.7: a tree 3.3 off never came down)
M.REACH = 2.5
M.MINE_TICKS = 900

-- A target wider than this (half its box side; a tree's box is under it) is reached from its
-- edge, not from its centre (a crash-site wreck's centre lies inside its own collision box:
-- nobody can stand there).
local BIG_HALF = 1.4

-- Its centre for a small target; for a big one the point of its box nearest to `from`.
function M.reach_point(target, from)
  local bb = target.selection_box
  if not bb then
    return target.position
  end
  local hx = (bb.right_bottom.x - bb.left_top.x) / 2
  local hy = (bb.right_bottom.y - bb.left_top.y) / 2
  if hx <= BIG_HALF and hy <= BIG_HALF then
    return target.position
  end
  return {
    x = math.min(math.max(from.x, bb.left_top.x), bb.right_bottom.x),
    y = math.min(math.max(from.y, bb.left_top.y), bb.right_bottom.y),
  }
end

-- Why: a job's bound measures what does not come away, never the time a fight or a heal took her from
-- it, nor what she did to another target. What: the ticks since the job began at `target`, asked every
-- cycle; anew from 0 for another target and once it was not asked for longer than a hold on her
-- mining lasts (hand_mining.HELD_TICKS).
-- @param clock table the job's, a fresh {} at first, kept from cycle to cycle: {key, since, last}
function M.ran(clock, target)
  local key, now = clearable.key(target), game.tick
  if clock.key ~= key or now - clock.last > hand_mining.HELD_TICKS then
    clock.key, clock.since = key, now
  end
  clock.last = now
  return now - clock.since
end

-- @param clock table the job's clock of its mining (M.ran)
-- @param spot table|nil where she mines it (default: its centre)
-- @param most number|nil the longest she mines it (default MINE_TICKS)
-- @return string "mining"; "full" (her inventory does not take what it yields) or "spent" (not down
--   in that time, mined without a break): she mines nothing then
function M.mine(cid, e, clock, target, spot, most)
  if not Room.room_for(e.get_main_inventory(), target) then
    hand_mining.stop(cid, e)
    return "full"
  end
  if M.ran(clock, target) >= (most or M.MINE_TICKS) then
    hand_mining.stop(cid, e)
    return "spent"
  end
  hand_mining.start(cid, e, target, spot)
  return "mining"
end

return M
