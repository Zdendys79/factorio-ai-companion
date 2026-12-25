-- A guard's defence of the base (factorio-ai docs/combat.md 3.6 "Seline answers an attack"; P28:
-- she keeps the base safe). An attack hitting the base pulls an armed guard out of a fight's calm
-- back to it -- the combat loop's "defend" state, her spiral and her clearing held --, a member no
-- guard from her work when she beats it beside the gun turrets she carries: which attack, whether she
-- may and until when is commands/combat_answer.lua's. Once its units are in her sight the loop's engage
-- rule decides on the group itself, and a flight from it leaves that attack to the turrets (`refuse`).
-- A camp sits in the base when its danger holds a building of ours that is no turret, wall, gate or
-- chest (base_map.ours_at: a turret left at a nest is no base): its fight is an attack, the group's and
-- never one companion's (P28; commands/nest_clear.lua, ordered by src/rl/clearing.py). Until that order,
-- or while a wave at the base she does not answer (beyond her gun, refused, past her
-- answer's deadline; of several the one nearest the spawn) hits it, she is called home -- her spiral held,
-- she walks to the base -- under the base's turrets that face the danger (commands/guard_post.lua), with
-- none its spawn, or the nearest point off the danger (off_danger) -- until the camp is
-- cleared with her or gone and the wave rests; the
-- home goal's deadline is renewed at every look of that walk. Her charting bound home
-- (commands/scout_spiral.lua bound "home", set by the controller while a nest within the base's reach
-- stands; P28) calls her home the same way, to
-- the spawn itself, and so does the controller's call of any member, guard or not (`/fac_home_call
-- <cid> on|off`: a member named in a clearing's way refusal, src/rl/chart_bound.py recall) and the
-- mod's own recall of a member left out of the base (commands/home_recall.lua) -- a member no guard,
-- or a guard with no rounds, answers no attack, only the call. Every call is one record
-- (commands/home_recall.lua: its kind, cause, place and first tick -- one bound from it -- and its
-- callers), each caller ending its own (the controller's off, a guard's danger gone), the home test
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
--   goal(cid, e, nums, guard) -- the fight of a companion she is called to (combat_allies.call_of:
--                         any member armed, guard or not), else the attack a guard -- or a
--                         member beside her carried turrets -- answers now
--                         ({x, y, spread, id, deadline}),
--                         else her home ({..., home = true, why}: a camp in the base, a wave she
--                         does not answer, her charting bound home, the controller's call or a
--                         recall), or nil
--   helps(cid)         -- whether a fight brings her from any work: a companion's call to hers
--                         (combat_allies.call_of), or an attack she beats beside the turrets she
--                         carries
--   nears(cid, e, nums, guard) -- whether the place of the goal she walks to, of any kind, still
--                         lies ahead of her (a walk home always: its end is at_home's)
--   post(e)            -- where a guard idle at the base waits (commands/guard_post.lua): against the
--                         danger that calls her home, else against the base's last threat; or nil
--   camp_in_base(e)    -- whether a camp sits in the base on `e`'s surface (its spiral holds for it)
--   at_home(cid, e, goal, place) -- whether `place` (nil: where she stands) is home for the home goal
--                         `goal` (above), read live
--   is_home(cid, e, place) -- at_home for her home goal now (the spawn while no call stands)
--   is_home_if_called(cid, e) -- is_home, or where a call home made now would end (a guard's post)
--   heads_home(cid, e, goal) -- whether a walk of her work (in no fight or errand) ends at a home place
--   may_work_at(cid, e, place) -- whether work at `place` (nil: at no place) may be hers now: no call
--                         stands (a clearing's member answers none), or it is home
--   refuse(cid, id)    -- attack `id` not answered again by her; any other goal's id (home, a
--                         companion's call) is no attack: her answer to one stays as it is
--   fled(cid, was)     -- her flight out of her loop's record `was`: the goal she walked to refused
--   answered(cid, wave) -- her goal reached with nothing left there: a call released, an attack refused
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local base_map = require("commands.base_map")
local answer = require("commands.combat_answer")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local roam_book = require("commands.roam_book")
local allies = require("commands.combat_allies")
local recall = require("commands.home_recall")
local arms_ready = require("commands.arms_ready")
local gathering = require("commands.nest_gather")
local guard_post = require("commands.guard_post")
local ground = require("commands.combat_flight_ground")
local nest_clear = require("commands.nest_clear")
local guards = require("commands.combat_guards")
local walks = require("commands.walk")

local M = {}

-- The camps on `surface` that sit in the base (module header).
local function base_camps(surface)
  local inside = {}
  for _, camp in ipairs(roam_book.camps(surface.index)) do
    if base_map.ours_at(surface, camp, camp.radius) then
      inside[#inside + 1] = camp
    end
  end
  return inside
end

-- The danger that calls her home ({x, y, radius, id}): a camp in the base, else the
-- area `wave` of the attack she does not answer (attack_book.wave_at: its spread and her watch round
-- its centre); nil when neither is.
local function home_danger(surface, wave)
  local camp = base_camps(surface)[1]
  if camp then
    -- (the camp's record id: kept while its group drifts, its place is no identity)
    return { x = camp.x, y = camp.y, radius = camp.radius, id = string.format("camp:%d", camp.id) }
  end
  if not wave then
    return nil
  end
  return {
    x = wave.x,
    y = wave.y,
    radius = wave.spread + threat.WATCH,
    id = string.format("wave:%d", wave.wave),
  }
end

-- The base's spawn, or -- inside the danger -- the nearest point past its edge on the line from
-- its centre through the spawn (through her when the two are one).
local function off_danger(camp, spawn, her)
  local away = u.distance(camp, spawn) > 0 and spawn or her
  local d = u.distance(camp, away)
  if u.distance(camp, spawn) > camp.radius + u.ARRIVE or d == 0 then
    return spawn
  end
  local k = (camp.radius + u.ARRIVE) / d
  return { x = camp.x + (away.x - camp.x) * k, y = camp.y + (away.y - camp.y) * k }
end

-- The danger at the base for her body `e` (home_danger); a wave she does not answer only for an armed
-- guard (`on_guard`) -- of several the one nearest the spawn, whichever was hit last: one goal at
-- every look.
local function danger_at_base(e, on_guard)
  local base = e.force.get_spawn_position(e.surface)
  local wave = on_guard and attack_book.wave_at(e.surface.index, base, math.huge) or nil
  return home_danger(e.surface, wave)
end

-- Whether her charting is bound home (scout_spiral's bound "home": a nest within the base's
-- reach stands -- she guards the base).
local function charting_home(cid)
  local s = storage.scout_spiral and storage.scout_spiral[cid]
  return s ~= nil and s.on and s.bound == "home"
end

-- Why her guard's own duty calls her home: the danger at the base `danger`, her charting bound home; or nil.
local function guard_cause(cid, danger)
  if danger then
    return danger.id:find("^camp:") and "a camp in the base" or "a wave she does not answer"
  end
  return charting_home(cid) and "her charting bound home" or nil
end

-- Why she is called home (module header), or nil: her guard's own call made or ended with its cause
-- (guard_cause), then the one call's cause.
local WORDS = { recall = "recalled: %s", controller = "%s", guard = "%s" }
local function home_why(cid, e, danger)
  local own = guard_cause(cid, danger)
  if own then
    recall.book(cid, own, "guard", e.position)
  else
    recall.clear(cid, "guard")
  end
  local kind = recall.kind(cid)
  return kind and string.format(WORDS[kind] or "%s", recall.why(cid)) or nil
end

-- The home goal of her body `e` called home for `why`, off the danger at the base `danger` (nil: none).
local function home_goal(e, danger, why)
  local base = e.force.get_spawn_position(e.surface)
  danger = danger or { x = base.x, y = base.y, radius = 0, id = "call:home" }
  local place = base
  if danger.radius > 0 then
    place = guard_post.at(e, danger) or off_danger(danger, base, e.position)
  end
  return {
    id = danger.id,
    post = place.turret, -- (none: the spawn, or a point off the danger, which moves as its area grows)
    x = place.x,
    y = place.y,
    spread = 0,
    deadline = game.tick + answer.walk_ticks(e, place) + 2 * threat.LOOK_TICKS,
    home = true,
    why = why,
    avoid = danger.radius > 0 and danger or nil,
  }
end

-- Her home goal while a camp sits in the base, a wave she does not answer is at it (asked
-- for an armed guard, `on_guard`), her charting is bound home, the controller calls her or she is
-- recalled (module header), or nil.
local function home(cid, e, on_guard)
  local danger = danger_at_base(e, on_guard)
  local why = home_why(cid, e, danger)
  return why and home_goal(e, danger, why) or nil
end

-- Whether she guards the base, armed.
local function guards_base(cid, e)
  local c = storage.companions and storage.companions[cid]
  return c ~= nil and guards.guards(c) and arms.armed(e) ~= nil
end

-- The home goal of the call that stands for her now, or nil: her combat loop's own answer (home), asked
-- between its looks -- no call made or ended by the question. None is walked home while a clearing owns
-- her (combat_errand.run) or the map is peaceful (combat_loop.tick).
local function called_to(cid, e)
  if nest_clear.owns(cid) or e.surface.peaceful_mode then
    return nil
  end
  local guard, stands = guards_base(cid, e), recall.stands(cid)
  local danger = (guard or stands) and danger_at_base(e, guard) or nil
  if stands or (guard and guard_cause(cid, danger)) then
    return home_goal(e, danger)
  end
  return nil
end

-- The place ({x, y, spread}) of the fight an armed member goes to: the companion's she was called to
-- (any member's, guard or not), else the attack she answers; or nil.
local function fight_of(cid, e, nums, guard)
  local called = allies.call_of(cid)
  local attack = not called and answer.of(cid, e, nums, guard)
  return called or (attack and attack_book.area(attack)) or nil
end

-- Whether a fight brings companion `cid`, no guard, from any work, as the controller's home call
-- does (module header).
function M.helps(cid)
  local e = u.body(cid)
  local nums = e and select(2, arms.armed(e))
  if not nums then
    return false
  end
  return fight_of(cid, e, nums, false) ~= nil
end

function M.goal(cid, e, nums, guard)
  local fight = nums and (allies.call_of(cid) or answer.goal(cid, e, nums, guard))
  if fight then
    return fight
  end
  local on_guard = guard and nums ~= nil
  if not (on_guard or recall.stands(cid)) then
    return nil -- (a member no guard, or a guard with no rounds: only a call or a recall brings her home)
  end
  return home(cid, e, on_guard)
end

function M.nears(cid, e, nums, guard)
  local fight = nums and fight_of(cid, e, nums, guard)
  return not fight or u.distance(e.position, fight) > fight.spread + u.ARRIVE
end

function M.post(e)
  local threat_now = danger_at_base(e, true) or guard_post.last_threat(e)
  return threat_now and guard_post.at(e, threat_now)
end

function M.camp_in_base(e)
  return #base_camps(e.surface) > 0
end

function M.at_home(cid, e, goal, place)
  if not (goal and goal.home) then
    return false
  end
  place = place or e.position
  if u.distance(place, goal) <= u.ARRIVE then
    return true
  end
  local off = not goal.avoid or u.distance(place, goal.avoid) > goal.avoid.radius
  local barred = ground.keep_off(e, goal) ~= nil -- (the goal in a keep-off: no way to it is clear)
  return off and arms_ready.at_base(e, place) and (barred or gathering.way_back(cid, e, place, goal))
end

function M.is_home(cid, e, place)
  local base = e.force.get_spawn_position(e.surface)
  return M.at_home(cid, e, called_to(cid, e) or { home = true, x = base.x, y = base.y }, place)
end

function M.is_home_if_called(cid, e)
  return M.is_home(cid, e) or M.at_home(cid, e, home_goal(e, danger_at_base(e, guards_base(cid, e))))
end

function M.heads_home(cid, e, goal)
  local walk = walks.get(cid)
  if not walk or (storage.combat_loop and storage.combat_loop[cid]) then
    return false
  end
  local to = walks.last(walk).target -- (none: she follows a player)
  return to ~= nil and M.at_home(cid, e, goal, to)
end

function M.may_work_at(cid, e, place)
  local goal = place and called_to(cid, e)
  return not goal or M.at_home(cid, e, goal, place)
end

function M.refuse(cid, id)
  if type(id) == "number" then -- (a home goal's or a companion's call's: no attack)
    answer.refuse(cid, id)
  end
end

function M.fled(cid, was)
  if was and was.state == "defend" then
    M.refuse(cid, was.wave)
  end
end

-- Her goal `wave` reached with nothing left to answer there: a companion's call released (the
-- attack she refused stays refused), an attack refused.
function M.answered(cid, wave)
  if wave.help then
    allies.release(cid)
    return
  end
  M.refuse(cid, wave.id)
end

commands.add_command("fac_home_call", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    local cid = tonumber(w[1])
    local known = cid and storage.companions and storage.companions[cid]
    if not (known and (w[2] == "on" or w[2] == "off")) then
      u.json_response({ error = "usage: /fac_home_call <cid> on|off" })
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
