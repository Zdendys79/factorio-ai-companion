-- The pieces of the try a submit resumes, handed to the new task (factorio-ai
-- BuildRequest.resumes: a layout's task cancelled for a hold, or failed by a fight it resumes
-- after, keeps its stage; its next try lays the same plan again).
--
-- Why: what the resumed try laid is this build's, whatever its end. Handed over, the new task's
-- lay takes those pieces as laid (task_pool_lay) and no other piece; its status lists them, so a
-- failure's pick-up takes them too -- no earlier try's piece is left standing unowned; and no
-- other build takes them (piece_owners: an active task holds them).
-- What: keep(result, raw) -- `raw.resumes` the resumed task's id, an ended one (cancelled, failed,
-- done): its `placed` records copied into the submitted task's (`result`: the submit's reply);
-- a live task or anything else changes nothing.
local M = {}

function M.keep(result, raw)
  local t = result.task_id and storage.tasks[result.task_id]
  local id = type(raw) == "table" and tonumber(raw.resumes)
  local earlier = id and storage.tasks[id]
  if not (t and earlier and earlier.status ~= "active") then
    return
  end
  for _, rec in ipairs(earlier.placed or {}) do
    t.placed[#t.placed + 1] = { entity = rec.entity, x = rec.x, y = rec.y, adopted = rec.adopted }
  end
end

return M
