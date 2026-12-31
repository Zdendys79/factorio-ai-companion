-- The calls of one companion to the fight of another (factorio-ai docs/combat.md 3.4, 7.5; P28: neither
-- fights alone while the other can help in time) -- the one book of them, for commands/combat_allies.lua,
-- which judges the fights they are given for.
--
-- Why: who is called where, and whether that still stands, is asked by the one called, by who called her and
-- by a third who would call her too; each must read the same.
-- What:
-- - all(): the calls within their deadline; record(cid): the combat loop's record of a companion (nil: idle);
-- - partner(cid, called, help), between(cid, other): the other one of a call; the call of the two;
-- - give(cid, fight, run, flight, at): the call to a fight or a flight made (below);
-- - in_it(other, cid), is_new(help), same_fight(help, read), turret_of(help), holds(help): what is so of one;
-- - standing(cid), bound_to(cid, by): the call of hers that stands; the one that binds her to one but `by`;
-- - goal_to(other, place, deadline): the walk to it as a goal of the defence (combat_defend.goal);
-- - release(cid): her calls dropped.
-- storage.combat_help[cid] = {by, x, y, spread, deadline, tick, units, members, rate, flight, lost}: the call
--   to her, to a `flight`, or with the verdict of the two -- till its deadline (WALK_SLACK x the last one's
--   run and the fight's seconds, set at the first call; tick: when it was given; units: how many it was given
--   for, `members` those units: the call is to this fight while one of them is upon the two; rate: their
--   rounds a second), or, given up, the number of units it was `lost` with
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")

local M = {}

-- The calls within their deadline.
function M.all()
  storage.combat_help = storage.combat_help or {}
  for called, help in pairs(storage.combat_help) do
    if game.tick > help.deadline then
      storage.combat_help[called] = nil
    end
  end
  return storage.combat_help
end

-- The combat loop's record of companion `cid` (nil: idle).
function M.record(cid)
  return storage.combat_loop and storage.combat_loop[cid]
end

-- The other one of the call `help` to `called` when `cid` is one of the two, else nil.
function M.partner(cid, called, help)
  return called == cid and help.by or (help.by == cid and called) or nil
end

-- The call between `cid` and `other`, whoever made it, or nil.
function M.between(cid, other)
  for called, help in pairs(M.all()) do
    if M.partner(cid, called, help) == other then
      return help
    end
  end
  return nil
end

-- The defend goal that leads to the fight of the companion `other`.
function M.goal_to(other, place, deadline)
  return { id = "help:" .. other, x = place.x, y = place.y, spread = place.spread or 0, deadline = deadline,
    help = true }
end

-- Whether companion `other`, called to one fight with `cid`, is in it: fighting, or on her way there.
function M.in_it(other, cid)
  local rec = M.record(other)
  return rec ~= nil and (rec.state == "engage" or (rec.state == "defend" and rec.wave == "help:" .. cid))
end

-- Whether the call `help` was given no longer than a look ago: the one called has not answered it yet.
function M.is_new(help)
  return help.tick ~= nil and game.tick - help.tick <= threat.LOOK_TICKS
end

-- Whether a unit the call `help` was made for is still in the watch round its turret.
local function threatened(help)
  for _, unit in ipairs(help.members) do
    if unit.valid and u.distance(unit.position, help.at) <= threat.WATCH then
      return true
    end
  end
  return false
end

-- The turret of the call `help` while its caller stands at it or flees to it, or nil: none, or she left it.
function M.turret_of(help)
  local rec, body = M.record(help.by), u.body(help.by)
  local goal = body and (rec and rec.flight and rec.flight.refuge or body.position)
  return help.at and goal and u.distance(goal, help.at) <= flight_way.STAND and help.at or nil
end

-- Whether the call `help` is to a turret its caller stands at or flees to, from units it was made for still
-- round it, within its deadline: both hold that place, seen or not (P28: all fight together).
function M.holds(help)
  return M.record(help.by) ~= nil and M.turret_of(help) ~= nil and game.tick <= help.deadline
    and threatened(help)
end

-- Whether the call `help` between `cid` and `other` stands (standing).
local function is_kept(cid, other, help)
  local rec = M.record(other)
  local flees = help.flight and rec ~= nil and rec.state == "flee"
  return not help.lost and (flees or M.holds(help) or M.in_it(other, cid) or M.is_new(help))
end

-- The call between `cid` and another that stands and that other, or nil; one that does not is dropped.
function M.standing(cid)
  for called, help in pairs(M.all()) do
    local other = M.partner(cid, called, help)
    if other and is_kept(cid, other, help) then
      return help, other
    elseif other and not help.lost then
      M.all()[called] = nil
    end
  end
  return nil
end

-- The call that stands between `cid` and another than `by`, or nil.
function M.bound_to(cid, by)
  for called, help in pairs(M.all()) do
    local other = M.partner(cid, called, help)
    if other and other ~= by and is_kept(cid, other, help) then
      return help
    end
  end
  return nil
end

-- Whether the call `help` is to the fight with the units of `read` (the common read of its two): one of those
-- it was made for is upon them still -- by the units, for a camp that comes into the read moves its centre.
function M.same_fight(help, read)
  return threat.any_of(help.members, read)
end

-- Every other one of `fight`'s party (combat_pair_judge) called to it by `cid`, the last of them there in
-- `run` seconds; a standing call between the two keeps its deadline. `flight`: to her flight, not to a fight
-- taken; `at`: to the turret of ours that flight goes to.
function M.give(cid, fight, run, flight, at)
  local group, ticks = fight.group, math.ceil(threat.WALK_SLACK * (run + fight.seconds) * 60)
  for _, m in ipairs(fight.party) do
    if m.cid ~= cid then
      local kept = M.between(cid, m.cid)
      if M.all()[cid] == kept then
        M.all()[cid] = nil -- (one call for the two)
      end
      M.all()[m.cid] = { by = cid, x = group.x, y = group.y, spread = group.spread or 0,
        deadline = kept and not kept.lost and kept.deadline or game.tick + ticks,
        tick = game.tick, units = #group.units, members = threat.entities_of(group.units),
        rate = group.rounds / fight.seconds, flight = flight, at = at }
    end
  end
end

function M.release(cid)
  for called, help in pairs(M.all()) do
    if M.partner(cid, called, help) then
      M.all()[called] = nil
    end
  end
end

return M
