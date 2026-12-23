-- No step of hers goes into a wave at the base (factorio-ai docs/combat.md 3.6, 3.7): a step whose
-- place, or her straight way to it, lies within a wave's area plus her watch (attack_book.wave_on_way:
-- a hit there within HOT_TICKS) -- or whose work area (within the step's reach of its place) or
-- her way (at its start the whole straight way, on her walk the next AHEAD tiles of its known
-- path) enter the sight of a group of units a member fled from or saw stand still
-- (roam_book.in_sight_along) -- is not started, and one she walks to is held; that step alone
-- waits (hold_task), off the wave until the area rests -- HOT_TICKS after its last hit -- while
-- the pool goes on with her next task whose place and way are free. A data step (no reach limit)
-- has no work area and no walk: nothing holds it, a wave neither. A walk from within a group's
-- sight is her way out of it: held for that group only by a work area there. A group's hold is
-- camp_hold's (its own bound, the registry, its clearing, a way round; past it with no way round
-- the step is refused: {refused = why}). The waves' hold is bounded
-- (B2: the defence comes first): waves that do not rest end only when the defence and the repairs
-- stand, so once the base has had no rest for BOUND_TICKS her watch is no longer kept off it -- a
-- [HOLD FAULT] logged once a restless span --: she works up to the wave's own area (the hits' box:
-- the defence and the repairs on its safe side), never a step in it or a way through it, and the
-- wave's units she meets are her combat loop's (fought as judged, or fled); the full hold comes
-- back only once the area rested and a new wave hits.
--   blocks(cid, e, pos, reach, q, task_id) -- the wave on her way to `pos` (`q`: the step's own
--                          walk, nil before it starts) or round her work within `reach` of it
--                          (logged with [WHY] once per wave and task `task_id`), {refused = why}
--                          for a step camp_hold refuses, or nil
--   hold_task(t)        -- task `t`'s step held: it alone waits, looked at again in RECHECK ticks
--                          (task_book.hold; the pool goes on with her next task meanwhile)
--   looks_now(cid)      -- whether companion `cid`'s walk is looked at this tick (every RECHECK
--                          ticks, the companions spread over them)
--   on_way(e, pos, reach, cid) -- the wave on her straight way to `pos` or round her work within
--                          `reach` of it, or nil (a group whose hold of companion `cid` is past its
--                          bound with a way round holds nothing: camp_hold.goes_on)
-- The waves' hold is the bounded hold "wave:<si>" of the base on surface `si`, its start the tick the
-- waves began without rest (commands/bounded_hold.lua).
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local threat = require("commands.combat_threat")
local camp_hold = require("commands.camp_hold")
local bounded_hold = require("commands.bounded_hold")
local task_book = require("commands.task_book")

local M = {}

M.RECHECK = 60 -- ticks between two looks at a held companion's next step
-- the longest span of waves without rest that holds her steps: five of a wave's hot spans
M.BOUND_TICKS = 5 * attack_book.HOT_TICKS
-- the looks a held step's turn is told as held by the wave since its last look (task_book.held_now)
M.TOLD_LOOKS = 3
M.AHEAD = threat.SIGHT -- tiles of her walk looked at once (the rest at the walk's next looks)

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
  local n = way.n
  local dx, dy = x - way.xs[n], y - way.ys[n]
  local d = math.sqrt(dx * dx + dy * dy)
  if d > way.left then
    x, y, d = way.xs[n] + dx * way.left / d, way.ys[n] + dy * way.left / d, way.left
  end
  way.left, n = way.left - d, n + 1
  way.xs[n], way.ys[n], way.n = x, y, n
  way.x1, way.y1 = math.min(way.x1, x), math.min(way.y1, y)
  way.x2, way.y2 = math.max(way.x2, x), math.max(way.y2, y)
end

-- Her walk to `pos` looked at: the next AHEAD tiles of the walk `q` she is on (its known path
-- from its next waypoint; a way round's point, where one leads the walk: walk_nest_way.routed),
-- else her whole straight way -- a step is not started whose way enters a sight, so she never
-- walks toward a step only to be held on its way and turn back.
local function walk_way(e, pos, q)
  local p = e.position
  local left = q and M.AHEAD or math.huge
  local way = { xs = { p.x }, ys = { p.y }, n = 1, left = left, x1 = p.x, y1 = p.y, x2 = p.x, y2 = p.y }
  local path = q and q.path or {}
  for i = q and q.path_idx or 1, #path do
    add(way, path[i].position.x, path[i].position.y)
  end
  if q and q.then_walk then
    add(way, q.target.x, q.target.y) -- (a way round: its point first)
  end
  add(way, pos.x, pos.y)
  return way
end

-- The booked group whose sight her work within `reach` of `pos` or her walk to it (walk_way)
-- enters, and the group whose sight she stands in, or nil (module header).
local function seen_on_way(e, pos, reach, q)
  local si = e.surface.index
  local here = roam_book.in_sight_along(si, camp_hold.way_of(e.position), 0)
  local group = roam_book.in_sight_along(si, camp_hold.way_of(pos), reach or 0)
  return group or roam_book.in_sight_along(si, walk_way(e, pos, q), 0, here), here
end

-- A group as a wave record (blocks' log, the callers' test).
local function as_wave(si, group)
  local hot = attack_book.hot(si)
  return { wave = hot and hot.id or 0, last = hot and hot.last or game.tick, x = group.x, y = group.y }
end

-- The wave on her way: a hot wave's area (past the waves' bound only the area itself), else
-- `group`'s.
local function wave_of(e, pos, group)
  local si = e.surface.index
  local wave = attack_book.wave_on_way(si, e.position, pos, threat.WATCH)
  if wave and restless(si) then
    wave = attack_book.wave_on_way(si, e.position, pos, 0)
  end
  return wave or (group and as_wave(si, group))
end

-- Whether a step to `pos` with `reach` is one that never walks nor works at a place: none, or a
-- data step (no reach limit: task_pool_targeting.step_reach) -- nothing on its way holds it.
local function placeless(pos, reach)
  return pos == nil or reach == math.huge
end

function M.on_way(e, pos, reach, cid)
  if placeless(pos, reach) then
    return nil
  end
  local group = seen_on_way(e, pos, reach, nil)
  if group and cid and camp_hold.goes_on(cid, group) then
    group = nil -- (past that camp's hold her step goes on: camp_hold)
  end
  return wave_of(e, pos, group)
end

function M.looks_now(cid)
  return (game.tick + cid) % M.RECHECK == 0
end

-- Her told holds: {[task id, 0 for none] = the wave it was told for} (storage.wave_wait[cid]),
-- those of tasks no longer open dropped.
local function told_of(cid)
  storage.wave_wait = storage.wave_wait or {}
  local told = storage.wave_wait[cid]
  if type(told) ~= "table" or told.wave ~= nil then
    told = {} -- (an older save's record of one hold)
    storage.wave_wait[cid] = told
  end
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

function M.blocks(cid, e, pos, reach, q, task_id)
  if placeless(pos, reach) then
    camp_hold.free(cid, task_id)
    untold(cid, task_id)
    return nil
  end
  local group, here = seen_on_way(e, pos, reach, q)
  local verdict = group and camp_hold.held(cid, e, pos, reach, group, here, task_id)
  if not group then
    camp_hold.free(cid, task_id)
  elseif verdict == "refuse" then
    untold(cid, task_id)
    return { refused = camp_hold.refusal(cid), x = group.x, y = group.y }
  elseif not verdict then
    group = nil -- (past its hold's bound: a way round -- camp_hold)
  end
  local wave = wave_of(e, pos, group)
  if not wave then
    untold(cid, task_id)
    return nil
  end
  local told = told_of(cid)
  if told[task_id or 0] ~= wave.wave then
    local what = wave.x and string.format("units seen at (%.0f,%.0f)", wave.x, wave.y)
      or string.format("a wave at the base (attack %d, its last hit at tick %d)", wave.wave, wave.last)
    log(string.format("[ai-companion] [WHY] #%d holds her step of task %s: %s", cid, tostring(task_id), what))
  end
  told[task_id or 0] = wave.wave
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

return M
