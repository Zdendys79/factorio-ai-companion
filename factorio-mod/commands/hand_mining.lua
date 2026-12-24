-- Her own mining of one entity (an ore tile, a tree, a rock, a building picked up), the way a
-- player holds the mine button: the one place that starts, holds and stops it.
--
-- Why: the engine runs the mining itself -- its time, her speed, the yield into her inventory --
-- and only of the entity she has SELECTED: mining set without a selection that took brings
-- nothing, for ever and without an error; mining set again while she mines the entity restarts
-- its countdown, so it never comes down. And mining nobody holds any more must be told from
-- mining somebody does (queues_harvest's stray-mining check).
-- What:
--   start(cid, e, entity, position) -- she mines `entity`; asked every cycle, it is held
--   renew(cid)                      -- her mining goes on for a job that starts each entity once
--   stop(cid, e)                    -- whatever she mines, she stops
--   mining(cid)                     -- whether a job holds her mining now
--   HELD_TICKS                      -- how long a hold lasts that nobody renews
--   REACH                           -- tiles: from this near a thing (a tree, a rock, a building) comes down
-- `cid` is the companion's id, `e` her character. Which entity, how long at most and which ones are
-- given up is the caller's. This module requires nothing: every job that mines requires it.
local M = {}

-- ticks: a job that has not held her mining for this long mines no more (each job's cycle is 5)
M.HELD_TICKS = 60
-- (the engine's own mining reach is ~2.7: a tree 3.3 off never came down)
M.REACH = 2.5

function M.renew(cid)
  storage.hand_mining = storage.hand_mining or {}
  storage.hand_mining[cid] = game.tick
end

function M.stop(cid, e)
  if storage.hand_mining then
    storage.hand_mining[cid] = nil
  end
  e.mining_state = { mining = false }
end

-- @param position table where she mines it (default: the entity's centre)
-- @return boolean false when the engine did not take the selection: she mines nothing then
function M.start(cid, e, entity, position)
  local changed = e.selected ~= entity
  if changed then
    e.selected = entity
    if e.selected ~= entity then
      M.stop(cid, e)
      return false
    end
  end
  if changed or not e.mining_state.mining then
    e.mining_state = { mining = true, position = position or entity.position }
  end
  M.renew(cid)
  return true
end

function M.mining(cid)
  local held = storage.hand_mining and storage.hand_mining[cid]
  return held ~= nil and game.tick - held <= M.HELD_TICKS
end

return M
