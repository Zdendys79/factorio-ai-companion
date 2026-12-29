-- Where a companion goes when the base needs her there (factorio-ai docs/combat.md 3.6; P28: she keeps the
-- base safe). The fight with the units in the base is the group's order (commands/base_defence.lua); here is
-- what brings her home, and what home is.
--
-- Why: until the group wins that fight, each of them alone out there only meets its units one by one; at the
-- base, off the danger and under the turrets that face it, they stand together, arm and build, and the next
-- judge counts them all.
-- What calls her home:
-- - what stands in the base (base_threats.danger), every armed one but her whose work lies at a place of the
--   base with no unit in sight round it (is_quiet): in a small base every building stands in the danger's
--   radius, and nobody could build the turrets the group lacks. The others go under the base's turrets that
--   face it (commands/guard_post.lua), with none its spawn, or where they wait together off it (off_danger);
--   while nobody sees the place hit, a watch off it (lookout); the home goal's deadline is renewed at every
--   look of that walk;
-- - her charting bound home (commands/scout_spiral.lua bound "home", set by the controller while a nest
--   within the base's reach stands; P28), to the spawn itself, and so the controller's call of any member
--   (`/fac_home_call <cid> on|off`: a member named in a clearing's way refusal, src/rl/chart_bound.py recall)
--   and the mod's own recall of a member left out of the base (commands/home_recall.lua).
-- Every call is one record (commands/home_recall.lua: its kind, cause, place and first tick -- one bound from
-- it -- and its callers), each caller ending its own (the controller's off, the danger gone), the home test
-- every call but the controller's (kept, answered, until he ends it). Home is a place, not a fight,
-- and one test for every call (`at_home`, read live): at the goal itself, or off the danger that
-- called her at the base proper (arms_ready.at_base) with a way to the goal -- the spawn, or the point
-- off a danger at the base -- off every seen keep-off (nest_gather.way_back: an outlying building
-- beyond a nest is no home; a goal itself in a keep-off or a camp's danger needs none); home, she is
-- free for her tasks (the clearing's kit first); only a threat makes her fight. The same test, asked of
-- a place, says which work is hers while the call stands (`may_work_at`): the base has parts far from
-- each other, so a walk of hers from one to another is no way out of it (`heads_home`), and a task whose
-- place is no home waits for the call's end or goes to a partner -- started, it would only be called
-- back at the base's edge and start again.
--   goal(cid, e, armed) -- the fight of a companion she is called to (combat_allies.call_of: a member
--                         `armed`), else her home ({x, y, spread, id, deadline, home = true, why}), or nil
--   nears(cid, e)      -- whether the place of the fight she is called to still lies ahead of her (a walk
--                         home always: its end is at_home's)
--   may_wait(cid, e)   -- whether nothing that calls her presses: no companion's fight, no danger at the base
--                         (a way home alone waits while she steps aside from a group: combat_loop)
--   post(e)            -- where one idle at the base waits (commands/guard_post.lua): against the
--                         danger that calls her home, else against the base's last threat; or nil
--   camp_in_base(e)    -- whether a camp sits in the base on `e`'s surface (its spiral holds for it)
--   at_home(cid, e, goal, place) -- whether `place` (nil: where she stands) is home for the home goal
--                         `goal` (above), read live
--   is_home(cid, e, place) -- at_home for her home goal now (the spawn while no call stands)
--   is_home_if_called(cid, e) -- is_home, or where a call home made now would end (a guard's post)
--   heads_home(cid, e, goal) -- whether a walk of her work (in no fight or errand) ends at a home place
--   may_work_at(cid, e, place) -- whether work at `place` (nil: at no place) may be hers now: no call
--                         stands (a clearing's member answers none), or it is home
local u = require("commands.init")
local base_defence = require("commands.base_defence")
local base_threats = require("commands.base_threats")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local allies = require("commands.combat_allies")
local recall = require("commands.home_recall")
local seen_map = require("commands.seen_map")
local arms_ready = require("commands.arms_ready")
local gathering = require("commands.nest_gather")
local guard_post = require("commands.guard_post")
local ground = require("commands.combat_flight_ground")
local nest_clear = require("commands.nest_clear")
local walks = require("commands.walk")

local M = {}

-- The base's spawn, or -- inside the `danger` -- the point past its edge toward where all it calls home meet
-- (base_defence.refuge; nil: toward her body `e`): each at her own side of it, they would meet its units
-- alone.
local function off_danger(e, danger, spawn)
  if u.distance(danger, spawn) > danger.radius + u.ARRIVE then
    return spawn
  end
  local meeting = base_defence.refuge(e.surface, danger) or e.position
  return u.toward(danger, meeting, danger.radius + u.ARRIVE)
end

-- Whether her charting is bound home (scout_spiral's bound "home": a nest within the base's
-- reach stands -- she guards the base).
local function charting_home(cid)
  local s = storage.scout_spiral and storage.scout_spiral[cid]
  return s ~= nil and s.on and s.bound == "home"
end

-- Why the base calls her home: the danger there `danger`, her charting bound home; or nil.
local function base_cause(cid, danger)
  if danger then
    return danger.id:find("^camp:") and "a camp in the base" or "a wave at the base"
  end
  return charting_home(cid) and "her charting bound home" or nil
end

-- Why she is called home (module header), or nil: the base's own call made or ended with its cause
-- (base_cause), then the one call's cause.
local WORDS = { recall = "recalled: %s", controller = "%s", guard = "%s" }
local function home_why(cid, e, danger)
  local own = base_cause(cid, danger)
  if own then
    recall.book(cid, own, "guard", e.position)
  else
    recall.clear(cid, "guard")
  end
  local kind = recall.kind(cid)
  return kind and string.format(WORDS[kind] or "%s", recall.why(cid)) or nil
end

-- The ticks the run of `e` to `place` may take.
local function walk_ticks(e, place)
  return math.ceil(threat.WALK_SLACK * u.distance(e.position, place) / threat.run_speed(e))
end

-- Where they come to see what hits the base at the place `danger` none of them sees: a watch off it, on the
-- side of the `spawn`.
local function lookout(danger, spawn)
  local off = threat.WATCH - u.ARRIVE
  return u.distance(danger, spawn) > off and u.toward(danger, spawn, off) or spawn
end

-- The home goal of her body `e` called home for `why`, off the danger at the base `danger` (nil: none).
local function home_goal(e, danger, why)
  local base = e.force.get_spawn_position(e.surface)
  danger = danger or { x = base.x, y = base.y, radius = 0, id = "call:home" }
  local place = base
  if danger.unseen then
    place = lookout(danger, base)
  elseif danger.radius > 0 then
    place = guard_post.at(e, danger) or off_danger(e, danger, base)
  end
  return {
    id = danger.id,
    post = place.turret, -- (none: the spawn, or a point off the danger, which moves as its area grows)
    x = place.x,
    y = place.y,
    spread = 0,
    deadline = game.tick + walk_ticks(e, place) + 2 * threat.LOOK_TICKS,
    home = true,
    why = why,
    looks = danger.unseen, -- (nowhere else is she home: nobody sees what hits the base)
    avoid = not danger.unseen and danger.radius > 0 and danger or nil,
  }
end

-- Whether `place` lies at the base with no unit in sight round it: work there goes on while `danger` stands,
-- but not while nobody sees what hits the base.
local function is_quiet(e, danger, place)
  return not danger.unseen and arms_ready.at_base(e, place)
    and #seen_map.seen_units(e.surface, place, threat.SIGHT) == 0
end

-- What stands in the base (base_threats.danger) and calls her body `e`, or nil: nothing calls one with no
-- loaded gun -- at work she makes one --, nor one from work at `place` (nil: none) while that is quiet.
local function danger_for(e, place)
  local danger = base_threats.danger(e.surface)
  local calls = danger and arms.armed(e) and not (place and is_quiet(e, danger, place))
  return calls and danger or nil
end

-- Where her work of now is -- the end of its walk, else where she takes her step --, or nil: none, or a
-- fight or an errand holds her.
local function work_place(cid, e)
  if storage.combat_loop and storage.combat_loop[cid] then
    return nil
  end
  local walk = walks.get(cid)
  if walk then
    return walks.last(walk).target -- (none: she follows a player)
  end
  return storage.active_step and storage.active_step[cid] and e.position or nil
end

-- The home goal of the call that stands for her now -- asked of work at `place` (nil: of none) --, or nil:
-- her combat loop's own answer (goal), asked between its looks -- no call made or ended by the question. None
-- is walked home while a clearing owns her (combat_errand.run) or the map is peaceful (combat_loop.tick).
local function called_to(cid, e, place)
  if nest_clear.owns(cid) or e.surface.peaceful_mode then
    return nil
  end
  local danger = danger_for(e, place)
  return (recall.stands(cid) or base_cause(cid, danger)) and home_goal(e, danger) or nil
end

function M.goal(cid, e, armed)
  local fight = armed and allies.call_of(cid)
  if fight then
    return fight
  end
  local danger = danger_for(e, work_place(cid, e))
  local why = home_why(cid, e, danger)
  return why and home_goal(e, danger, why) or nil
end

function M.may_wait(cid, e)
  return not allies.call_of(cid) and danger_for(e, work_place(cid, e)) == nil
end

function M.nears(cid, e)
  local fight = allies.call_of(cid)
  return not fight or u.distance(e.position, fight) > fight.spread + u.ARRIVE
end

function M.post(e)
  local threat_now = base_threats.danger(e.surface) or guard_post.last_threat(e)
  return threat_now and guard_post.at(e, threat_now)
end

function M.camp_in_base(e)
  return #base_threats.camps(e.surface) > 0
end

function M.at_home(cid, e, goal, place)
  if not (goal and goal.home) then
    return false
  end
  place = place or e.position
  if goal.looks or u.distance(place, goal) <= u.ARRIVE then
    return u.distance(place, goal) <= u.ARRIVE
  end
  local off = not goal.avoid or u.distance(place, goal.avoid) > goal.avoid.radius
  local barred = ground.keep_off(e, goal) ~= nil -- (the goal in a keep-off: no way to it is clear)
  return off and arms_ready.at_base(e, place) and (barred or gathering.way_back(cid, e, place, goal))
end

function M.is_home(cid, e, place)
  local base = e.force.get_spawn_position(e.surface)
  return M.at_home(cid, e, called_to(cid, e, place) or { home = true, x = base.x, y = base.y }, place)
end

function M.is_home_if_called(cid, e)
  return M.is_home(cid, e) or M.at_home(cid, e, home_goal(e, danger_for(e)))
end

function M.heads_home(cid, e, goal)
  local to = walks.get(cid) and work_place(cid, e)
  return to ~= nil and M.at_home(cid, e, goal, to)
end

function M.may_work_at(cid, e, place)
  local goal = place and called_to(cid, e, place)
  return not goal or M.at_home(cid, e, goal, place)
end

commands.add_command("fac_home_call", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    local cid = tonumber(w[1])
    local known = cid and storage.companions and storage.companions[cid]
    if not (known and (w[2] == "on" or w[2] == "off")) then
      u.error_response("usage: /fac_home_call <cid> on|off")
      return
    end
    if w[2] == "on" then
      local body = u.body(cid)
      recall.book(cid, "the controller's call", "controller", body and body.position)
    else
      recall.clear(cid, "controller")
    end
    u.json_response({ cid = cid, called = recall.called_by(cid, "controller") })
  end)
end)

return M
