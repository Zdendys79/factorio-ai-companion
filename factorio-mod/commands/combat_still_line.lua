-- The "[combat] #N still" line of a stand in an enemy's reach (factorio-ai docs/combat.md 3.7):
-- what holds her, read from every mechanism that may move her.
--
-- Why: a stand in reach kills her and the mechanism that held her is in no other line.
-- What: tell(cid, e, rec, since, danger, seen) logs her place, the reach (the structure `danger`,
-- else the units of `seen` that see her and the nearest one's distance), her fight's state and
-- step, her task id, step type and status, her walking and mining state, her walk's target, who
-- set it and its path request, her crafting queue and the owners of her walk (her fight, her task,
-- her queues holding work, her charting spiral).
local M = {}

-- Her task now: "task <id> <step type> <status>", or "no task".
local function task_of(cid)
  local active = storage.active_step and storage.active_step[cid]
  local task = active and storage.tasks and storage.tasks[active.task_id]
  if not task then
    return "no task"
  end
  local step = task.steps and task.steps[task.cursor]
  return string.format("task %s %s %s", tostring(active.task_id), step and step.type or "none",
    tostring(task.status))
end

-- Her walk now: its target and whether a path request waits, or "no walk".
local function walk_of(cid)
  local q = storage.walking_queues and storage.walking_queues[cid]
  if not q then
    return "no walk"
  end
  local t = q.target
  local target = t and string.format("(%.1f,%.1f)", t.x or t[1] or 0, t.y or t[2] or 0) or "none"
  return string.format("walk to %s by=%s path=%s pending=%s", target, tostring(q.by or "?"),
    q.path and "yes" or "no", tostring(q.path_pending == true))
end

-- The mechanisms that may move her (the owners of her walk): her fight, her task, and every queue
-- of hers that holds work, "none" when nothing does.
local MOVERS =
  { "build_queues", "harvest_queues", "gather_queues", "fuel_queues", "craft_queues", "scout_spiral" }

local function owners_of(cid, rec)
  local owners = {}
  if rec and rec.state ~= "idle" then
    owners[#owners + 1] = "combat"
  end
  if storage.active_step and storage.active_step[cid] then
    owners[#owners + 1] = "task"
  end
  for _, name in ipairs(MOVERS) do
    local held = storage[name] and storage[name][cid]
    if held and held.on ~= false then -- (a spiral switched off holds none)
      owners[#owners + 1] = name
    end
  end
  return #owners > 0 and table.concat(owners, ",") or "none"
end

-- The distance of the nearest of `seen` (threat reads), or 0.
local function nearest(seen)
  local best = math.huge
  for _, one in ipairs(seen) do
    best = math.min(best, one.distance)
  end
  return #seen > 0 and best or 0
end

-- What holds her, as one text.
local function holds(cid, e, rec)
  local walking = e.walking_state or {}
  local mining = e.mining_state or {}
  return string.format("fight=%s step=%s %s walking=%s mining=%s %s crafting=%d owner=%s",
    rec and rec.state or "idle", rec and rec.step and tostring(rec.step) or "none", task_of(cid),
    tostring(walking.walking == true), tostring(mining.mining == true), walk_of(cid),
    e.crafting_queue_size or 0, owners_of(cid, rec))
end

-- The one line of a stand since tick `since`: where she stands, in whose reach (the structure
-- `danger`, else the units of `seen` that see her), what holds her.
function M.tell(cid, e, rec, since, danger, seen)
  local p = e.position
  local reach = danger and string.format("%s at (%.0f,%.0f)", danger.name, danger.x, danger.y)
    or string.format("%d units that see her (nearest %.1f tiles)", #seen, nearest(seen))
  log(string.format("[ai-companion] [combat] #%d still tick=%d at (%.1f,%.1f) %d ticks in reach of %s: %s",
    cid, game.tick, p.x, p.y, game.tick - since, reach, holds(cid, e, rec)))
end

return M
