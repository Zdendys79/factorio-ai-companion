-- The task pool's idle dispatch (task_pool.lua tick): which companions are free for a
-- step -- not held by a step, a walk, a job of another queue or the controller's walk just
-- ended -- and the start of the step (or the controller's queued command) picked for them.
-- A step a fight held (M.hold, storage.held_step[cid] = task id) is resumed first, before any
-- other step or command, once she is free -- while its task is still hers and active and its
-- needs are met; a wave on its way lets the next best go meanwhile, the hold kept.
-- A step a wave or a camp holds (wave_guard.blocks) holds only its own task (wave_guard.hold_task):
-- the dispatch goes on with her next task whose place and way are free, by the pool's ranks and
-- choice; the held one is left out of the pick until its next look (every wave_guard.RECHECK
-- ticks), a start looked at along its whole way, and taken up as soon as it is free.
-- A step refused with no way round a seen nest's keep-off fails its task (its retry lands on a
-- partner: commands/team.lua) and recalls her (commands/home_recall.lua; never on a peaceful
-- map nor while she is home, combat_defend.is_home: a partner goes): her walk home
-- holds the pool as any walk does; while she has none (a stranding's hold, a refused way held) a
-- step that would walk her is passed over and kept (home_recall.away; told once a step; no wave's
-- skip: start_step) and the next is tried, so a step she does where she stands goes on -- no step
-- walks her off while she is called home, none is held by her walk home when it goes on.
local u = require("commands.init")
local targeting = require("commands.task_pool_targeting")
local requests = require("commands.controller_requests")
local activity = require("commands.activity")
local pick = require("commands.task_pool_pick")
local team = require("commands.team")
local ledger = require("commands.task_pool_ledger")
local stand_spot = require("commands.stand_spot")
local wave_guard = require("commands.wave_guard")
local camp_hold = require("commands.camp_hold")
local nest_way = require("commands.walk_nest_way")
local priority = require("commands.priority")
local recall = require("commands.home_recall")
local walks = require("commands.walk")
local defend = require("commands.combat_defend")
local task_book = require("commands.task_book")

local M = {}

local step_target_pos = targeting.step_target_pos

-- the steps a wave or a camp holds back that one dispatch passes over for the next best (each left
-- out of the pick until its next look: the next dispatch goes on past them)
local WAVE_SKIPS = 8

-- an ended gather / build entry ("done" / "failed") keeps holding the pool this long
-- after its job ended -- its caller's status poll has time to read the result before a
-- pool step's start_gather / start_build would overwrite it (review); after that it
-- holds nothing (live: a gather whose status nobody read -- its caller had given up --
-- blocked every task until the next gather). At least ENDED_GRACE_TICKS, and about
-- ENDED_GRACE_REAL_S of real time at a high game speed (60 ticks a second x speed).
local ENDED_GRACE_TICKS = 600
local ENDED_GRACE_REAL_S = 1

-- The read window in game ticks now (ENDED_GRACE_TICKS, or ENDED_GRACE_REAL_S of real
-- time at a high game speed).
local function read_window()
  return math.max(ENDED_GRACE_TICKS, 60 * ENDED_GRACE_REAL_S * game.speed)
end

-- The queues outside the pool whose job holds it, by the name of their hold: a running entry holds;
-- of those with a read window (`read`: their ended entry waits for its caller's status poll) an entry
-- that ended within it does too -- a pool step could overwrite its result (an entry without
-- run_end_tick, an older save, holds only while running). The one table of them (busy_elsewhere,
-- task_pool_diag.lua).
local HOLDING = {
  { name = "gather", book = "gather_queues", read = true },
  { name = "build", book = "build_queues", read = true },
  { name = "harvest", book = "harvest_queues", read = false },
}

-- Whether the queue `row` (HOLDING) holds the pool for companion `cid`.
local function queue_holds(row, cid)
  local q = storage[row.book] and storage[row.book][cid]
  if activity.running(q) then
    return true
  end
  if not row.read or type(q) ~= "table" or q.run_end_tick == nil then
    return false
  end
  return game.tick - q.run_end_tick < read_window()
end

-- the controller's walks holding the pool without a break longer than this let it pick
-- again (review: back-to-back service walks shut every upkeep task out -- a hand-fed
-- boiler could run dry); its holds count from storage.controller_hold_since
local HOLD_STARVE_TICKS = 3600

-- Whether the controller's own walk (fac_move_to) ended within the read window
-- (storage.controller_walk_end, control.lua): its controller has not read the arrival
-- yet -- a pool step taking her now walked her off before the poll, and the controller's
-- wait read that as stuck (factorio-ai smoke_no_give_up11). Not once such holds have
-- lasted HOLD_STARVE_TICKS without a break (note_controller_hold). Read-only.
local function controller_walk_held(cid)
  local ended = storage.controller_walk_end and storage.controller_walk_end[cid]
  if ended == nil or game.tick - ended >= read_window() then
    return false
  end
  local since = storage.controller_hold_since and storage.controller_hold_since[cid]
  return since == nil or game.tick - since < HOLD_STARVE_TICKS
end

-- The idle dispatch's book of the holds (controller_walk_held): the tick the current
-- unbroken hold began, dropped once no walk holds (its window over) or the pool picked.
local function note_controller_hold(cid, picked)
  storage.controller_hold_since = storage.controller_hold_since or {}
  local ended = storage.controller_walk_end and storage.controller_walk_end[cid]
  local in_window = ended ~= nil and game.tick - ended < read_window()
  if picked or not in_window then
    storage.controller_hold_since[cid] = nil
  elseif storage.controller_hold_since[cid] == nil then
    storage.controller_hold_since[cid] = game.tick
  end
end

-- What of the controller's jobs holds the pool for companion `cid`: {<name of a HOLDING queue> =
-- whether it does, controller_walk = whether her walk just ended does}.
function M.pool_holds(cid)
  local holds = { controller_walk = controller_walk_held(cid) }
  for _, row in ipairs(HOLDING) do
    holds[row.name] = queue_holds(row, cid)
  end
  return holds
end

-- Whether a job outside the pool holds companion `cid`: a queue's (HOLDING), the controller's walk
-- just ended, or a fight (commands/combat_loop.lua). Why: M.dispatch_idle.
local function busy_elsewhere(cid)
  if (storage.combat_loop and storage.combat_loop[cid]) ~= nil then
    return true
  end
  for _, held in pairs(M.pool_holds(cid)) do
    if held then
      return true
    end
  end
  return false
end

-- The step of task `task_id` started for `c`: a walk to its target first when it is out
-- of the step's reach or she stands where she may not stop (a belt, a rail: stand_spot) -- the
-- walk's stop within the step's reach of its target, a wire step's anywhere within her reach of
-- all its ends (targeting.in_reach) --, else acted on at once. False when its
-- place or her way to it lies in a wave at the base (not started: she waits off it); past a
-- camp's hold her walk goes round its sight where a way round was found (camp_hold.round), else
-- the step is refused (failed with its cause: never walked into that camp's sight); her walk
-- goes round a seen nest's keep-off it would enter, planned by the test her flight looks ahead by
-- and kept out of the camps' sight (walk_nest_way: a walk planned clear never makes her flee),
-- else the step is refused at once as a step a fight held, naming that nest.
local function start_step(cid, c, task_id)
  local t = storage.tasks[task_id]
  local step = t.steps[t.cursor]
  local pos = step_target_pos(t, step)
  local reach = pos and targeting.step_reach(c.entity, step)
  local wave = wave_guard.blocks(cid, c.entity, pos, reach, nil, task_id)
  if wave and wave.refused then
    task_book.release(t)
    log(string.format("[ai-companion] [combat] #%d refuses task %d: %s", cid, task_id, wave.refused))
    ledger.step_failed(task_id, wave.refused, game.tick, activity.walked(cid))
  elseif wave then
    wave_guard.hold_task(t) -- (it alone waits: the next task meanwhile)
  end
  if wave then
    return false
  end
  task_book.release(t)
  local here = c.entity.position
  if pos and (not targeting.in_reach(c.entity, step, pos, here) or not stand_spot.may_stop(c.entity)) then
    if recall.away(cid) then -- (called home or stranded: a step that walks her waits, kept: home first)
      if t.passed_over ~= t.cursor then
        t.passed_over = t.cursor
        log(string.format("[ai-companion] [combat] #%d passes task %d over: called home first", cid, task_id))
      end
      return false, true
    end
    local ways, refused = nest_way.plan(c.entity, pos, camp_hold.round(cid, task_id))
    if not ways then
      log(string.format("[ai-companion] [combat] #%d refuses task %d: %s", cid, task_id, refused))
      ledger.step_failed(task_id, refused, game.tick, activity.walked(cid))
      if not (c.entity.surface.peaceful_mode or defend.is_home(cid, c.entity)) then
        recall.book(cid, refused, nil, c.entity.position) -- (not home: home first; none on a peaceful map)
      end
      return false
    end
    walks.set(cid, nest_way.routed(ways, stand_spot.walk_step(pos, step)), "pool step")
    -- approach_deadline (2026-07-08/09, live-caught: run_reactive's own new
    -- async-pending stale-exemption -- added specifically to stop penalizing
    -- LEGITIMATE in-flight task-pool work -- immediately started firing its
    -- "task-pool work pending for 40 actions with no resolution" backstop
    -- repeatedly, live, meaning this "walking" state genuinely never resolves
    -- on its own sometimes). Root cause: unlike EVERY OTHER queue type in this
    -- codebase (queues.lua's tick_gather_queues/tick_build_queues), this generic
    -- task-pool "walking" state (tick()'s own handler right above) had NO
    -- deadline at all -- if storage.walking_queues[cid] never clears (a
    -- persistently blocked approach, or some other queue silently claiming the
    -- companion mid-walk), active.state just sits at "walking" forever, the
    -- task never transitions to done/failed, and Python's own task_status()
    -- poll waits indefinitely. Distance-scaled exactly like
    -- tick_gather_queues' own q.approach_deadline (25 ticks/tile, floor 1800)
    -- for consistency with the rest of the codebase's convention.
    local from = c.entity.position
    local walk_deadline = u.approach_deadline(from, pos, nest_way.length(from, ways, pos))
    -- step_start_tick (2026-07-28, action-timing instrumentation): stamped
    -- once here, when the step FIRST enters active_step -- covers the
    -- walking phase too, so the eventual step_ticks entry (see M.tick's own
    -- cursor-advance sites) reflects the full wall-to-wall duration, not
    -- just the "acting" sub-phase. Never reset by the later
    -- walking->acting transition (M.tick just flips active.state in place).
    -- route_extend: the walk's first route may extend the deadline to its length
    -- (walk_path.lua on_path_finished)
    storage.active_step[cid] = {
      task_id = task_id,
      state = "walking",
      approach_deadline = walk_deadline,
      step_start_tick = game.tick,
      route_extend = true,
      step_start_walked = activity.walked(cid),
    }
  else
    storage.active_step[cid] = {
      task_id = task_id,
      state = "acting",
      step_start_tick = game.tick,
      step_start_walked = activity.walked(cid),
    }
  end
  t.turn_due = nil -- (its turn taken: task_pool_pick.mark_turn_due)
  return true
end

-- The step a fight held for companion `cid`: noted for its resume (module header).
function M.hold(cid, task_id)
  storage.held_step = storage.held_step or {}
  storage.held_step[cid] = task_id
end

-- The id of the task whose step is held for companion `cid` (M.hold), nil when none is; a hold
-- whose task is no longer hers and active is dropped.
function M.held_task(cid)
  local task_id = storage.held_step and storage.held_step[cid]
  if not task_id then
    return nil
  end
  local t = storage.tasks[task_id]
  if t and t.status == "active" and t.cid == cid and t.cursor <= #t.steps then
    return task_id
  end
  storage.held_step[cid] = nil
  return nil
end

-- The held step resumed (module header): whether it started.
local function resume_held(cid, c)
  local task_id = M.held_task(cid)
  if not task_id then
    return false
  end
  local t = storage.tasks[task_id]
  if not (targeting.task_ready(t) and task_book.look_due(t)) or not start_step(cid, c, task_id) then
    return false -- (its needs, or a wave on its way: the next best meanwhile, the hold kept)
  end
  storage.held_step[cid] = nil
  log(string.format("[ai-companion] [combat] #%d resumes task %d at step %d", cid, task_id, t.cursor))
  return true
end

-- The idle companion `cid` gets the held step (resume_held), else the best step or the
-- controller's queued command, started; a step a wave at the base holds back gives way to the
-- next best (WAVE_SKIPS at most), so work off the wave goes on while it lasts.
local function dispatch(cid, c)
  local away = recall.stands(cid) -- (a recall this dispatch books ends it: home first)
  if resume_held(cid, c) then
    note_controller_hold(cid, true)
    return
  end
  local blocked = {}
  -- (the pool had its turn: an unbroken hold of the controller's walks starts anew)
  note_controller_hold(cid, true)
  local looks, first = 0, true
  while looks < WAVE_SKIPS do
    local task_id = pick.pick_next(cid, c, first, blocked)
    first = false
    if task_id == pick.CONTROLLER then
      -- the controller's queued command starts now; its own queue holds the pool
      -- from here (busy_elsewhere / walking_queues)
      requests.run(cid)
      return
    elseif not task_id then
      -- (an idle helper may take another's task not started: its step on the next dispatch)
      team.hand_over(cid, c, ledger)
      return
    elseif blocked[task_id] then
      return -- (each task tried once a dispatch: a passed step counts no skip)
    end
    local started, passed = start_step(cid, c, task_id)
    if started or (not away and recall.stands(cid)) then
      return
    end
    blocked[task_id] = true
    looks = looks + (passed and 0 or 1) -- (a step passed over is no wave's skip)
  end
end

-- Companion(s) currently idle -> pick the next (task, step) to start.
-- MUST also check storage.walking_queues[cid] is empty, not just active_step[cid]
-- (2026-07-08, Zdendys live-caught via a movement/distance statistics review: "could
-- not reach furnace" firing even at trivial distances like 12-18 tiles, proving this
-- was never about map layout). active_step[cid] only tracks whether the TASK POOL
-- itself is driving this companion -- it says nothing about an UNRELATED walk Python
-- may have just started via /fac_move_to (e.g. spatial_bc.py's go_to() for furnace
-- servicing, iron_drill upgrade, etc.), which sets storage.walking_queues[cid]
-- directly without ever touching active_step[cid]. Without this guard, THIS loop
-- runs every tick and, the moment a task-pool task is ready to walk somewhere, freely
-- overwrites storage.walking_queues[cid] mid-flight -- silently discarding whatever
-- unrelated destination Python had just set, so the companion walks toward the
-- task-pool's target instead while Python's wait_arrive() keeps blocking on a
-- destination she was never actually walking to anymore. Confirmed live: coal_pair's
-- task-pool build was active in the SAME window as a failed "could not reach furnace"
-- iron_drill-upgrade go_to(), at a distance (12-18 tiles) trivially walkable otherwise.
-- Extended (2026-07-08, task #42, same session as the walking_queues fix above):
-- walking_queues[cid] alone only protects the WALKING phase of gather/build
-- -- once one of those arrives and moves on to its own "acting" phase
-- (mining, placing), walking_queues[cid] clears (arrival) while the
-- companion is STILL busy for that subsystem's purposes. Without also checking
-- these, the task pool could grab a companion mid-mine/mid-build from a
-- direct (non-task-pool) command and redirect her walking_queues[cid] to its own
-- target, corrupting that other queue's in-progress state. The pool's own steps DO
-- start some of these (a place step's start_build, ensure_item's start_gather) --
-- their entries are covered by active_step[cid] while those steps run. A finished
-- entry holds the pool ENDED_GRACE_TICKS more (HOLDING's read window), so a pool step's
-- start_build / start_gather cannot overwrite a result its other caller has not
-- read yet.
function M.dispatch_idle()
  for cid, c in pairs(storage.companions or {}) do
    note_controller_hold(cid, false)
    if
      c.entity
      and c.entity.valid
      and not storage.active_step[cid]
      and not walks.get(cid)
      and not busy_elsewhere(cid)
    then
      dispatch(cid, c)
    end
  end
end

-- The turn_holder record of the task `task_id` whose step holds her: its id, kind and base
-- priority (the one ranking of her upkeep and the submitted tasks).
local function step_holder(task_id)
  local holder = storage.tasks[task_id]
  if not holder then
    return { task = task_id, kind = "task" }
  end
  return {
    task = task_id,
    kind = holder.kind or "task",
    priority = priority.task_rank(holder),
    comes_first = holder.comes_first or nil,
  }
end

-- What holds the helper of task `t` (id `task_id`) while it waits only for its turn -- active
-- and ready, its step not the one running: another task's step ({task = its id, kind = its
-- kind, priority = its base priority}; her upkeep's chores too), else {kind = "walk"}, a fight
-- ("fight"), a job of another queue or the controller's walk ("job"); a step a wave or a camp
-- holds is held by that alone while its last look is recent ("wave", whatever else she does:
-- task_book.held_now); nil when it
-- does not wait for its turn. Why: factorio-ai build_queue_cancel -- such a wait is
-- no stuck task, and at its bound the request holding her is made to yield, or an upkeep chore
-- ranked below it is ranked below it (/fac_task_turn), or the holder named as why it cannot.
function M.turn_holder(task_id, t)
  if not (t and t.status == "active" and t.cursor <= #t.steps and targeting.task_ready(t)) then
    return nil
  end
  local cid = t.cid
  if task_book.held_now(t) then
    return { kind = "wave" }
  end
  local active = storage.active_step[cid]
  if active then
    if active.task_id == task_id then
      return nil
    end
    return step_holder(active.task_id)
  end
  if walks.get(cid) ~= nil then
    return { kind = "walk" }
  elseif (storage.combat_loop or {})[cid] ~= nil then
    return { kind = "fight" }
  elseif busy_elsewhere(cid) then
    return { kind = "job" }
  end
  return nil
end

-- Whether task `t` (id `task_id`) waits only for its turn (M.turn_holder).
function M.turn_taken(task_id, t)
  return M.turn_holder(task_id, t) ~= nil
end

return M
