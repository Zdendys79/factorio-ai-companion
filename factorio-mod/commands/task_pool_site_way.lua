-- Her way to the site of a build while her crafting queue makes its last parts.
--
-- Why: she stood where a build's plates came from until its parts were crafted, or went to other work and
-- came back, and only then walked to its site: the craft and the walk, which hinder each other in nothing,
-- took their time one after the other (factorio-ai P2, P25).
-- What: an ensure_item step that waits for her queue alone (task_pool_ensure_step), with nothing left to be
-- got anywhere (task_pool_crafts_ahead.at_hand) and the queue done about as she arrives -- with more left in
-- it she does other work first, and would only walk there and back --, walks to the place of the build's
-- next step with a place:
-- - set_out(cid, c, active, t, making) -- begins that walk (the step's state "ensuring", kind
--   activity.SITE_WALK) unless she stands within that step's reach, is called home, another task takes her
--   meanwhile, or no way led there before; `making`: the item of the step's own craft that still runs.
--   Returns whether she walks;
-- - poll(cid, c, active, t) -- the walk's tick: over once she can act on that step, the walk ended, her queue
--   is empty (the step may have more to craft) or the walk found no way (none is tried again for this task:
--   the step at the place tells the reason): the step then judges her stock afresh.
-- A task that goes before the build ends the walk as it does any gather
-- (task_pool_ensure_step.leave_for_rank), a wave, a camp or a call home as any walk of a step
-- (task_pool_walk_guard).
local activity = require("commands.activity")
local body_speed = require("commands.body_speed")
local camp_hold = require("commands.camp_hold")
local CraftsAhead = require("commands.task_pool_crafts_ahead")
local defend = require("commands.combat_defend")
local LeftCraft = require("commands.task_pool_left_craft")
local nest_way = require("commands.walk_nest_way")
local pick = require("commands.task_pool_pick")
local recall = require("commands.home_recall")
local stand_spot = require("commands.stand_spot")
local targeting = require("commands.task_pool_targeting")
local u = require("commands.init")
local walk_path = require("commands.walk_path")
local walks = require("commands.walk")

local M = {}

-- how often a waiting step asks whether she may set out
local LOOK_TICKS = 60

-- The next step of `t` that is done at a place, and that place, or nil (a set_position names one and is done
-- from anywhere).
local function site_of(c, t)
  for i = t.cursor + 1, #t.steps do
    local step = t.steps[i]
    local pos = targeting.step_target_pos(t, step)
    if pos and targeting.step_reach(c.entity, step) < math.huge then
      return step, pos
    end
  end
  return nil
end

-- Whether she may act on `step` at `pos` from where she stands.
local function is_there(c, step, pos)
  return targeting.in_reach(c.entity, step, pos, c.entity.position) and stand_spot.may_stop(c.entity)
end

-- Whether it is time to ask: a craft just begun (`making`) or LOOK_TICKS since the last time.
local function look_due(t, making)
  if not making and game.tick < (t.next_site_look or 0) then
    return false
  end
  t.next_site_look = game.tick + LOOK_TICKS
  return true
end

-- Whether another task takes her while her queue works (task_pool_ensure_step.on_wait): work near the store
-- goes before a walk away from it.
local function is_wanted(cid, c, active)
  return LeftCraft.worth_leaving(c) and pick.wait_preempted(cid, c, active)
end

function M.set_out(cid, c, active, t, making)
  if t.no_site_way or c.entity.crafting_queue_size == 0 or not look_due(t, making) then
    return false
  end
  local step, pos = site_of(c, t)
  if not step or is_there(c, step, pos) then
    return false
  end
  local from = c.entity.position
  local way_ticks = u.distance(from, pos) / body_speed.run_speed(c.entity)
  if LeftCraft.worth_leaving(c, way_ticks) or not CraftsAhead.at_hand(c, t, making) then
    return false
  end
  if recall.away(cid) or not defend.may_work_at(cid, c.entity, pos) or is_wanted(cid, c, active) then
    return false
  end
  local ways = nest_way.plan(c.entity, pos, camp_hold.round(cid, active.task_id))
  if not ways then
    t.no_site_way = true
    return false
  end
  walks.set(cid, nest_way.routed(ways, stand_spot.walk_step(pos, step)), "pool step")
  active.state, active.ensuring_kind = "ensuring", activity.SITE_WALK
  active.site_start_tick, active.site_start_walked = game.tick, activity.walked(cid)
  active.site_deadline = u.approach_deadline(from, pos, walks.way_length(from, ways, pos))
  return true
end

-- Whether her walk to the site leads nowhere: no route, past its deadline, or ended short of it.
local function is_lost(cid, active)
  local walk = walks.get(cid)
  return not walk or walk_path.no_route(walk) ~= nil or game.tick >= active.site_deadline + u.walk_grace(cid)
end

function M.poll(cid, c, active, t)
  local step, pos = site_of(c, t)
  local there = step == nil or is_there(c, step, pos)
  local lost = not there and is_lost(cid, active)
  if not (there or lost) and c.entity.crafting_queue_size > 0 then
    return
  end
  t.no_site_way = lost or nil
  if lost then
    activity.cut_short(cid, "failed", active.site_start_tick, active.site_start_walked)
  end
  if walks.get(cid) then
    walks.stop(cid, c.entity)
  end
  active.state = "acting"
end

return M
