-- When a scout builds (factorio-ai docs/second_helper_serine.md, "The scout"; P2: a helper standing
-- idle is a bug).
--
-- Why: her spiral is held for most of a run -- a nest near the base stands uncleared --, and she stood
-- at her post meanwhile while one helper built alone. The team pick, her upkeep and the controller's
-- queue depth must agree on when she is a builder.
-- What: she is one while her spiral's record says so (storage.scout_spiral[cid].builds, kept by
-- scout_spiral.lua's judge_part); every other companion always is.
--   on(cid)         -- whether scout `cid` is a builder now
--   takes(cid, c)   -- whether companion `cid` (record `c`) gets new tasks of the team
--   works(cid)      -- whether she works for the base still: a builder, or with a task of the team's to
--                      finish (task.lua marks them; a task named to her, a clearing's kit, is none) -- so
--                      long the queue's depth counts her and the upkeep is hers
local task_book = require("commands.task_book")

local M = {}

function M.on(cid)
  local spiral = storage.scout_spiral and storage.scout_spiral[cid]
  return spiral ~= nil and spiral.on == true and spiral.builds == true
end

function M.takes(cid, c)
  return c.role ~= "scout" or M.on(cid)
end

function M.works(cid)
  if M.on(cid) then
    return true
  end
  for _, t in task_book.open_of(cid) do
    if t.team then
      return true
    end
  end
  return false
end

return M
