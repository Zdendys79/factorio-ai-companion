-- What the other companions' upkeep tasks serve already (factorio-ai docs/mod_upkeep_supply.md,
-- "Common rules"; P4).
--
-- Why: every companion with upkeep on scans the same base. A burner, a furnace, a full output or a lab
-- is served once, not by two walks of which the second comes for nothing. It requires no module, so
-- the scans that only judge may ask it.
-- What: by_others(tasks, cid, target_of): the targets the active tasks of the companions other than
-- `cid` serve, as {[target] = true} -- a task that ended, or whose companion is gone, bars nothing.
-- `tasks` is a part's book: {[cid] = task_id} or {[cid] = {[key] = task_id}} (upkeep_part.lua);
-- target_of(other, key): the target of that task, nil for none (`key`: nil in the first form); by
-- default the key itself.
local M = {}

local function key_itself(_other, key)
  return key
end

function M.by_others(tasks, cid, target_of)
  target_of = target_of or key_itself
  local served = {}
  local function add(task_id, target)
    local t = storage.tasks[task_id]
    if target and t and t.status == "active" then
      served[target] = true
    end
  end
  for other, mine in pairs(tasks) do
    if other ~= cid and type(mine) == "table" then
      for key, task_id in pairs(mine) do
        add(task_id, target_of(other, key))
      end
    elseif other ~= cid then
      add(mine, target_of(other))
    end
  end
  return served
end

return M
