-- No step of hers goes into a wave at the base (factorio-ai docs/combat.md 3.6, 3.7): a step whose
-- place, or her straight way to it, lies within a wave's area plus her watch (attack_book.wave_on_way:
-- a hit there within HOT_TICKS) -- or whose work area (within the step's reach of its place) or
-- her way (at its start the whole way, on her walk the next AHEAD tiles of its known
-- path) enter the sight of a group of units a member fled from or saw stand still
-- (combat_flight_ground.group_on_way) -- is not started, and one she walks to is held; that step alone
-- waits (hold_task), off the wave until the area rests -- HOT_TICKS after its last hit -- while
-- the pool goes on with her next task whose place and way are free. Of a wave whose units are seen
-- (attack_book.units_at), none of them in sight of her way -- what her defence asks of a place of work
-- (combat_defend.is_quiet) --, only the hits' own box holds a step: in a small base her watch round the
-- hits covers every building, and nobody set down the turrets the fight lacks. The same question is asked of
-- every walk of a running step (commands/task_pool_walk_guard.lua): of one to a place the step chose
-- itself (a store, a tree, an ore tile, a piece's spot) only the hits' own box counts of the waves --
-- held off the whole area no step of hers would gather anything while the base is hit, and what she
-- meets of their units is a group booked. A data step (no reach limit)
-- has no work area and no walk: nothing holds it, a wave neither. A walk from within a group's
-- sight is held for that group unless it leads her out of it. A group whose fight she wins by her gun alone,
-- all she would meet there counted (shot_on_way), holds nothing: a few stragglers are shot on her way, not
-- worked around. Any other group's hold is
-- camp_hold's (its own bound, the registry, its clearing, a way round; past it with no way round
-- the step is refused, unless the group clears that camp or would win it now (nest_clear.goes_for):
-- {refused = why, cause = its record: step_cause.lua}). The waves' hold is bounded
-- (B2: the defence comes first): waves that do not rest end only when the defence and the repairs
-- stand, so once the base has had no rest for BOUND_TICKS her watch is no longer kept off it -- a
-- [HOLD FAULT] logged once a restless span --: she works up to the wave's own area (the hits' box:
-- the defence and the repairs on its safe side), a step in it or with its way into it refused
-- ({refused = why}: given back failed with its cause, tried again by its submitter), and the
-- wave's units she meets are her combat loop's (fought as judged, or fled); the full hold comes
-- back only once the area rested and a new wave hits.
--   blocks(cid, e, pos, reach, walk, task_id) -- the wave on her way to `pos` or round her work
--                          within `reach` of it (logged with [WHY] once per wave and task `task_id`),
--                          {refused = why, cause} for a step past its hold's bound, or nil. `walk`: {q = the
--                          step's own walk, ahead = how many tiles of it are looked at, chosen =
--                          whether it goes to a place the step chose itself}, nil before the step
--                          starts. A step with no place yet (`pos` nil) is not judged: what held it
--                          stays told until a walk of it is found free
--   hold_task(t)        -- task `t`'s step held: it alone waits, looked at again in RECHECK ticks
--                          (task_book.hold; the pool goes on with her next task meanwhile)
--   look_later(t)       -- task `t`'s step held the same for the end of her home call: by no wave, so
--                          its turn is not told as held by one
--   looks_now(cid)      -- whether companion `cid`'s walk is looked at this tick: once every look of
--                          the combat loop (what it books is what the walk is judged by), the
--                          companions spread over the pool's own ticks (POOL_TICKS)
--   on_way(e, pos, reach, cid) -- the wave on her straight way to `pos` or round her work within
--                          `reach` of it, or nil (nor a group whose hold of companion `cid` is past its
--                          bound, with a way round it to there: camp_hold.goes_on)
--   bars_walk(cid, e, pos) -- the same for a walk of a running step to `pos` not set yet: whoever
--                          chooses among places takes one no wave and no group bars
-- The waves' hold is the bounded hold "wave:<si>" of the base on surface `si`, its start the tick the
-- waves began without rest (commands/bounded_hold.lua).
local geometry = require("commands.geometry")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local threat = require("commands.combat_threat")
local camp_hold = require("commands.camp_hold")
local camp_judge = require("commands.nest_camp_judge")
local combat_arms = require("commands.combat_arms")
local strengths = require("commands.nest_strength")
local bounded_hold = require("commands.bounded_hold")
local nest_clear = require("commands.nest_clear")
local task_book = require("commands.task_book")
local ground = require("commands.combat_flight_ground")
local step_cause = require("commands.step_cause")

local M = {}

M.RECHECK = 60 -- ticks between two looks at a held companion's next step
-- the longest span of waves without rest that holds her steps: five of a wave's hot spans
M.BOUND_TICKS = 5 * attack_book.HOT_TICKS
-- the looks a held step's turn is told as held by the wave since its last look (task_book.held_now)
M.TOLD_LOOKS = 3
M.AHEAD = threat.SIGHT -- tiles of her walk looked at once (the rest at the walk's next looks)
M.POOL_TICKS = 5 -- the task pool runs every so many ticks (control.lua): a walk's look falls on one
local LOOK_SLOTS = threat.LOOK_TICKS / M.POOL_TICKS -- the pool's ticks within one look

-- Whether the base on surface `si` has had waves without rest past BOUND_TICKS (module header);
-- a look that sees none, or none for a whole hot span, starts the span afresh.
local function restless(si)
  local key = "wave:" .. si
  if not attack_book.hot(si) then
    bounded_hold.clear(key)
    return false
  end
  return bounded_hold.wait(key, {
    state = "wave",
    why = "steps on the way of the base's waves",
    bound = M.BOUND_TICKS,
    keep = attack_book.HOT_TICKS,
    keep_past = true,
    fault = {
      what = "the base's waves held her steps",
      after = "the steps go on, the defence and the repairs first",
    },
  }) == "past"
end

-- The point (x, y) added to `way`, its leg cut where the way reaches its length left.
local function add(way, x, y)
  if way.left <= 0 then
    return
  end
  local from_x, from_y = way.xs[way.n], way.ys[way.n]
  local ux, uy, length = geometry.unit(x - from_x, y - from_y)
  if length > way.left then
    x, y, length = from_x + ux * way.left, from_y + uy * way.left, way.left
  end
  way.left = way.left - length
  roam_book.way_add(way, x, y)
end

-- Her way to `pos` looked at: of the walk `walk` she is on its next tiles (its known path from its
-- next waypoint, then the points of a way round that lead it: walk_nest_way.routed), else her whole
-- straight way -- a step is not started whose way enters a sight, so she never walks toward a step
-- only to be held on its way and turn back.
local function walk_way(e, pos, walk)
  local way, q = roam_book.way({ e.position }), walk and walk.q
  way.left = walk and walk.ahead or math.huge
  local path = q and q.path or {}
  for i = q and q.path_idx or 1, #path do
    add(way, path[i].position.x, path[i].position.y)
  end
  while q and q.then_walk do
    add(way, q.target.x, q.target.y) -- (a way round: its points first)
    q = q.then_walk
  end
  add(way, pos.x, pos.y)
  return way
end

-- Whether body `e` beats by its gun alone, its rounds enough, a booked group and whoever else it meets on
-- the way there: the judge of any camp's fight, asked of her alone, for nobody else goes with her step.
local function shot_on_way(e)
  return function(rec)
    local kit, nums = combat_arms.armed(e)
    if not kit then
      return false
    end
    local at = roam_book.centre(rec)
    local place = { x = at.x, y = at.y, spread = rec.spread }
    local names = roam_book.met_on(e.surface.index, e.position, place)
    names = strengths.names({ id = roam_book.id_of(rec) }, names)
    local lost, seconds = camp_judge.at({ { e = e, kit = kit, nums = nums } }, names, 0, false)
    return not lost and seconds * nums.rate <= kit.rounds
  end
end

-- The booked group whose sight her work within `reach` of `pos` or her way to it (walk_way)
-- enters, none she shoots on her way (shot_on_way), or nil (module header).
local function seen_on_way(e, pos, reach, walk)
  local si, shot = e.surface.index, shot_on_way(e)
  return roam_book.in_sight_along(si, roam_book.way({ pos }), reach or 0, shot)
    or ground.group_on_way(si, walk_way(e, pos, walk), shot)
end

-- A group as a wave record (blocks' log, the callers' test).
local function as_wave(si, group)
  local hot = attack_book.hot(si)
  return { wave = hot and hot.id or 0, last = hot and hot.last or game.tick, x = group.x, y = group.y }
end

-- The hot wave whose own area her straight way to `pos` leads into: out of one she stands in she walks on.
local function wave_entered(e, pos)
  local si = e.surface.index
  local inside = attack_book.wave_at(si, e.position, 0) ~= nil
  return attack_book.wave_on_way(si, inside and pos or e.position, pos, 0)
end

-- Whether units of the hot wave `wave` are seen, none of them in sight of her straight way to `pos`.
local function goes_on_elsewhere(e, pos, wave)
  local units, from = attack_book.units_at(e.surface, wave.wave) or {}, e.position
  for _, unit in ipairs(units) do
    local at = unit.valid and unit.position or nil -- (one may have died since they were read this tick)
    if at and select(2, geometry.leg_share(at.x, at.y, from.x, from.y, pos.x, pos.y)) <= threat.SIGHT ^ 2 then
      return false
    end
  end
  return #units > 0
end

-- The hot wave within her watch of her straight way to `pos`; of one that goes on elsewhere, and past the
-- waves' bound, only one entered.
local function wave_near(e, pos)
  local si = e.surface.index
  local wave = attack_book.wave_on_way(si, e.position, pos, threat.WATCH, function(one)
    return goes_on_elsewhere(e, pos, one)
  end)
  if not wave or restless(si) then
    return wave_entered(e, pos)
  end
  return wave
end

-- Whether a step to `pos` with `reach` is one that never walks nor works at a place: none, or a
-- data step (no reach limit: task_pool_targeting.step_reach) -- nothing on its way holds it.
local function placeless(pos, reach)
  return pos == nil or reach == math.huge
end

-- The group on her straight way to `pos` or round her work within `reach` of it, as a wave record -- none
-- whose hold of companion `cid` is past its bound with a way round to there (camp_hold.goes_on) --, or nil.
local function group_wave(cid, e, pos, reach)
  local group = seen_on_way(e, pos, reach, nil)
  if not group or (cid and camp_hold.goes_on(cid, e, pos, reach or 0, group)) then
    return nil
  end
  return as_wave(e.surface.index, group)
end

function M.on_way(e, pos, reach, cid)
  if placeless(pos, reach) then
    return nil
  end
  return wave_near(e, pos) or group_wave(cid, e, pos, reach)
end

function M.bars_walk(cid, e, pos)
  return wave_entered(e, pos) or group_wave(cid, e, pos, 0)
end

function M.looks_now(cid)
  return game.tick % threat.LOOK_TICKS == cid % LOOK_SLOTS * M.POOL_TICKS
end

-- Her told holds: {[task id, 0 for none] = the wave it was told for} (storage.wave_wait[cid]),
-- those of tasks no longer open dropped.
local function told_of(cid)
  storage.wave_wait = storage.wave_wait or {}
  local told = storage.wave_wait[cid] or {}
  storage.wave_wait[cid] = told
  for id in pairs(told) do
    local t = id ~= 0 and storage.tasks and storage.tasks[id]
    if id ~= 0 and not (t and t.status == "active") then
      told[id] = nil
    end
  end
  return told
end

-- The told hold of the step of task `task_id` forgotten: it is found free or refused.
local function untold(cid, task_id)
  told_of(cid)[task_id or 0] = nil
end

-- The refusal of a step to `pos` by `wave`, whose hold is past its bound: its words and its cause's
-- record (step_cause.lua).
local function wave_refusal(pos, wave)
  local cause = step_cause.danger(step_cause.ON_WAY, pos, step_cause.source(wave, step_cause.WAVE))
  local text = "a fight holds the step: its place (%.0f,%.0f): a wave at the base hits it or her way there "
    .. "at (%.0f,%.0f), past its hold's bound"
  return { x = wave.x, y = wave.y, cause = cause,
    refused = string.format(text, pos.x, pos.y, wave.x, wave.y) }
end

-- The hot wave that bars her way to `pos` (`walk`: blocks'), or its refusal past the waves' bound.
local function wave_barring(e, pos, walk)
  local wave = (walk and walk.chosen and wave_entered or wave_near)(e, pos)
  if wave and restless(e.surface.index) then
    return wave_refusal(pos, wave)
  end
  return wave
end

-- [WHY] companion `cid`'s step of task `task_id` is held, by `wave` (blocks): once per wave and task.
local function tell(cid, task_id, wave)
  local told = told_of(cid)
  if told[task_id or 0] ~= wave.wave then
    local what = wave.x and string.format("units seen at (%.0f,%.0f)", wave.x, wave.y)
      or string.format("a wave at the base (attack %d, its last hit at tick %d)", wave.wave, wave.last)
    log(string.format("[ai-companion] [WHY] #%d holds her step of task %s: %s", cid, tostring(task_id), what))
  end
  told[task_id or 0] = wave.wave
end

function M.blocks(cid, e, pos, reach, walk, task_id)
  if placeless(pos, reach) then
    return nil
  end
  local group = seen_on_way(e, pos, reach, walk)
  local verdict = group and camp_hold.held(cid, e, pos, reach, group, task_id, function(camp)
    return nest_clear.goes_for(e.surface, camp)
  end)
  if not group then
    camp_hold.free(cid, task_id)
  elseif verdict == "refuse" then
    untold(cid, task_id)
    local refused, cause = camp_hold.refusal(cid)
    return { refused = refused, cause = cause, x = group.x, y = group.y }
  elseif not verdict then
    group = nil -- (past its hold's bound: a way round -- camp_hold)
  end
  local wave = wave_barring(e, pos, walk) or (group and as_wave(e.surface.index, group))
  if not wave or wave.refused then
    untold(cid, task_id)
    return wave
  end
  tell(cid, task_id, wave)
  return wave
end

-- Task `t`'s step held by a wave or a camp (blocks): it alone waits, looked at again in RECHECK
-- ticks; held until it starts or is found free -- a held step is taken up when she is free,
-- never by dropping a walk of hers (task_pool_pick.walk_preempted), and a start is looked at
-- along its whole way (walk_way), so she does not swing between it and her next task at the
-- edge of a camp's sight.
function M.hold_task(t)
  task_book.hold(t, game.tick + M.RECHECK, game.tick + M.TOLD_LOOKS * M.RECHECK)
end

function M.look_later(t)
  task_book.hold(t, game.tick + M.RECHECK, nil)
end

return M
