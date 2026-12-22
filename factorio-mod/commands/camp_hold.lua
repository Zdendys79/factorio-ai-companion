-- A companion's step held by a group of units she must keep out of sight of (factorio-ai
-- docs/combat.md 3.6, 3.7; B2: every hold bounded and in the registry; P28: near camps are
-- cleared early).
--
-- Why: a still camp does not move off as a wave does: a step held for it would wait until the
-- camp's booking ran out, and the camp is booked again as soon as she sees it stand -- a hold
-- with no end. A camp that holds base work is in the way: its clearing is due.
-- What:
-- - held(cid, e, pos, reach, group, here): wave_guard's answer for her step to `pos` (work within
--   `reach` of it) whose work area or walk enters the sight of the booked group `group` (`here`:
--   the group whose sight she stands in): "hold" within BOUND_TICKS of her hold's start -- her
--   first hold's, kept while a camp held her within the bound before (steps held by two camps in
--   turn, a camp booked again); no camp held her for the bound: a fresh start for new camps --,
--   the group marked as holding base work (roam_book.hold_work: its clearing orders it first);
--   past the bound the hold is released (out of the registry; roam_book.past_hold, kept while the
--   camp is booked): her walk goes round its sight (a point beside it from which both legs keep
--   out of every booked group's sight; logged once; nil, and that camp holds no step of hers
--   again: goes_on), else a [HOLD FAULT] once with its reason and "refuse": the step is given
--   back failed (refusal) -- never walked into the sight of units she fled from or saw camp: a
--   small biter runs 0.2 tiles a tick to her 0.15, once they see her no flight wins; her mark of
--   a camp that refuses her (holds base work, no end: its clearing first) lasts until her way
--   round is found -- that ends her fault mark too; another companion's way round ends neither;
-- - free(cid): no group holds her step now (her hold's start kept for a re-booking);
-- - round(cid): the way round found for her step this tick, or nil; routed(cid, q): her new walk
--   `q` led by it first (a walk to it whose arrival hands over `q`: then_walk, walk_end.arrive);
--   length(cid, from, pos): the length of her planned walk from `from` to `pos` (by the way round);
-- - refusal(cid): the cause of her step's refusal, in the words of a step a fight held (Python's
--   build_queue_retry: its long wait, freed with the camp);
-- - goes_on(cid, group): whether `group`'s hold of her is past its bound with a way round (it
--   holds no step of hers);
-- - holds(): the holds now for the registry ({["camp:<cid>"] = {state, why, until}}: Python's
--   src/rl/combat_holds.py, with the fights: combat_log.watch).
-- storage.camp_hold[cid] = {since, held_at, at, active, round, why, refused}
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")

local M = {}

M.BOUND_TICKS = 5 * attack_book.HOT_TICKS -- (a wave's bound: wave_guard.BOUND_TICKS)
-- the points of a way round tried beside the group: its sight's radius times these (the corner
-- of the square round its sight circle, then twice and thrice its radius: legs that pass the
-- circle wide enough from farther starts)
local ROUND_SPANS = { math.sqrt(2), 2, 3 }

local function holds_of()
  storage.camp_hold = storage.camp_hold or {}
  return storage.camp_hold
end

-- Her hold record, `group` holding her now: her record's start is her first hold's while a camp
-- held her within the bound before (steps held by two camps in turn never start it afresh); no
-- camp held her for the bound: a new record, a new bound -- for new camps: a camp past its hold
-- keeps that mark while it is booked (roam_book.past_hold).
local function record(cid)
  local h = holds_of()[cid]
  if not (h and game.tick - (h.held_at or 0) <= M.BOUND_TICKS) then
    h = { since = game.tick, held_at = game.tick }
    holds_of()[cid] = h
  end
  h.active, h.at, h.round = true, game.tick, nil
  return h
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

-- Her step at `pos` refused by `group` (module header): the refusal's words in Python's terms --
-- the failure of a step a fight held (build_queue_retry.FIGHT_HELD), its place, the camp's place
-- last (ground_freed tries it again when the camp's booking ends) --, and her mark on the camp
-- (roam_book.hold_work, hers alone) with no end: the camp first in the clearing for as long as
-- any companion's step is refused by it (gone with its booking, or her way round).
local function refuse(cid, h, group, pos, text)
  h.refused = string.format("a fight holds the step: its place (%.0f,%.0f): her way or her work "
    .. "there enters the sight of the camp of %d units at (%.0f,%.0f), past its hold's bound with no "
    .. "way round its sight", pos.x, pos.y, group.units or 0, group.x, group.y)
  roam_book.hold_work(group, cid, text .. " (refused)", math.huge)
end

function M.held(cid, e, pos, reach, group, here)
  local h = record(cid)
  local text = string.format("#%d's step at (%.0f,%.0f)", cid, pos.x, pos.y)
  h.why = string.format("the units at (%.0f,%.0f) in sight of %s", group.x, group.y, text)
  local passed = roam_book.past_hold(group, cid)
  if not passed and game.tick - h.since <= M.BOUND_TICKS then
    roam_book.hold_work(group, cid, text, h.since + M.BOUND_TICKS)
    h.held_at = game.tick
    return "hold"
  end
  local w, why = way_round(e, pos, reach, group, here)
  h.round, h.active = w, false -- (past its bound: released, a way round or a fault)
  roam_book.past_hold(group, cid, w and "round" or "fault") -- (a way round found ends a fault)
  if not w then
    refuse(cid, h, group, pos, text)
  elseif passed ~= "round" then
    roam_book.hold_work(group, cid, nil) -- (no base work of hers refused there now)
  end
  if w and passed ~= "round" then
    log(string.format("[ai-companion] [camp] #%d released: %s held %d ticks, past its bound (%d); she "
      .. "goes round its sight by (%.0f,%.0f)", cid, h.why, game.tick - h.since, M.BOUND_TICKS, w.x, w.y))
  elseif not w and passed ~= "fault" then
    log(string.format("[ai-companion] [HOLD FAULT] camp: %s held %d ticks, past its bound (%d): %s; "
      .. "the step is refused", h.why, game.tick - h.since, M.BOUND_TICKS, why))
  end
  return not w and "refuse" or nil
end

function M.refusal(cid)
  return holds_of()[cid].refused
end

function M.free(cid)
  local h = holds_of()[cid]
  if h then
    h.active, h.round = false, nil
  end
end

function M.round(cid)
  local h = holds_of()[cid]
  return h and h.at == game.tick and h.round or nil
end

function M.length(cid, from, pos)
  local w = M.round(cid)
  return w and u.distance(from, w) + u.distance(w, pos) or u.distance(from, pos)
end

function M.routed(cid, q)
  local w = M.round(cid)
  return w and { target = w, then_walk = q } or q
end

function M.goes_on(cid, group)
  return roam_book.past_hold(group, cid) == "round"
end

function M.holds()
  local out = {}
  for cid, h in pairs(holds_of()) do
    if h.active then
      out["camp:" .. cid] = { state = "camp", why = h.why, ["until"] = h.since + M.BOUND_TICKS }
    end
  end
  return out
end

return M
