-- A tree or rock on or beside an ore tile keeps the tile from being selected for mining:
-- she clears it the way a player does (commands/clearing.lua: within reach, with the engine's own
-- mining, nearest first) before the tile is given up on. Gather's "mine" state drives this while
-- q.obs_clear is set.
local u = require("commands.init")
local clearable = require("commands.clearable")
local clearing = require("commands.clearing")
local job_release = require("commands.job_release")

local M = {}

M.CLEAR_TICKS = 1500 -- the longest the whole clearing of one ore tile runs
local PAD = 0.5 -- the padding round the ore tile's box (as clear_build_area's)
-- (loose items on the tile do not keep it from being selected)
local ONLY_OBSTACLES = { leave_items = true }

-- Starts the clearing of the ore tile `res` when a tree or rock stands on or beside it.
-- @param c table the companion record
-- @param q table the gather queue (q.obs_clear is set when it starts)
-- @param tile string the tile's key (q.obs_tried is keyed by it)
-- @return boolean true when there is something to clear (the clearing runs from now on)
function M.start(c, q, res, tile)
  local bb = res.bounding_box
  local area = {
    { x = bb.left_top.x - PAD, y = bb.left_top.y - PAD },
    { x = bb.right_bottom.x + PAD, y = bb.right_bottom.y + PAD },
  }
  if not clearable.blocked(c.entity.surface, area) then
    return false
  end
  q.obs_clear = { tile = tile, area = area, st = {}, started = game.tick }
  return true
end

-- Ends the clearing: her mining and walk stop, the queue remembers the tile was tried.
local function finish(cid, c, q, oc, why)
  job_release.release(cid, c.entity, "gather")
  q.obs_clear = nil
  q.obs_tried = q.obs_tried or {}
  q.obs_tried[oc.tile] = true
  local cleared = oc.st.cleared or 0
  u.log_error(
    string.format("gather obstruction: tile %s -- %s (%d cleared)", oc.tile, why or "finished", cleared),
    "gather_queue"
  )
  return cleared > 0 and "cleared" or "none"
end

-- One cycle of the clearing.
-- @return string "busy" (call again next cycle), "cleared" (something came down: select
--   the tile again) or "none" (nothing came down: the caller gives the tile up)
function M.step(cid, c, q)
  local oc = q.obs_clear
  if game.tick - oc.started >= M.CLEAR_TICKS then
    return finish(cid, c, q, oc, "clearing not finished in " .. M.CLEAR_TICKS .. " ticks")
  end
  if clearing.step_area(cid, c, oc.st, oc.area, ONLY_OBSTACLES) == "busy" then
    return "busy"
  end
  return finish(cid, c, q, oc, nil)
end

return M
