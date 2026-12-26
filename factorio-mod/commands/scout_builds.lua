-- When a scout builds (factorio-ai docs/second_helper.md, "The scout"; P2: a helper standing
-- idle is a bug).
--
-- Why: her spiral is held for most of a run -- a nest near the base stands uncleared --, and she stood
-- at her post meanwhile while one helper built alone. The team pick, her upkeep and the controller's
-- queue depth must agree on when she is a builder.
-- What: she is one while her spiral's record says so (storage.scout_spiral[cid].builds, kept by
-- scout_spiral.lua's judge_part); every other companion always is.
-- Where she builds follows the charting's bound: "base" (the opening needs every pair of hands, and on bare
-- ground no place is a home of hers yet) anywhere a builder may, else at home alone.
--   on(cid)         -- whether scout `cid` is a builder now
--   anywhere(cid, c) -- whether companion `cid` (record `c`) builds wherever a builder may: no scout, or one
--                      whose charting waits for the base's first building-up
--   undisturbed(cid) -- why no chore of the base may hold scout `cid` up now, in words, or nil:
--                      she walks a look the attack of the whole group waits for
--   takes(cid, c)   -- whether companion `cid` (record `c`) gets new tasks of the team
--   works(cid)      -- whether she works for the base still: a builder, or with a task of the team's to
--                      finish (task.lua marks them; a task named to her, a clearing's kit, is none) -- so
--                      long the queue's depth counts her and the upkeep is hers
--   at_work(cid)    -- whether a build is in her hands: a task of the team's of hers that waits neither for
--                      its items nor for a wave or a camp to leave its place (a part her own queue makes is
--                      no such wait: her step goes on once it is made)
local left_craft = require("commands.task_pool_left_craft")
local task_book = require("commands.task_book")

local M = {}

function M.on(cid)
  local spiral = storage.scout_spiral and storage.scout_spiral[cid]
  return spiral ~= nil and spiral.on == true and spiral.builds == true
end

function M.anywhere(cid, c)
  local spiral = storage.scout_spiral and storage.scout_spiral[cid]
  return c.role ~= "scout" or (spiral ~= nil and spiral.on == true and spiral.bound == "base")
end

function M.undisturbed(cid)
  local spiral = storage.scout_spiral and storage.scout_spiral[cid]
  return spiral and spiral.looks and "she looks at the ground an attack waits for" or nil
end

function M.takes(cid, c)
  return c.role ~= "scout" or M.on(cid)
end

-- Whether task `t` (id `task_id`) cannot go on now, whatever she does (at_work).
local function waits(task_id, t)
  return task_book.held(t) or (task_book.parked(t) and not left_craft.under_way(task_id))
end

-- Whether companion `cid` has an open task of the team's, one that can go on now when `now`.
local function has_task(cid, now)
  for task_id, t in task_book.open_of(cid) do
    if t.team and not (now and waits(task_id, t)) then
      return true
    end
  end
  return false
end

function M.works(cid)
  return M.on(cid) or has_task(cid, false)
end

function M.at_work(cid)
  return has_task(cid, true)
end

return M
