-- The "[combat] #N still" line of a stand in an enemy's reach (factorio-ai docs/combat.md 3.7):
-- what holds her, read from every mechanism that may move her.
--
-- Why: a stand in reach kills her and the mechanism that held her is in no other line.
-- What: tell(cid, e, rec, since, danger, seen) logs her place, the reach (the structure `danger`,
-- else the units of `seen` that see her and the nearest one's distance), her fight's state and
-- step, her task id, step type and status, her walking and mining state, her walk (walk_of: its
-- target, who set it, its path request, its next waypoint and the steering's stuck counts -- told by a
-- flight's progress, a stalled walk and the backline's too), her crafting queue and the owners of her
-- walk (her fight, her task, her queues holding work, her charting spiral).
local activity = require("commands.activity")
local walks = require("commands.walk")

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

-- Her path's next waypoint: "wp i/n at (x,y)" (", destroy" when the route needs something
-- destroyed there), "" with no path.
local function waypoint_of(q)
  local node = q.path and q.path[q.path_idx or 1]
  if not node then
    return ""
  end
  local p = node.position
  return string.format(" wp %d/%d at (%.1f,%.1f)%s", q.path_idx or 1, #q.path, p.x, p.y,
    node.needs_destroy_to_reach and ", destroy" or "")
end

-- Her route: its state, whether one is asked for, its next waypoint.
local function route_of(q)
  local path = q.path and "yes" or (q.path_failed_tick and "missed") or "no"
  return string.format("path=%s pending=%s%s", path, tostring(q.path_pending == true), waypoint_of(q))
end

-- How she comes on along it: the updates she did not move, the ticks she came no nearer to the waypoint,
-- her bypasses and the updates left of the one under way.
local function steering_of(q)
  return string.format("stuck=%d stall=%d bypass=%d left=%d", q.stuck_ticks or 0, q.waypoint_stall_ticks or 0,
    q.bypass_attempts or 0, q.bypass_ticks or 0)
end

-- Her walk now: its target, who set it, its route (path: yes, no, or missed -- the last request found
-- none or was put off), her way along it -- or "no walk".
function M.walk_of(cid)
  local q = walks.get(cid)
  if not q then
    return "no walk"
  end
  local t = q.target
  local target = t and string.format("(%.1f,%.1f)", t.x or t[1] or 0, t.y or t[2] or 0) or "none"
  return string.format("walk to %s by=%s %s %s no_path=%s", target, tostring(q.by or "?"), route_of(q),
    steering_of(q), tostring(q.no_path_tick or "none"))
end

-- the job books the line tells of apart: her walk, her fight
local TOLD_APART = { walking = true, combat = true }

-- The mechanisms that may move her (the owners of her walk): her fight, her task, every other job
-- book of hers with an entry, her hand crafts and her charting spiral -- "none" when nothing does.
local function owners_of(cid, rec)
  local owners = {}
  local function add(name, held)
    if held then
      owners[#owners + 1] = name
    end
  end
  local function entry(book)
    return storage[book] and storage[book][cid]
  end
  add("combat", rec and rec.state ~= "idle")
  add("task", entry("active_step"))
  for _, job in ipairs(activity.JOB_BOOKS) do
    add(job.book, not TOLD_APART[job.name] and entry(job.book))
  end
  add("craft_queues", entry("craft_queues"))
  local spiral = entry("scout_spiral")
  add("scout_spiral", spiral and spiral.on ~= false) -- (a spiral switched off holds none)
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
    tostring(walking.walking == true), tostring(mining.mining == true), M.walk_of(cid),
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
