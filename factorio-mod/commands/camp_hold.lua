-- A companion's step held by a group of units she must keep out of sight of (factorio-ai
-- docs/combat.md 3.6, 3.7; B2: every hold bounded and in the registry; P28: near camps are
-- cleared early).
--
-- Why: a still camp does not move off as a wave does: a step held for it would wait until the
-- camp's booking ran out, and the camp is booked again as soon as she sees it stand -- a hold
-- with no end. A camp that holds base work is in the way: its clearing is due.
-- What:
-- - held(cid, e, pos, reach, group, task_id, goes): wave_guard's answer for her step (of task
--   `task_id`) to `pos` (work within `reach` of it) whose work area or walk enters the sight of the
--   booked group `group`: "hold" within BOUND_TICKS
--   of her hold's start -- her
--   first hold's, kept while a camp held her within the bound before (steps held by two camps in
--   turn, a camp booked again); no camp held her for the bound: a fresh start for new camps --,
--   the group marked as holding base work (roam_marks.hold_work: its clearing orders it first);
--   past the bound the hold is released (roam_marks.past, kept while the camp is booked) and each
--   step answered by itself, whatever another one got: her walk goes round its sight (a point beside
--   it from which both legs keep out of every booked group's sight; logged once a camp; nil:
--   goes_on), else a [HOLD FAULT] once a camp with its reason and "refuse": the step is given
--   back failed (refusal) -- never walked into the sight of units she fled from or saw camp: a
--   small biter runs 0.2 tiles a tick to her 0.15, once they see her no flight wins; the refused step's
--   mark on the camp (base work, no end: its clearing first, whatever becomes of her) lasts until a way
--   round is found for that very step; but while the camp is being cleared
--   (`goes`(group): nest_clear.goes_for) the step waits for that fight instead of being refused,
--   one more such bound (awaits_fight): the camp the group can beat is cleared, not avoided; both waits
--   are one hold of hers, so the refusal after them tells one fault, with the whole time;
-- - free(cid, task_id): no group holds the step of task `task_id` now: her hold freed when it was
--   that step's or no step's (another held step keeps it -- the pool goes on with her next task
--   meanwhile: wave_guard.hold_task), its start kept for a re-booking;
-- - round(cid, task_id): the way round found for her step of task `task_id` this tick, or nil (her
--   walk planned by it with the nests' keep-off: walk_nest_way.plan);
-- - refusal(cid): why her step is refused, in words and as its cause's record (step_cause.lua: freed
--   with the camp it names);
-- - beside(e, pos, reach, group): the point beside `group` from which her legs from where she
--   stands and on to `pos` (work within `reach` of it) keep out of every booked group's sight
--   (combat_flight_ground.group_on_way) and lead round every seen nest (nest_gather.round_nests:
--   a way round a camp that walks into a nest's keep-off is none), or nil and why not (the way
--   round of her step past its bound, and of the controller's walk: walk_nest_way.clear_way). With
--   no such point to a `pos` within a nest's keep-off, one out of the groups' sight alone: the nest
--   bars that place whatever the camp does, and her walk's plan refuses it in the nest's name;
-- - goes_on(cid, e, pos, reach, group): whether `group`'s hold of her is past its bound and a way round
--   it leads to `pos` (work within `reach` of it): held's answer for a step not started yet;
-- - refusals(): the registry's rows of the camps that refuse a step now, one a camp from its first
--   refusal until its booking ends or a way round is found: {["refusal:<camp id>"] = {state, why,
--   until, past}} (combat_log.watch) -- the fault is the camp's, not each refused step's;
-- - forget(cid): her hold and what was found past it dropped (she is removed).
-- Her hold is the bounded hold "camp:<cid>" (commands/bounded_hold.lua: its start, its registry row
-- while it holds her step); the wait for the fight with a camp is "clearing:<camp id>".
-- storage.camp_hold[cid] = {at, task, round, refused, cause, since, ends}: the tick of her last held look,
-- its task, the way round it found, her step's refusal in words and fields, and of a step that waited for a
-- fight the start of its hold and the end of that wait's bound
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local marks = require("commands.roam_marks")
local bounded_hold = require("commands.bounded_hold")
local ground = require("commands.combat_flight_ground")
local gathering = require("commands.nest_gather")
local step_cause = require("commands.step_cause")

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
-- "past" beyond it or for a group already past it (`passed`: roam_marks.past).
local function hold_state(cid, why, passed)
  return bounded_hold.wait(key_of(cid), {
    state = "camp",
    why = why,
    bound = M.BOUND_TICKS,
    keep = M.BOUND_TICKS,
    over = passed,
  })
end

-- Why a step (`text`: whose, where) is held or refused by `group`, as the registry shows it.
local function why_of(group, text)
  return string.format("the units at (%.0f,%.0f) in sight of %s", group.x, group.y, text)
end

-- The point beside `group` her way to `pos` goes round it by, or nil with why not (module header:
-- beside; a third value true: her work there is out of every group's sight, her way alone is barred).
local function way_round(e, pos, reach, group)
  local si, p = e.surface.index, e.position
  if roam_book.in_sight_along(si, roam_book.way({ pos }), reach) then
    return nil, "her work there lies in its sight"
  end
  if u.distance(p, pos) == 0 then
    return nil, "she stands at her work"
  end
  local sight, offsets = (group.spread or 0) + (group.sight or 0) + u.ARRIVE, {}
  for i, span in ipairs(ROUND_SPANS) do
    offsets[i] = sight * span
  end
  local into_nest
  for _, w in ipairs(ground.beside(e, p, pos, group, offsets)) do
    local way = { p, w, pos }
    if not ground.group_on_way(si, roam_book.way(way)) then
      if gathering.round_nests(e, way) then
        return w
      end
      into_nest = into_nest or w
    end
  end
  if into_nest and ground.nest_at(e, pos) then
    return into_nest
  end
  return nil, into_nest and "each leads into a seen nest's keep-off"
    or "none beside it keeps out of every group's sight", true
end
M.beside = way_round

-- Her step at `pos` refused by `group` (module header): the refusal's words, with all her body `e` would
-- meet there (roam_book.met_on), and its cause's record
-- (step_cause.lua: its place, the camp's -- Python's camp_waits tries it again when no camp stands
-- there), `no_way`, `way_only`: why no way round it was found (way_round's) --, and its mark on the camp
-- (roam_marks.refuse): the camp first in the clearing while it is booked, until that step's way round;
-- `ended`: the tick the bound of her hold, or of its wait for the fight, ended.
local function refuse(cid, e, look, group, pos, no_way, way_only, ended)
  local _, meets = roam_book.met_on(e.surface.index, e.position, group)
  look.refused = string.format("a fight holds the step: its place (%.0f,%.0f): her way or her work "
    .. "there enters the sight of the camp of %d units at (%.0f,%.0f), past its hold's bound with no "
    .. "way round its sight: %s", pos.x, pos.y, meets, group.x, group.y, no_way)
  look.cause = step_cause.danger(step_cause.IN_SIGHT, pos, step_cause.source(group, step_cause.CAMP),
    way_only)
  marks.refuse(group, cid, pos, ended)
end

-- The tick until which her step waits for the fight with `group` past its hold's bound (module header), or
-- nil: nobody goes for it (`goes`), or that wait has spent its own bound (the refusal tells it, so it is no
-- row of the registry beside the camp's refusal).
local function awaits_fight(group, why, goes)
  local key = "clearing:" .. roam_book.id_of(group)
  if not goes(group) then
    bounded_hold.clear(key)
    return nil
  end
  local verdict = bounded_hold.wait(key, {
    state = "camp",
    why = why,
    bound = M.BOUND_TICKS,
    keep = M.BOUND_TICKS,
  })
  if verdict == "held" then
    return bounded_hold.since(key) + M.BOUND_TICKS
  end
  bounded_hold.free(key)
  return nil
end

function M.held(cid, e, pos, reach, group, task_id, goes)
  local last, look = looks()[cid], { at = game.tick, task = task_id }
  looks()[cid] = look
  local text = marks.step_words(cid, pos)
  local why = why_of(group, text)
  local verdict = hold_state(cid, why, marks.past(group, cid))
  local since = bounded_hold.since(key_of(cid))
  if verdict == "held" then
    marks.hold_work(group, cid, text, since + M.BOUND_TICKS)
    return "hold"
  end
  if last and last.task == task_id and game.tick - last.at <= M.BOUND_TICKS then
    look.since, look.ends = last.since, last.ends
  end
  local round, no_way, way_only = way_round(e, pos, reach, group)
  local fight_ends = not round and awaits_fight(group, why, goes)
  if fight_ends then
    look.since, look.ends = look.since or since, fight_ends
    marks.pass(group, cid, "fight") -- (her hold is over: what follows is this wait, then the refusal)
    bounded_hold.free(key_of(cid)) -- (the fight's own wait holds the step now)
    marks.hold_work(group, cid, text, fight_ends)
    return "hold"
  end
  since = look.since or since
  local ends = math.min(look.ends or since + M.BOUND_TICKS, game.tick)
  local ticks, bound = game.tick - since, ends - since
  local first = marks.pass(group, cid, round and "round" or "fault")
  bounded_hold.free(key_of(cid)) -- (released, or the camp's refusal: refusals)
  if not round then
    refuse(cid, e, look, group, pos, no_way, way_only, ends)
    if first then
      bounded_hold.fault("camp", why .. " held", ticks, bound,
        "no way round its sight: " .. no_way .. "; the step is refused")
    end
    return "refuse"
  end
  look.round = round
  marks.let_go(group, cid, pos)
  if first then
    log(string.format("[ai-companion] [camp] #%d released: %s held %d ticks, past its bound (%d); she "
      .. "goes round its sight by (%.0f,%.0f)", cid, why, ticks, bound, round.x, round.y))
  end
  return nil
end

function M.refusals()
  local out = {}
  for _, one in ipairs(roam_book.marked()) do
    local mark = marks.refusal(one.rec)
    if mark then
      out["refusal:" .. roam_book.id_of(one.rec)] = { state = "camp", why = why_of(one.rec, mark.text),
        ["until"] = mark.ended, past = true }
    end
  end
  return out
end

function M.refusal(cid)
  local look = looks()[cid]
  return look.refused, look.cause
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

function M.goes_on(cid, e, pos, reach, group)
  return marks.past(group, cid) and way_round(e, pos, reach, group) ~= nil
end

return M
