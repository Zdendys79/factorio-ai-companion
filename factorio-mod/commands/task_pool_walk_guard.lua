-- No walk of a running step leads into a wave or into the sight of a group (factorio-ai
-- docs/combat.md 3.6, 3.7; P28: she keeps her distance, P4: no step walks her into a danger).
--
-- Why: a step's start is judged by its place (task_pool_dispatch.start_step), but a step that gathers,
-- fetches, chops or lays has no place of its own then: it chooses one while it runs and walks there,
-- and a group on its way comes into a walk begun on free ground. One look at the walk itself, whoever
-- set it, answers for all of them -- a walk set tomorrow too.
-- What: look(cid), after her step had its turn in a tick of the pool: her step's walk judged by
-- commands/wave_guard.lua -- one just set along its whole way, before she took a step on it; one she is
-- on at wave_guard's looks, its next tiles --:
-- - barred: the step is dropped, its task alone waiting (wave_guard.hold_task) with what it did kept,
--   and the pool goes on with her next; no fight held it, so none is counted: the hold's bound is
--   the camp's (camp_hold) or the waves' (wave_guard);
-- - refused past that bound: the step fails with that cause; a fetch's walk is one store's, so that store is
--   given up and the step goes on without it (task_pool_fetch.refuse), a way to the site beside her crafts
--   is not walked (task_pool_site_way);
-- - out of the base while she is called home (combat_defend.may_work_at): the step dropped and passed
--   over as the dispatch passes one over whose place is known (task_book.pass_over);
-- - past it with a way round: a walk just set is led by it, one she is on starts afresh from here.
local activity = require("commands.activity")
local camp_hold = require("commands.camp_hold")
local common = require("commands.task_pool_tick_common")
local defend = require("commands.combat_defend")
local fetch = require("commands.task_pool_fetch")
local ground = require("commands.combat_flight_ground")
local nest_way = require("commands.walk_nest_way")
local recall = require("commands.home_recall")
local roam_book = require("commands.roam_book")
local targeting = require("commands.task_pool_targeting")
local task_book = require("commands.task_book")
local u = require("commands.init")
local walk_path = require("commands.walk_path")
local walks = require("commands.walk")
local wave_guard = require("commands.wave_guard")

local M = {}

-- Where the walk `q` of the step `step` leads, how far round it her work there reaches, and whether the
-- step chose that place itself: the step's own place while she walks to it, else the end of the walk
-- (what she does there stands at it).
local function goal_of(c, active, t, step, q)
  local pos = active.state == "walking" and targeting.step_target_pos(t, step)
  if pos then
    return pos, targeting.step_reach(c.entity, step), false
  end
  return walks.last(q).target, 0, true
end

-- The step dropped with the walk `q` it set, whatever job of the step set it.
local function drop(cid, c, active, t, q)
  common.drop_step(cid, c, active, t, "barred")
  walks.drop(cid, q, c.entity)
end

-- The step refused with `why` and its `cause` (step_cause.lua), its walk `q` dropped; of a fetch the store
-- alone (module header), of the way to the site of a build whose parts are still made that way alone (she
-- waits where she is: task_pool_site_way).
local function refuse(cid, c, active, t, q, why, cause)
  local ensuring = active.state == "ensuring" and active.ensuring_kind
  drop(cid, c, active, t, q)
  log(string.format("[ai-companion] [combat] #%d refuses task %d: %s", cid, active.task_id, why))
  if ensuring == "fetch_walk" then
    fetch.refuse(t, why, cause)
  elseif ensuring == activity.SITE_WALK then
    t.no_site_way = true
  else
    common.fail_step(cid, active, why, cause)
  end
end

-- Whether the straight legs of the walk `q` to `pos` enter a group's sight (a way round planned by them
-- keeps out of it; the pathfinder's route may bend round a building).
local function enters(e, q, pos)
  local way = roam_book.way({ e.position })
  while q.then_walk do
    roam_book.way_add(way, q.target.x, q.target.y)
    q = q.then_walk
  end
  roam_book.way_add(way, pos.x, pos.y)
  return ground.group_on_way(e.surface.index, way) ~= nil
end

-- The walk `q` to `pos`, just set, led by the way round `via`, its deadline moved on by what that adds.
local function lead_round(cid, c, active, t, q, pos, via)
  local e = c.entity
  local ways, refused, cause = nest_way.plan(e, pos, via)
  if not ways then
    refuse(cid, c, active, t, q, refused, cause)
    return
  end
  local led = nest_way.routed(ways, walks.last(q))
  walk_path.lengthen(led, walks.way_length(e.position, ways, pos) - u.distance(e.position, pos))
  active.looked_walk = walks.set(cid, led, q.by)
end

-- Her step has a way round `via` past a group's hold (module header): the step's walk `q` to `pos` takes
-- it, unless it goes round already.
local function go_round(cid, c, active, t, q, pos, via, fresh)
  if not enters(c.entity, q, pos) then
    return
  end
  if fresh and active.state ~= "walking" then
    lead_round(cid, c, active, t, q, pos, via)
  else
    drop(cid, c, active, t, q) -- (started again by the dispatch, by its way round)
  end
end

-- Companion `cid`'s step `active`, its task, its walk and whether that was just set, when it is looked
-- at now; else nil.
local function due(cid)
  local active, q = storage.active_step[cid], walks.get(cid)
  if not (active and q and q.target) or q.controller or q.follow_player then
    return nil
  end
  local fresh, t = active.looked_walk ~= q, storage.tasks[active.task_id]
  if not (fresh or wave_guard.looks_now(cid)) or not t or t.status ~= "active" then
    return nil
  end
  active.looked_walk = q
  return active, t, q, fresh
end

function M.look(cid)
  local active, t, q, fresh = due(cid)
  local c = active and u.get_companion(cid)
  if not c then
    return
  end
  local pos, reach, chosen = goal_of(c, active, t, t.steps[t.cursor], q)
  -- (away, her dispatch judged the step before it: home first)
  if not recall.away(cid) and not defend.may_work_at(cid, c.entity, pos) then
    drop(cid, c, active, t, q)
    task_book.pass_over(active.task_id, t)
    wave_guard.look_later(t)
    return
  end
  local walk = { q = q, ahead = fresh and math.huge or wave_guard.AHEAD, chosen = chosen }
  local barred = wave_guard.blocks(cid, c.entity, pos, reach, walk, active.task_id)
  if barred and barred.refused then
    refuse(cid, c, active, t, q, barred.refused, barred.cause)
  elseif barred then
    drop(cid, c, active, t, q)
    wave_guard.hold_task(t)
  else
    local via = camp_hold.round(cid, active.task_id)
    if via then
      go_round(cid, c, active, t, q, pos, via, fresh)
    end
  end
end

return M
