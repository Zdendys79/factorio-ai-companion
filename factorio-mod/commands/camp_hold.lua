-- A companion's step held by a group of units she must keep out of sight of (factorio-ai
-- docs/combat.md 3.6, 3.7; B2: every hold bounded and in the registry; P28: near camps are
-- cleared early).
--
-- Why: a still camp does not move off as a wave does: a step held for it would wait until the
-- camp's booking ran out, and the camp is booked again as soon as she sees it stand -- a hold
-- with no end. A camp that holds base work is in the way: its clearing is due.
-- What:
-- - held(cid, e, pos, reach, group, here, task_id): wave_guard's answer for her step (of task
--   `task_id`) to `pos` (work within `reach` of it) whose work area or walk enters the sight of the
--   booked group `group` (`here`: the group whose sight she stands in): "hold" within BOUND_TICKS
--   of her hold's start -- her
--   first hold's, kept while a camp held her within the bound before (steps held by two camps in
--   turn, a camp booked again); no camp held her for the bound: a fresh start for new camps --,
--   the group marked as holding base work (roam_book.hold_work: its clearing orders it first);
--   past the bound the hold is released (roam_book.past_hold, kept while the
--   camp is booked): her walk goes round its sight (a point beside it from which both legs keep
--   out of every booked group's sight; logged once; nil, and that camp holds no step of hers
--   again: goes_on), else a [HOLD FAULT] once a camp with its reason and "refuse": the step is given
--   back failed (refusal) -- never walked into the sight of units she fled from or saw camp: a
--   small biter runs 0.2 tiles a tick to her 0.15, once they see her no flight wins; her mark of
--   a camp that refuses her (holds base work, no end: its clearing first) lasts until her way
--   round is found -- that ends her fault mark too; another companion's way round ends neither;
-- - free(cid, task_id): no group holds the step of task `task_id` now: her hold freed when it was
--   that step's or no step's (another held step keeps it -- the pool goes on with her next task
--   meanwhile: wave_guard.hold_task), its start kept for a re-booking;
-- - round(cid, task_id): the way round found for her step of task `task_id` this tick, or nil (her
--   walk planned by it with the nests' keep-off: walk_nest_way.plan);
-- - refusal(cid): the cause of her step's refusal, in the words of a step a fight held (Python's
--   build_queue_retry: its long wait, freed with the camp);
-- - beside(e, pos, reach, group, here): the point beside `group` from which her legs from where she
--   stands and on to `pos` (work within `reach` of it) keep out of every booked group's sight but
--   `here`'s, or nil and why not (the way round of her step past its bound, and of the controller's
--   walk: walk_nest_way.clear_way);
-- - goes_on(cid, group): whether `group`'s hold of her is past its bound with a way round (it
--   holds no step of hers);
-- - refusals(): the registry's rows of the camps that refuse a step now, one a camp from its first
--   refusal until its booking ends or a way round is found: {["refusal:<camp id>"] = {state, why,
--   until, past}} (combat_log.watch) -- the fault is the camp's, not each refused step's;
-- - forget(cid): her hold and what was found past it dropped (she is removed).
-- Her hold is the bounded hold "camp:<cid>" (commands/bounded_hold.lua: its start, its registry row
-- while it holds her step).
-- storage.camp_hold[cid] = {at, task, round, refused}: the tick of her last held look, its task,
-- the way round it found, and her step's refusal
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local bounded_hold = require("commands.bounded_hold")

local M = {}

M.BOUND_TICKS = 5 * attack_book.HOT_TICKS -- (a wave's bound: wave_guard.BOUND_TICKS)
-- the points of a way round tried beside the group: its sight's radius times these (the corner
-- of the square round its sight circle, then twice and thrice its radius: legs that pass the
-- circle wide enough from farther starts)
local ROUND_SPANS = { math.sqrt(2), 2, 3 }

local function key_of(cid)
  return "camp:" .. cid
end

local function looks()
  storage.camp_hold = storage.camp_hold or {}
  return storage.camp_hold
end

-- Whether `group` holds her step now (module header): "held" within the bound of her hold's start,
-- "past" beyond it or for a group already past it (`passed`: roam_book.past_hold).
local function hold_state(cid, why, passed)
  return bounded_hold.wait(key_of(cid), {
    state = "camp",
    why = why,
    bound = M.BOUND_TICKS,
    keep = M.BOUND_TICKS,
    over = passed ~= nil,
  })
end

-- Why a step (`text`: whose, where) is held or refused by `group`, as the registry shows it.
local function why_of(group, text)
  return string.format("the units at (%.0f,%.0f) in sight of %s", group.x, group.y, text)
end

-- A way of the points (x, y) given, for roam_book.in_sight_along.
local function way_of(...)
  local points = { ... }
  local way = { xs = {}, ys = {}, n = #points }
  way.x1, way.y1, way.x2, way.y2 = math.huge, math.huge, -math.huge, -math.huge
  for i, p in ipairs(points) do
    way.xs[i], way.ys[i] = p.x, p.y
    way.x1, way.y1 = math.min(way.x1, p.x), math.min(way.y1, p.y)
    way.x2, way.y2 = math.max(way.x2, p.x), math.max(way.y2, p.y)
  end
  return way
end
M.way_of = way_of

-- A point beside `group` from which her legs from her place and on to `pos` keep out of every
-- booked group's sight (but `here`'s, the one she stands in), or nil with why not.
local function way_round(e, pos, reach, group, here)
  local si, p = e.surface.index, e.position
  if roam_book.in_sight_along(si, way_of(pos), reach) then
    return nil, "her work there lies in its sight"
  end
  local dx, dy = pos.x - p.x, pos.y - p.y
  local length = math.sqrt(dx * dx + dy * dy)
  if length == 0 then
    return nil, "she stands at her work"
  end
  local sight = (group.spread or 0) + (group.sight or 0) + u.ARRIVE
  for _, span in ipairs(ROUND_SPANS) do
    for _, side in ipairs({ 1, -1 }) do
      local off = side * sight * span / length
      local w = { x = group.x - dy * off, y = group.y + dx * off }
      if not roam_book.in_sight_along(si, way_of(p, w, pos), 0, here) then
        return w
      end
    end
  end
  return nil, "no way beside its sight keeps out of every group's"
end
M.beside = way_round

-- Her step at `pos` refused by `group` (module header): the refusal's words in Python's terms --
-- the failure of a step a fight held (build_queue_retry.FIGHT_HELD), its place, the camp's place
-- last (ground_freed tries it again when the camp's booking ends) --, and her mark on the camp
-- (roam_book.hold_work, hers alone) with no end: the camp first in the clearing for as long as
-- any companion's step is refused by it (gone with its booking, or her way round); `ended`: the
-- tick her hold's bound ended.
local function refuse(cid, look, group, pos, text, ended)
  look.refused = string.format("a fight holds the step: its place (%.0f,%.0f): her way or her work "
    .. "there enters the sight of the camp of %d units at (%.0f,%.0f), past its hold's bound with no "
    .. "way round its sight", pos.x, pos.y, group.units or 0, group.x, group.y)
  roam_book.hold_work(group, cid, text .. " (refused)", math.huge, ended)
end

function M.held(cid, e, pos, reach, group, here, task_id)
  local look = { at = game.tick, task = task_id }
  looks()[cid] = look
  local text = string.format("#%d's step at (%.0f,%.0f)", cid, pos.x, pos.y)
  local why = why_of(group, text)
  local passed = roam_book.past_hold(group, cid)
  local verdict = hold_state(cid, why, passed)
  local since = bounded_hold.since(key_of(cid))
  if verdict == "held" then
    roam_book.hold_work(group, cid, text, since + M.BOUND_TICKS)
    return "hold"
  end
  local round, no_way = way_round(e, pos, reach, group, here)
  local ticks = game.tick - since
  roam_book.past_hold(group, cid, round and "round" or "fault") -- (a way round found ends a fault)
  bounded_hold.free(key_of(cid)) -- (released, or the camp's refusal: refusals)
  if not round then
    refuse(cid, look, group, pos, text, math.min(since + M.BOUND_TICKS, game.tick))
    if passed ~= "fault" then
      bounded_hold.fault("camp", why .. " held", ticks, M.BOUND_TICKS, no_way .. "; the step is refused")
    end
    return "refuse"
  end
  look.round = round
  if passed ~= "round" then
    roam_book.hold_work(group, cid, nil) -- (no base work of hers refused there now)
    log(string.format("[ai-companion] [camp] #%d released: %s held %d ticks, past its bound (%d); she "
      .. "goes round its sight by (%.0f,%.0f)", cid, why, ticks, M.BOUND_TICKS, round.x, round.y))
  end
  return nil
end

function M.refusals()
  local out = {}
  for _, one in ipairs(roam_book.refusals()) do
    out["refusal:" .. one.id] = { state = "camp", why = why_of(one, one.text), ["until"] = one.ended,
      past = true }
  end
  return out
end

function M.refusal(cid)
  return looks()[cid].refused
end

function M.free(cid, task_id)
  local look = looks()[cid]
  if look and look.task ~= nil and look.task ~= task_id then
    return -- (another step of hers is held: her hold stays its)
  end
  bounded_hold.free(key_of(cid))
  if look then
    look.round = nil
  end
end

function M.forget(cid)
  bounded_hold.clear(key_of(cid))
  looks()[cid] = nil
end

function M.round(cid, task_id)
  local look = looks()[cid]
  return look and look.at == game.tick and look.task == task_id and look.round or nil
end

function M.goes_on(cid, group)
  return roam_book.past_hold(group, cid) == "round"
end

return M
