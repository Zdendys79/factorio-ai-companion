-- What a companion has under way and what is kept of her, ended in one place.
--
-- Why: a dozen modules keep a book by her id (storage.<name>[cid]). A stop that missed one left her
-- half running, and one missed at her removal passed to the next companion of that id: a walk to
-- finish, a call home, a fight's hold.
-- What:
--   stop(cid, c)  -- all she does now ends (/fac_companion_stop_all): her running pool step and
--                    the one a fight or a wave holds for her (their tasks cancelled), her gather,
--                    harvest, craft and build, her fight, her queued command, her walk. Her other
--                    submitted tasks, her upkeep and a scout's spiral go on. Returns the names of
--                    what was stopped.
--   forget(cid)   -- she is gone (removed, found dead) or comes anew under a used id: what she does
--                    ends the same way, what she carries lies at her feet, her body, name and map
--                    marker go, every book of hers is dropped and her open tasks fail, told to their
--                    submitter. Returns the items dropped, nil when she had no body.
-- A job is ended by its owner's own end first (a stand's turrets are booked to be picked up, a nest
-- clearing of hers is told), then the books are dropped. Kept: her death's record
-- (storage.dead_companions), her upkeep's switch and the tasks' records.
local arms_ready = require("commands.arms_ready")
local camp_hold = require("commands.camp_hold")
local carry = require("commands.inventory_carry")
local aside = require("commands.combat_aside")
local combat_loop = require("commands.combat_loop")
local dispatch = require("commands.task_pool_dispatch")
local hand_mining = require("commands.hand_mining")
local queues = require("commands.queues")
local requests = require("commands.controller_requests")
local relief = require("commands.upkeep_relief")
local marks = require("commands.roam_marks")
local step_end = require("commands.task_pool_tick_common")
local stand_in = require("commands.upkeep_stand_in")
local surplus = require("commands.upkeep_surplus")
local task_pool = require("commands.task_pool")
local walks = require("commands.walk")

local M = {}

-- every storage table keyed by a companion's id that a removed companion leaves behind
M.BOOKS = {
  "active_step",
  "activity",
  "build_queues",
  "combat_camp_off",
  "combat_camp_try",
  "combat_counts",
  "combat_defend_answer",
  "combat_defend_way",
  "combat_health",
  "combat_help",
  "combat_loop",
  "combat_outlives",
  "combat_stand",
  "combat_still",
  "combat_stranded",
  "combat_trail",
  "controller_hold_since",
  "controller_request_results",
  "controller_requests",
  "controller_walk_end",
  "controller_walk_open",
  "craft_queues",
  "dodge",
  "gather_queues",
  "hand_crafts",
  "hand_mining",
  "harvest_queues",
  "held_step",
  "home_recall",
  "inv_count_cache",
  "inventory_watch_last",
  "mill_at",
  "nest_clear",
  "no_route_since",
  "no_stand_why",
  "orbit_sense",
  "refuge_wait",
  "reserved_by",
  "scout_spiral",
  "stand_holds",
  "stock_surplus",
  "threat_course",
  "threat_near",
  "wait_yields",
  "walk_last_arrived",
  "walk_last_outcome",
  "walk_preempts",
  "walking_queues",
  "wave_wait",
  "worm_hits",
}

-- The entry of companion `cid` in the storage table `name`, or nil.
local function entry(name, cid)
  return storage[name] and storage[name][cid]
end

-- Her jobs outside the pool's step ended, her walk last (a job's end may leave one); `c` is nil when
-- she has no body. The names of those that ran are added to `stopped`.
local function stop_jobs(cid, c, stopped)
  local body = c and c.entity
  local function note(name, ran)
    if ran then
      stopped[#stopped + 1] = name
    end
  end
  note("gather", step_end.end_gather(cid, c))
  note("harvest", entry("harvest_queues", cid) and queues.stop_harvest(cid).stopped)
  note("craft", entry("craft_queues", cid) and queues.stop_craft(cid).stopped)
  if entry("build_queues", cid) then
    storage.build_queues[cid] = nil
    note("build", true)
  end
  note("combat", combat_loop.busy(cid))
  combat_loop.stop(cid, body)
  note("queued command", requests.cancel(cid))
  note("walk", walks.get(cid) ~= nil)
  if storage.controller_walk_open then
    storage.controller_walk_open[cid] = nil -- (stopped, not taken: no later walk reads as its end)
  end
  walks.stop(cid, body)
  if body then
    hand_mining.stop(cid, body)
  end
end

-- The task `task_id` (nil: none) cancelled, its name added to `stopped`.
local function cancel_task(task_id, stopped)
  if task_id and task_pool.cancel_task(task_id).cancelled then
    stopped[#stopped + 1] = "task " .. task_id
  end
end

function M.stop(cid, c)
  local stopped = {}
  local active = entry("active_step", cid)
  cancel_task(active and active.task_id, stopped)
  cancel_task(dispatch.held_task(cid), stopped) -- (the pool would resume it first once she is idle)
  stop_jobs(cid, c, stopped)
  return stopped
end

-- Her name over her head and her map marker destroyed.
local function drop_signs(cid, record)
  local marker = entry("companion_markers", cid)
  if marker then
    if marker.valid then
      marker.destroy()
    end
    storage.companion_markers[cid] = nil
  end
  if record and record.label and record.label.valid then
    record.label.destroy()
  end
end

function M.forget(cid)
  local record = storage.companions[cid]
  local c = record and record.entity and record.entity.valid and record or nil
  local active = entry("active_step", cid)
  if active then
    step_end.drop_step(cid, c, active, storage.tasks[active.task_id])
  end
  stop_jobs(cid, c, {})
  drop_signs(cid, record)
  local dropped = nil
  if c then
    dropped = carry.spill_all(c.entity, cid)
    c.entity.destroy()
  end
  storage.companions[cid] = nil
  task_pool.fail_orphans() -- (before the books: a failed task gives back what it had reserved)
  camp_hold.forget(cid)
  aside.forget(cid)
  arms_ready.forget(cid)
  marks.forget(cid)
  if storage.upkeep then
    (storage.upkeep.arms_only or {})[cid] = nil -- (a new companion's upkeep is switched anew)
    stand_in.forget(cid)
    relief.forget(cid)
    surplus.forget(cid)
  end
  for _, name in ipairs(M.BOOKS) do
    if storage[name] then
      storage[name][cid] = nil
    end
  end
  return dropped
end

return M
