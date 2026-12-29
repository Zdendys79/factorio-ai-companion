-- The companions who fight a group together (factorio-ai docs/combat.md 3.4, 7.5; P28, his words: the
-- helpers are the predators -- neither fights nor flees alone while the other can help in time).
--
-- Why: a group one companion cannot kill above her reserve may fall to two; her flight from units
-- that outrun her cannot succeed, while the other companion, armed and near, would have turned
-- the fight. One verdict is given for both: two on one pack, each by her own health, armour and view,
-- leave one of them alone in the fight the other called her to.
-- What:
-- - wins(cid, e, group, kit, nums): the fight (combat_pair_judge.winner) in which she kills `group` with the
--   companions who come, or nil -- judged alone, nobody called. One who comes: another companion of the
--   clearing members' roles (nest_safety.members), armed (her rounds and rate: combat_arms.armed), in this
--   fight with her already, in flight from the same units with no armed turret of ours in that flight's reach
--   (combat_haven.flees_from), on the same nest clearing (its own units aside before its fight), or held by
--   no fight, heal or clearing of her own (a call brings her from any other work: combat_errand). None with
--   whom this fight was given up, until fewer units are left of it;
-- - together(cid, e, group, kit, nums): whether she fights `group` with them, and the seconds it takes: on
--   the verdict that stands for the two (verdict), else on a new one (wins) -- won, each of them is called to
--   the fight (call); lost, the one that stood ends for both (give_up). Given, looked up, kept and given up
--   by one read of the two, whoever asks (combat_pair_judge.seen), it stands while no more units are upon
--   them than it was given for, both are above their reserve -- or a flight would cost the one it is at
--   more --, and the other is armed and in that fight, on her way to it or called to it a look ago: one who
--   is not with her by then gives the fight up for both;
-- - helps(cid, e, group, kit, nums): the fight with `group` she goes into for the companion it is at,
--   {seconds, units, goal} (units and goal as shared's), or nil: called to that one's flight, she kills it
--   beside her -- she comes on, whatever sees her on the way, though the other cannot wait for her in a fight
--   (no verdict: that one flees on), and fights on when the pack turns to her;
-- - turns(cid, e, group, kit, nums, caught): whether her flight ends in a fight beside the other: a verdict
--   stands, or -- her flight `caught` (combat_engage_rule.caught) and dearer than the fight -- they win now;
-- - shared(cid, e, group, kit, nums): what of `group` another companion needs her against: {units, goal},
--   or nil. The units: those that hunt one in her flight (they see her and outrun her: P28, she fights
--   them or stays with her, on a clearing too), else those the verdict that stands for her is on; the
--   goal: the way there as a goal of the defence, nil where the other is no farther than her gun reaches;
-- - beside(cid, e, group, kit, nums): the judge of a companion as the refuge of her flight from `group`: a
--   function of that companion's id, whether the two kill it once she is there -- from its first shot on --;
--   unarmed (no `kit`): whether the other kills it alone --, so a flight never
--   leads a crowd onto a companion who falls to it too. The look's group carries it (`group.beside`), as
--   its judge of a turret's place (combat_engage_rule.saves);
-- - meet(cid, e, group, flight): in her `flight` from units that outrun her, every armed companion who is
--   free, can be there before the flight ends and with whom she would kill them called to her (whether one
--   is): no verdict on a fight yet, one is given once that one is near enough. To a turret of ours in its
--   reach all of them who can be there by a way not past the units, when she does not win at it alone and
--   they hold it together: that call stands while she waits there, its goal is the turret;
-- - call_of(cid): the fight `cid` was called to or called another to ({id, x, y, spread, deadline, help}: a
--   defend goal of combat_defend.goal), while the other is in it or the call is new -- called to a flight,
--   the other's place while she flees or fights --; else nil, the call dropped;
-- - holds(cid): whether she holds the turret of her call with the other (call_of's `holds`);
-- - mate(cid): where the other of her call that stands is (call_of), or nil: she fights and flees round the
--   units toward her;
-- - release(cid): her calls dropped (she reached the place with nothing left there).
-- storage.combat_help[cid] = {by, x, y, spread, deadline, tick, units, members, rate, flight, lost}: the call
--   to her, to a `flight`, or with the verdict of the two -- till its deadline (WALK_SLACK x the last one's
--   run and the fight's seconds, set at the first call; tick: when it was given; units: how many it was given
--   for, `members` those units: the call is to this fight while one of them is upon the two; rate: their
--   rounds a second), or, given up, the number of units it was `lost` with
local u = require("commands.init")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local nest_clear = require("commands.nest_clear")
local units_judge = require("commands.nest_units_judge")
local rest = require("commands.combat_rest")
local still = require("commands.combat_still")
local flight_way = require("commands.combat_flight")
local refuge = require("commands.combat_refuge")
local havens = require("commands.combat_haven")
local judge = require("commands.combat_pair_judge")
local cost = require("commands.combat_pair_cost")

local M = {}

M.HOLD = 3 -- tiles round the turret of a call within which the two circle it

-- Companion `cid` (body `e`) as a member of a fight (combat_pair_judge).
local function member(cid, e, kit, nums)
  return { cid = cid, e = e, kit = kit, nums = nums }
end

-- The calls within their deadline.
local function calls()
  storage.combat_help = storage.combat_help or {}
  for called, help in pairs(storage.combat_help) do
    if game.tick > help.deadline then
      storage.combat_help[called] = nil
    end
  end
  return storage.combat_help
end

-- The combat loop's record of companion `cid` (nil: idle).
local function record(cid)
  return storage.combat_loop and storage.combat_loop[cid]
end

-- The other one of the call `help` to `called` when `cid` is one of the two, else nil.
local function partner(cid, called, help)
  return called == cid and help.by or (help.by == cid and called) or nil
end

-- The call between `cid` and `other`, whoever made it, or nil.
local function call_between(cid, other)
  for called, help in pairs(calls()) do
    if partner(cid, called, help) == other then
      return help
    end
  end
  return nil
end

-- The defend goal that leads to the fight of the companion `other`.
local function goal_to(other, place, deadline)
  return { id = "help:" .. other, x = place.x, y = place.y, spread = place.spread or 0, deadline = deadline,
    help = true }
end

-- Whether the combat loop's record `rec` is a flight whose refuge is the companion `other`.
local function flees_to(rec, other)
  return rec ~= nil and rec.state == "flee" and rec.flight ~= nil and rec.flight.guard == other
end

-- Whether the combat loop's record `rec` is a fight with `group`: she shoots at a unit of it.
local function fights(rec, group)
  for _, one in ipairs(rec and rec.state == "engage" and rec.target and group.units or {}) do
    if one.entity == rec.target then
      return true
    end
  end
  return false
end

-- Whether companion `other`, called to one fight with `cid`, is in it: fighting, or on her way there.
local function in_it(other, cid)
  local rec = record(other)
  return rec ~= nil and (rec.state == "engage" or (rec.state == "defend" and rec.wave == "help:" .. cid))
end

-- Whether the call `help` was given no longer than a look ago: the one called has not answered it yet.
local function is_new(help)
  return help.tick ~= nil and game.tick - help.tick <= threat.LOOK_TICKS
end

-- Whether the call `help` is to the fight with the units of `read` (the common read of its two): one of those
-- it was made for is upon them still -- by the units, for a camp that comes into the read moves its centre.
local function same_fight(help, read)
  return threat.any_of(help.members, read)
end

-- Whether what companion `cid` does in the loop leaves her free for another's fight with `group`: nothing but
-- a flight from the same units with no turret of ours in its reach, her steps aside (out of no rest:
-- combat_rest.under_way), a rest that heals nothing more or a walk to the base's defence (a call outranks
-- it: combat_defend.goal).
local function free_for(cid, group)
  local rec = record(cid)
  if rec == nil or rec.state == "defend" or rest.only_waits(rec, u.body(cid)) then
    return true
  end
  return (rec.state == "aside" and not rest.under_way(rec))
    or (havens.flees_from(rec, group) and not flight_way.to_a_turret(u.body(cid), rec.flight))
end

-- Whether companion `cid`, held by no fight with the units of `read` yet, may go into it beside `by`: on the
-- clearing they are both on, else held by nothing of her own (free_for) and no nest clearing owning her (its
-- order is the group's: combat_errand).
local function may_come(cid, by, read)
  local rec, owned = record(cid), nest_clear.owns(cid)
  -- (the clearing's own units before its fight: a flight from them begins that fight for all -- nest_clear)
  local before = owned and not nest_clear.fighting(cid, false) and nest_clear.expected(cid, read)
  if owned and (before or owned ~= nest_clear.owns(by)) then
    return false
  end
  return (owned and rec and rec.state == "clear") or free_for(cid, read)
end

-- Whether companion `cid` fights the units of `read`, the common read of the two, beside `by` now or comes
-- when called: shooting at one, in the fight one of them called the other to, or free to go (may_come) --
-- never into a fight the two gave up until fewer units are left of it.
local function comes(cid, by, read)
  local rec, help = record(cid), call_between(cid, by)
  local called = help ~= nil and same_fight(help, read)
  if called and help.lost then
    return #read.units < help.lost and may_come(cid, by, read)
  end
  return fights(rec, read) or flees_to(rec, by) or (called and in_it(cid, by)) or may_come(cid, by, read)
end

-- The armed companions who come to the fight of `me` (a member) with `group`.
local function helpers_of(me, group)
  local out = {}
  for _, m in ipairs(safety.members()) do
    local other = m.cid ~= me.cid and m.kit and m.nums and m.e.surface == me.e.surface
    if other and comes(m.cid, me.cid, (judge.seen({ me, m }, group))) then
      out[#out + 1] = m
    end
  end
  return out
end

function M.wins(cid, e, group, kit, nums)
  if not (kit and nums and group.x) then
    return nil
  end
  local me = member(cid, e, kit, nums)
  return judge.winner(me, helpers_of(me, group), group)
end

-- Every other one of `fight`'s party (combat_pair_judge) called to it by `cid`, the last of them there in
-- `run` seconds; a standing call between the two keeps its deadline. `flight`: to her flight, not to a fight
-- taken; `at`: to the turret of ours that flight goes to.
local function call(cid, fight, run, flight, at)
  local group, ticks = fight.group, math.ceil(threat.WALK_SLACK * (run + fight.seconds) * 60)
  for _, m in ipairs(fight.party) do
    if m.cid ~= cid then
      local kept = call_between(cid, m.cid)
      if calls()[cid] == kept then
        calls()[cid] = nil -- (one call for the two)
      end
      calls()[m.cid] = { by = cid, x = group.x, y = group.y, spread = group.spread or 0,
        deadline = kept and not kept.lost and kept.deadline or game.tick + ticks,
        tick = game.tick, units = #group.units, members = threat.entities_of(group.units),
        rate = group.rounds / fight.seconds, flight = flight, at = at }
    end
  end
end

-- The armed member `other`, or nil: unarmed or gone.
local function armed_member(other)
  for _, m in ipairs(safety.members()) do
    if m.cid == other and m.kit and m.nums then
      return m
    end
  end
  return nil
end

-- The units of `read` as the body `e` sees them, by the numbers `nums`.
local function as_seen_by(e, read, nums)
  return threat.group_from(e, threat.entities_of(read.units), nums.by_name)
end

-- The fight of member `m` alone with the units of `group`, read by a companion with no gun, when she kills
-- them above her reserve; or nil.
local function alone(m, group)
  local read = as_seen_by(m.e, group, m.nums)
  local kills, seconds = units_judge.killable(m.e, read, m.kit, m.nums)
  return kills and { party = { m }, group = read, seconds = seconds } or nil
end

-- The fight with `group` of `cid` (unarmed with no `kit`) and the member `helper` beside her when it is won,
-- or nil.
local function fight_beside(cid, e, group, kit, nums, helper)
  if not kit then
    return alone(helper, group)
  end
  return judge.beside(member(cid, e, kit, nums), helper, group)
end

function M.beside(cid, e, group, kit, nums)
  return function(other)
    local helper = armed_member(other)
    return helper ~= nil and fight_beside(cid, e, group, kit, nums, helper) ~= nil
  end
end

-- Whether the straight way from `from` to `place` leads into the sight of `group`, nearer to it than `place`.
local function past_them(from, place, group)
  local near = math.min(u.distance(place, group), threat.SIGHT + (group.spread or 0))
  return flight_way.leg_enters(from, place, group, near - u.ARRIVE)
end

-- Those who can be at `place` before her flight ends, of the armed ones who come to the fight of `me` with
-- `group`, and the ticks the last of them runs. `past`: none whose way there leads past the units.
local function in_time(me, group, place, past)
  local out, last = {}, 0
  for _, helper in ipairs(helpers_of(me, group)) do
    local run = u.distance(place, helper.e.position) / threat.run_speed(helper.e)
    local late = game.tick + run > record(me.cid).deadline
    if not (late or (past and past_them(helper.e.position, place, group))) then
      out[#out + 1], last = helper, math.max(last, run)
    end
  end
  return out, last
end

-- meet's call to the turret of ours at `at` her flight goes to (module header).
local function meet_at(me, group, at)
  if refuge.holds_at(me.cid, me.e, at, group, me.kit, me.nums) then
    return false
  end
  local helpers, last = in_time(me, group, at, true)
  local party = { me }
  for i, helper in ipairs(helpers) do
    party[i + 1] = helper
  end
  local fight = #helpers > 0 and refuge.stand_with(party, at, group)
  if fight then
    local taken = { party = party, group = group, seconds = fight.seconds }
    call(me.cid, taken, last / 60, true, { x = at.x, y = at.y, spread = M.HOLD })
  end
  return fight and true or false
end

function M.meet(cid, e, group, flight)
  if not flight_way.faster(e, group) then
    return false
  end
  local kit, nums = arms.armed(e)
  local me = member(cid, e, kit, nums)
  local turret = flight_way.to_a_turret(e, flight)
  if turret then
    return kit ~= nil and nums ~= nil and meet_at(me, group, turret)
  end
  local called = false
  for _, helper in ipairs((in_time(me, group, e.position))) do
    local run = u.distance(e.position, helper.e.position) / threat.run_speed(helper.e) -- (ticks)
    local fight = fight_beside(cid, e, group, kit, nums, helper)
    if fight and fight.group.x then
      call(cid, fight, run / 60, true)
      called = true
    end
  end
  return called
end

-- The calls to a fight (none to a flight: no verdict was given) between `me` (a member) and another armed one
-- that are to the fight with `group` now: {help, party, read, front} each -- `party` the two, `read` their
-- common one, `front` the member it is at (combat_pair_judge.seen) --, to its place from now on, given up or
-- not: it goes where the units go.
local function shared_fights(me, group)
  local out = {}
  for called, help in pairs(calls()) do
    local other = not help.flight and partner(me.cid, called, help)
    local helper = other and armed_member(other)
    local party = helper and { me, helper }
    local read, front = nil, nil
    if party then
      read, front = judge.seen(party, group)
    end
    if read and same_fight(help, read) then
      help.x, help.y, help.spread = read.x, read.y, read.spread
      out[#out + 1] = { help = help, party = party, read = read, front = front }
    end
  end
  return out
end

-- The fight of the call `help` given up for both its companions, `read` upon them now.
local function give_up(help, read)
  help.lost = math.min(help.lost or math.huge, help.units or math.huge, #read.units)
end

-- Whether the verdict of `fight` (shared_fights) still holds, the same for each of the two (module header:
-- together).
local function holds(fight)
  local help, read, front = fight.help, fight.read, fight.front
  if #read.units > (help.units or 0) then
    return false
  end
  local spare = math.huge
  for _, m in ipairs(fight.party) do
    spare = math.min(spare, safety.spare_health(m.e))
  end
  return spare > 0 or judge.dearer(front, read, cost.damage(front, read, read.rounds / help.rate, 0))
end

-- The verdict that stands for `me` (a member) in the fight with `group` (one of shared_fights; module header:
-- together), or nil; given up when the other is not in it with her.
local function verdict(me, group)
  for _, fight in ipairs(shared_fights(me, group)) do
    local help, other, read = fight.help, fight.party[2].cid, fight.read
    if not help.lost then
      if not (in_it(other, me.cid) or (is_new(help) and comes(other, me.cid, read))) then
        give_up(help, read)
      elseif holds(fight) then
        return fight
      end
    end
  end
  return nil
end

function M.together(cid, e, group, kit, nums)
  if not (kit and nums) then
    return false
  end
  local me = member(cid, e, kit, nums)
  local stands = verdict(me, group)
  if stands then
    return true, stands.read.rounds / stands.help.rate
  end
  local fight = M.wins(cid, e, group, kit, nums)
  if not fight then
    for _, lost in ipairs(shared_fights(me, group)) do
      give_up(lost.help, lost.read)
    end
    return false
  end
  call(cid, fight, fight.last)
  return true, fight.seconds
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

-- Whether the call `help` is to a turret its caller stands at or flees to, from units it was made for still
-- round it, within its deadline: both hold that place, seen or not (P28: all fight together).
local function stand_holds(help)
  local rec, body = record(help.by), u.body(help.by)
  if not (help.at and rec and body) or game.tick > help.deadline then
    return false
  end
  local goal = rec.flight and rec.flight.refuge or body.position
  return u.distance(goal, help.at) <= flight_way.STAND and threatened(help)
end

-- The call between `cid` and another that stands (module header: call_of) and that other, or nil; one that
-- does not is dropped.
local function standing(cid)
  for called, help in pairs(calls()) do
    local other = partner(cid, called, help)
    if other and not help.lost then
      local rec = record(other)
      local flees = help.flight and rec ~= nil and rec.state == "flee"
      if flees or stand_holds(help) or in_it(other, cid) or is_new(help) then
        return help, other
      end
      calls()[called] = nil
    end
  end
  return nil
end

-- Her way (`me`) on to the turret of the call `help`, where `helper` waits, past the units of `group` that
-- see her: while the two hold that place with it; or nil.
local function on_to_turret(me, helper, help, group)
  local fight = u.distance(me.e.position, help.at) > flight_way.STAND and same_fight(help, group)
    and not past_them(me.e.position, help.at, group) and refuge.stand_with({ me, helper }, help.at, group)
  return fight and { seconds = fight.seconds, units = group, goal = M.call_of(me.cid) } or nil
end

function M.helps(cid, e, group, kit, nums)
  local help, other = standing(cid)
  local helper = help and help.flight and kit and nums and armed_member(other)
  if helper and help.at and help.by == other then
    return on_to_turret(member(cid, e, kit, nums), helper, help, group)
  end
  local fight = helper and fight_beside(cid, e, group, kit, nums, helper)
  local rec = record(cid)
  local goes_on = rec ~= nil and rec.state == "engage" and rec.why == "helps"
  if not fight or (fight.front == cid and not goes_on) then
    return nil
  end
  return { seconds = fight.seconds, units = as_seen_by(e, fight.group, nums), goal = M.call_of(cid) }
end

function M.turns(cid, e, group, kit, nums, caught)
  if not (kit and nums) or #group.units == 0 then
    return false
  elseif verdict(member(cid, e, kit, nums), group) then
    return true
  end
  local fight = caught and M.wins(cid, e, group, kit, nums)
  return fight ~= nil and fight ~= false and fight.life
end

-- The units of `group` that see the body `prey` and outrun it, as `cid`'s own read (nil: none).
local function after(prey, group)
  local by_entity, hers = {}, {}
  for _, one in ipairs(group.units) do
    by_entity[one.entity] = one
  end
  local read = threat.group_from(prey, threat.entities_of(group.units))
  if flight_way.escapes(prey, read) then
    return nil
  end
  for i, one in ipairs(still.seen_by(prey, read.units)) do
    hers[i] = by_entity[one.entity]
  end
  return #hers > 0 and threat.group_of(hers, 0) or nil
end

-- The units of `group` that hunt another companion in her flight, as one read, and that companion; or nil.
local function hunters(cid, e, group)
  for other, rec in pairs(storage.combat_loop or {}) do
    local prey = other ~= cid and rec.state == "flee" and u.body(other)
    local hers = prey and prey.surface == e.surface and after(prey, group)
    if hers then
      return hers, other
    end
  end
  return nil
end

function M.shared(cid, e, group, kit, nums)
  if not (kit and nums) or #group.units == 0 then
    return nil
  end
  local units, other = hunters(cid, e, group)
  if not units then
    local fight = verdict(member(cid, e, kit, nums), group)
    units, other = fight and as_seen_by(e, fight.read, nums), fight and fight.party[2].cid
  end
  if not units or u.distance(e.position, u.body(other).position) <= nums.range then
    return units and { units = units }
  end
  local run = u.distance(e.position, units) / threat.run_speed(e)
  return { units = units, goal = goal_to(other, units, game.tick + math.ceil(threat.WALK_SLACK * run)) }
end

function M.release(cid)
  for called, help in pairs(calls()) do
    if partner(cid, called, help) then
      calls()[called] = nil
    end
  end
end

function M.call_of(cid)
  local help, other = standing(cid)
  local body = help and help.flight and u.body(other)
  local goal = help and goal_to(other, help.at or (body and body.position) or help, help.deadline)
  if goal then
    goal.turret, goal.holds = help.at ~= nil, stand_holds(help)
  end
  return goal
end

function M.holds(cid)
  local goal = M.call_of(cid)
  return goal ~= nil and goal.holds
end

function M.mate(cid)
  local _, other = standing(cid)
  local body = other and u.body(other)
  return body and body.position
end

return M
