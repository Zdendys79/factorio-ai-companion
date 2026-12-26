-- She steps out of the way of a group that comes at her and does not see her yet (factorio-ai
-- docs/combat.md 3.7; P28: she keeps her distance, flees from large numbers).
--
-- Why: units faster than her that she cannot kill must never get to see her: seen, she only delays the
-- catch, and with no turret near it is her death. Her walks are kept out of their sight
-- (commands/wave_guard.lua); a group whose course leads over the place where she stands or works
-- comes to her there. A flight from it at the edge of her watch cost her long spans of work for
-- groups that never came; a few steps off its course do not: it passes, and she goes on at once.
-- What: run(cid, e, rec, group, kit, nums, enter) -> true while she steps aside ("aside", a state of the
-- combat loop, her step held but not counted as a fight), "late" when the group followed her past its
-- pursuit time or no way leads off its course (then she flees it), else false: `group` is one of her
-- look she cannot kill, no unit of which sees her, and she has no errand now (combat_loop). She does
-- - from a knot of it that comes at her (commands/threat_course.lua: coming) -- one she kills alone, a
--   unit or two that run about in a crowd, is no reason --, its units faster than she is, once its
--   centre is within the distance from which its course can still be left: a runner slower than it gets
--   no farther from its line than the distance times her speed by its (starts_at);
-- - not as a clearing's member or on her stranded way home (those walks are planned round it at every
--   look), nor where she stands at an armed turret of ours (combat_flight.turret_refuge within STAND:
--   one she would first have to run to answers nothing, for nobody sends her there before she is seen)
--   and beats it with the turrets there (combat_refuge.holds_at), or holds free ones beside which she
--   does (combat_stand.wins): such a fight at the turrets is hers;
-- - along the way off that course that gets her out of its sight (commands/combat_aside_way.lua), taken
--   anew before its end, once the group's course turned by more than TURNED or another group comes
--   into it;
-- - until its course no longer comes within CLEAR tiles of its sight of her;
-- - at most BOUND_TICKS with no FRESH_TICKS free of such a group between (B2: the bounded hold
--   "aside:<cid>", a fault past it): past it she works on until a unit sees her.
-- `enter`: the combat loop's own entry of a state.
-- forget(cid): the hold of her steps aside dropped (she is removed).
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local bounded_hold = require("commands.bounded_hold")
local combat_log = require("commands.combat_log")
local course = require("commands.threat_course")
local flight_way = require("commands.combat_flight")
local geometry = require("commands.geometry")
local nest_clear = require("commands.nest_clear")
local rule = require("commands.combat_engage_rule")
local refuge = require("commands.combat_refuge")
local stand = require("commands.combat_stand")
local stranded = require("commands.combat_stranded")
local threat = require("commands.combat_threat")
local walks = require("commands.walk")
local way_off = require("commands.combat_aside_way")

local M = {}

M.CLEAR = 4 -- tiles off its sight its course must miss her by before she goes on
M.TURNED = math.cos(math.rad(45)) -- the cosine between two runs of a group that are one course
M.BOUND_TICKS = 2 * attack_book.HOT_TICKS -- her steps aside in a row: two of a wave's hot spans
M.FRESH_TICKS = attack_book.HOT_TICKS -- ticks with none after which the next is the first again

-- The distance of the centre of `group` from which she can still leave its course by its spread and
-- sight: those and its run until her next look, times how much faster it is, and what the two close in
-- on each other by then.
local function starts_at(e, group)
  local her, look = threat.run_speed(e), threat.LOOK_TICKS
  local sight = way_off.sight_round(e, group)
  return (sight + group.speed * look) * group.speed / her + (group.speed + her) * look
end

-- Whether she is in her step aside (her loop's record `rec`).
local function stepping(rec)
  return rec ~= nil and rec.state == "aside"
end

-- Whether another rule of hers answers the group `one` that comes at her (module header).
local function answered(cid, e, one, kit, nums)
  if nest_clear.owns(cid) or stranded.walking(cid) then
    return true
  end
  local at = kit and flight_way.turret_refuge(e, flight_way.STAND)
  return kit ~= nil
    and ((at and refuge.holds_at(cid, e, at, one, kit, nums)) or stand.wins(cid, e, one, kit, nums))
end

-- The knot of `group` she steps aside from now, with its run per tick, or nil.
local function comer(cid, e, rec, group, kit, nums)
  local one = course.coming(cid, e, group.units, stepping(rec) and M.CLEAR or 0)
  if not one or not flight_way.faster(e, one) or rule.killable(e, one, kit, nums) then
    return nil
  end
  local far = u.distance(e.position, one) > starts_at(e, one)
  if (far and not stepping(rec)) or answered(cid, e, one, kit, nums) then
    return nil
  end
  one.run = { x = one.course.x / threat.LOOK_TICKS, y = one.course.y / threat.LOOK_TICKS }
  return one
end

local function key_of(cid)
  return "aside:" .. cid
end

-- Whether her steps aside have not outlasted their bound (module header).
local function in_bound(cid, one)
  return bounded_hold.wait(key_of(cid), {
    state = "aside",
    why = string.format("a group of %d units comes at her", #one.units),
    bound = M.BOUND_TICKS,
    keep = M.FRESH_TICKS,
    keep_past = true,
    fault = { what = "her steps aside held her work", after = "she works on until a unit sees her" },
  }) == "held"
end

-- Whether her walk aside goes on from `one`: under way past her next look (she never stands between two
-- of them), the course it was taken for still the group's, the way still free.
local function under_way(cid, e, rec, one)
  if not (stepping(rec) and walks.is_mine(cid, rec.walk)) then
    return false
  end
  local goal = rec.walk.target
  if u.distance(e.position, goal) <= threat.run_speed(e) * threat.LOOK_TICKS + u.ARRIVE then
    return false
  end
  local ax, ay = geometry.unit(rec.run.x, rec.run.y)
  local bx, by = geometry.unit(one.run.x, one.run.y)
  return ax * bx + ay * by >= M.TURNED and way_off.free(e, goal, one)
end

function M.forget(cid)
  bounded_hold.clear(key_of(cid))
end

function M.run(cid, e, rec, group, kit, nums, enter)
  local one = comer(cid, e, rec, group, kit, nums)
  if not one or not in_bound(cid, one) then
    return false
  end
  if stepping(rec) and game.tick > rec.deadline then
    return "late"
  end
  if under_way(cid, e, rec, one) then
    return true
  end
  local goal = way_off.pick(e, one)
  if not goal then
    return "late"
  end
  local deadline = not stepping(rec) and game.tick + one.pursue_ticks or nil
  rec = enter(cid, e, "aside", deadline, combat_log.about(one), "it comes at her and does not see her yet")
  rec.run, rec.step, rec.target = one.run, nil, nil
  local walk = { target = goal, giveup_enabled = true, moves_at_once = true, no_clearing = true,
    flees = threat.fled_from(one) }
  rec.walk = walks.set(cid, walk, "combat aside")
  return true
end

return M
