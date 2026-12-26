-- What a job of hers leaves running, stopped: the one act of every end of a job.
--
-- Why: a task's step, a build, a gather or a fight can end in any of its states -- done, failed,
-- cancelled, past its bound, given way to another --, and what one state started and another end did not
-- stop belongs to nobody: such a walk holds her from every other work for as long as she does not
-- arrive, such a mining runs on at a thing no job asked for.
-- What: release(cid, e, job) -- her mining, the walks of the job `job` (commands/walk.lua JOB_OF; nil: it
-- walks her not itself) and that of the clearing it did (commands/clearing.lua works for every job) stop;
-- her body `e` stands when no walk of hers is left (nil: she is gone, only the books are ended). A walk
-- of any other job -- a fight that took her meanwhile -- goes on.
-- This module requires the owners of her walk and of her mining only: whoever starts a job requires it.
local hand_mining = require("commands.hand_mining")
local walks = require("commands.walk")

local M = {}

function M.release(cid, e, job)
  if e then
    hand_mining.stop(cid, e)
  end
  local stopped = walks.stop_of(cid, "clearing") or walks.stop_of(cid, job)
  if stopped and e then
    walks.still(e)
  end
end

return M
