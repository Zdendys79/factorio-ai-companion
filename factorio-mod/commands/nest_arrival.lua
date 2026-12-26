-- Whether a companion is where her fight's walk was to lead her, and a clearing order's members
-- together at its gather point (factorio-ai docs/combat.md 3.5; P28: as one group) -- for every walk of
-- the combat loop's errands and commands/nest_clear.lua.
--
-- Why: two bodies cannot stand on one point, and a walk may end beside it (its goal moved onto free
-- ground, another's body in the way): the walk and the order's test ask the same question here, so a
-- member whose walk is over is there for the order too.
-- What:
-- - ended_at(cid, point), reached(cid, e, point): how her walk to `point` ended; whether she reached it
--   (below);
-- - there(order, e): whether her body `e` is there: within a walk's arrival (u.ARRIVE) of the gather
--   point, or of a place where a member's walk to it ended (order.there[cid] = {x, y, gather}:
--   `gather` the point it was walked to for, so none counts once the order gathers at another);
-- - note(order, cid, e): her walk to the gather point is over: the place she stands on kept, her first
--   there; false, nothing kept, where it ended farther than BESIDE off it: the others would gather
--   without her, so the order gathers at her place instead (nest_clear);
-- - gathered(order): whether every member is there, none of them in flight, none gone;
-- - ungathered(order): why not: "not gathered (companion C N tiles off; ...)"
--   -- each member's distance from the gather point, "fleeing" for one in flight, and her walk's state
--   for one not there (combat_still_line.walk_of): what held a walk too slow;
-- - each(order, tell): `tell(cid, e)` of every member in cid order: "companion C <text>; ...", "gone" for
--   one whose body is.
local u = require("commands.init")
local still_line = require("commands.combat_still_line")

-- tiles: a walk's end this near the gather point is beside it, and a body this near its walk's end has not
-- left it -- another's body or a building's side (the walker's goal moved by some 3) and her arrival
local BESIDE = 6

local M = {}

-- Whether the walk `q` of `cid` arrived and she stands beside its end no more.
local function has_left(cid, q)
  local e = u.body(cid)
  return q.ended == "arrived" and e ~= nil and u.distance(e.position, q.target) > BESIDE
end

-- How the walk her combat loop set last (storage.combat_loop[cid].walk) ended, when it led to
-- `point` (q.ended: "arrived" at the spot the walker moved its target to, or a give-up's result);
-- nil while it goes on, led elsewhere, or once she left the spot it led her to (a fight, a flight: her
-- walk there is a new one) -- so a waypoint on water is reached, and a walk given up is not set again
-- (commands/combat_errand.lua, combat_stranded.lua; q.ended: commands/walk_end.lua).
function M.ended_at(cid, point)
  local going = storage.combat_loop and storage.combat_loop[cid]
  local q = going and going.walk
  if not (q and q.ended and point) or has_left(cid, q) then
    return nil
  end
  return u.distance(q.asked or q.target, point) < u.ARRIVE and q.ended or nil
end

-- Whether she reached `point`: within ARRIVE, or her walk to it arrived (ended_at).
function M.reached(cid, e, point)
  if u.distance(e.position, point) <= u.ARRIVE then
    return true
  end
  local ended = M.ended_at(cid, point)
  return ended == "arrived" or ended == "approx_arrived"
end

function M.there(order, e)
  if u.distance(e.position, order.gather) <= u.ARRIVE then
    return true
  end
  for _, place in pairs(order.there or {}) do
    if place.gather == order.gather and u.distance(e.position, place) <= u.ARRIVE then
      return true
    end
  end
  return false
end

function M.note(order, cid, e)
  if u.distance(e.position, order.gather) > BESIDE then
    return false
  end
  order.there = order.there or {}
  local kept = order.there[cid]
  if not (kept and kept.gather == order.gather) then
    order.there[cid] = { x = e.position.x, y = e.position.y, gather = order.gather }
  end
  return true
end

local function flees(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  return rec ~= nil and rec.state == "flee"
end

function M.gathered(order)
  for cid in pairs(order.members) do
    local e = u.body(cid)
    if not e or flees(cid) or not M.there(order, e) then
      return false
    end
  end
  return true
end

function M.each(order, tell)
  local cids, out = {}, {}
  for cid in pairs(order.members) do
    cids[#cids + 1] = cid
  end
  table.sort(cids)
  for i, cid in ipairs(cids) do
    local e = u.body(cid)
    out[i] = string.format("companion %d %s", cid, e and tell(cid, e) or "gone")
  end
  return table.concat(out, "; ")
end

-- Her part of ungathered's line.
local function off_text(order, cid, e)
  local off = string.format("%.0f tiles off", u.distance(e.position, order.gather))
  if flees(cid) then
    return off .. ", fleeing"
  end
  return M.there(order, e) and off or off .. ", " .. still_line.walk_of(cid)
end

function M.ungathered(order)
  return "not gathered (" .. M.each(order, function(cid, e)
    return off_text(order, cid, e)
  end) .. ")"
end

return M
