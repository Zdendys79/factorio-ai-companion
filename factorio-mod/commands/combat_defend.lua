-- A guard's defence of the base (factorio-ai docs/combat.md 3.6 "Seline answers an attack"; P28:
-- she keeps the base safe). An attack hitting the base pulls an armed guard out of a fight's calm
-- back to it -- the combat loop's "defend" state, her spiral and her clearing held --, a member no
-- guard from her work when she beats it beside the gun turrets she carries: which attack, whether she
-- may and until when is commands/combat_answer.lua's. Once its units are in her sight the loop's engage
-- rule decides on the group itself, and a flight from it leaves that attack to the turrets (`refuse`).
-- A camp sits in the base when its danger holds a building of ours that is no turret, wall, gate or
-- chest (base_map.ours_at: a turret left at a nest is no base). One of these, or a camp that holds or
-- refused a companion's step (roam_book.camps' holds_work: P28, a camp in the base's way goes first,
-- from the first step it holds), that a companion beats by the engage rule
-- (combat_engage_rule.killable, on the units her look will count: roam_book.met_on) is a fight, not
-- a home call: the nearest armed companion who does and can start now -- guard or not; idle, on a walk
-- home or in a fight at that camp already; in no clearing, no other caller's trip home, no answer to
-- an attack or a call -- goes to its place and kills it, from any work and with no order, hers until
-- her try ends, whoever comes nearer meanwhile; there with
-- nothing left it is booked cleared; past her answer's deadline, with no way to it, or once she fled
-- from units in that try, she leaves it for a wait (combat_camp_try) and
-- the next nearest goes; a try that is no longer hers ends with its deadline (sweep). A few units
-- left of a wave never shut the base's ground off until a turret group stands -- nor while another
-- wave, too strong for her, hits elsewhere: a camp that holds a step waits for none off her way.
-- A camp no one beats, or a wave at the base she does not answer (beyond her gun, refused, past her
-- answer's deadline; of several the one nearest the spawn), calls her home -- her spiral held, she
-- walks to the base -- under the base's turrets that face the danger (commands/guard_post.lua), with
-- none its spawn, or the nearest point off the danger (off_danger) -- until the camp is
-- cleared with her (P28: they clear together, commands/nest_clear.lua) or gone and the wave rests; the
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
--                         ({x, y, spread, id, deadline}), else the camp in the base that is hers
--                         to kill (the same, camp = its record's id),
--                         else her home ({..., home = true, why}: a camp no one beats, a wave she
--                         does not answer, her charting bound home, the controller's call or a
--                         recall), or nil
--   helps(cid)         -- whether a fight brings her from any work: a companion's call to hers
--                         (combat_allies.call_of), an attack she beats beside the turrets she
--                         carries, or a camp in the base that is hers to kill
--   nears_camp(cid, e, nums, guard) -- whether that camp is her goal now (no call, no attack she
--                         answers) and she is still on her way to it: a fight with units she kills
--                         starts only in her reach until she is there (combat_loop)
--   nears(cid, e, nums, guard) -- whether the place of the goal she walks to, of any kind, still
--                         lies ahead of her (a walk home always: its end is at_home's)
--   post(e)            -- where a guard idle at the base waits (commands/guard_post.lua): against the
--                         danger that calls her home, else against the base's last threat; or nil
--   camp_in_base(e)    -- whether a camp sits in the base on `e`'s surface (its spiral holds for it)
--   at_home(cid, e, goal, place) -- whether `place` (nil: where she stands) is home for the home goal
--                         `goal` (above), read live
--   is_home(cid, e)    -- at_home for her home goal now (the spawn while no call stands)
--   heads_home(cid, e, goal) -- whether a walk of her work (in no fight or errand) ends at a home place
--   may_work_at(cid, e, place) -- whether work at `place` (nil: at no place) may be hers now: no call
--                         stands (a clearing's member answers none), or it is home
--   refuse(cid, id, why) -- attack `id` not answered again by her; a camp's fight left for a wait
--                         (told with `why`); any other goal's id (home, a companion's call) is no
--                         attack: her answer to one stays as it is
--   fled(cid, was, group) -- her flight from `group` out of her loop's record `was`: the goal she
--                         walked to refused, a try at a camp too when units drove her off
--   sweep()            -- once a look: each try at a camp past its deadline, or whose camp turned out
--                         larger than she beats, left for a wait, one that is no longer hers dropped (in
--                         a fight kept until that fight or its deadline)
--   goes_for(surface, rec) -- whether the camp of the record `rec` (roam_book) is being cleared: by an
--                         order, or by a companion who beats it and goes for it or can start now; the
--                         step it holds waits for that fight
--   answered(cid, wave) -- her goal reached with nothing left there: a call released, a camp booked
--                         cleared (one with units left refused), an attack refused
-- Her try at a camp and the wait after one that failed are commands/combat_camp_try.lua's: that camp is
-- hers, before any other, while the try stands (goer, camp_of).
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local base_map = require("commands.base_map")
local safety = require("commands.nest_safety")
local answer = require("commands.combat_answer")
local camp_try = require("commands.combat_camp_try")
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
local rule = require("commands.combat_engage_rule")
local rest = require("commands.combat_rest")
local guards = require("commands.combat_guards")
local walks = require("commands.walk")

local M = {}

local CAMP_FIGHT = "camp-fight:%d" -- (her fight goal's id of a camp's: "camp:" is a home danger's)

-- The camp's id in the goal id `id` of a camp's fight; nil for any other goal's.
local function camp_named(id)
  return type(id) == "string" and tonumber(id:match("^camp%-fight:(%d+)")) or nil
end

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

-- The camps on `surface` a companion goes for (module header): in the base, or holding a step.
local function due_camps(surface)
  local due = base_camps(surface)
  local inside = {}
  for _, camp in ipairs(due) do
    inside[camp.id] = true
  end
  for _, camp in ipairs(roam_book.camps(surface.index)) do
    if camp.holds_work and not inside[camp.id] then
      due[#due + 1] = camp
    end
  end
  return due
end

-- The units member `m` meets on her way to `camp` and at it, as a read group the engage rule judges.
local function group_at(m, camp)
  local group = { units = {}, worms = {}, rounds = 0, dps = 0 }
  for name, count in pairs((roam_book.met_on(m.e.surface.index, m.e.position, camp))) do
    local row = m.nums.by_name[name] or {}
    group.immune = group.immune or not row.rounds
    group.rounds = group.rounds + count * (row.rounds or 0)
    group.dps = group.dps + count * (row.dps or 0)
    for _ = 1, count do
      group.units[#group.units + 1] = { row = row }
    end
  end
  return group
end

-- Whether her combat loop lets companion `cid` (body `e`) start for `camp` now: idle or stepping out of
-- a group's way, on a walk home or to a camp, or in a fight within its danger or on her try at it
-- already; never in a flight, a heal, a fight elsewhere, or on her way to an attack (its id a number) or
-- to a companion's fight.
local function loop_allows(cid, e, camp)
  local fight = storage.combat_loop and storage.combat_loop[cid]
  if not fight or fight.state == "aside" then
    return not rest.under_way(fight)
  elseif fight.state == "defend" then
    return type(fight.wave) == "string" and not fight.wave:find("^help:")
  end
  return fight.state == "engage"
    and (camp_try.at(cid, camp.id) or u.distance(e.position, camp) <= camp.radius)
end

-- Whether member `m` can start for `camp` now: armed, free in her loop, in no clearing and no wait
-- after a try at it that failed, and called home by no one but her own guard's duty (a recalled member
-- comes home).
local function free_to_go(m, camp)
  local called = recall.called_by(m.cid, "controller") or recall.called_by(m.cid, "recall")
  local recalled = recall.away(m.cid) and (called or not recall.stands(m.cid)) -- (no call: stranded)
  return m.kit ~= nil
    and loop_allows(m.cid, m.e, camp)
    and not nest_clear.owns(m.cid)
    and not camp_try.waits(m.cid, camp.id)
    and not recalled
end

-- The ticks member `m` may take to kill `camp`, or nil when it is no fight of hers: she does not beat
-- it, a seen nest's reach covers it (a clearing's, from its backline), or a wave too strong for her
-- is at the base -- for a camp that holds a step only one on her way to it.
local function ticks_to_kill(m, camp)
  if ground.nest_danger(m.e, camp) or answer.too_strong(m.e, m.nums, camp.holds_work and camp or nil) then
    return nil
  end
  local group = group_at(m, camp)
  local kills, seconds = rule.killable(m.e, group, m.kit, m.nums)
  return kills and #group.units > 0 and rule.engage_ticks(m.e, group, m.nums, seconds) or nil
end

-- The companion who goes for `camp` on `surface` (module header) and the ticks its fight may take, or
-- nil: no one beats it. The one whose try at it is under way comes before any nearer one: the two
-- would take it from each other at every look.
local function goer(surface, camp)
  local best, ticks, nearest = nil, nil, math.huge
  for _, m in ipairs(safety.members()) do
    local distance = camp_try.at(m.cid, camp.id) and -1 or u.distance(m.e.position, camp)
    local able = m.e.surface == surface and distance < nearest and free_to_go(m, camp)
    local own = able and ticks_to_kill(m, camp)
    if own then
      best, ticks, nearest = m, own, distance
    end
  end
  return best, ticks
end

function M.goes_for(surface, rec)
  local camp = roam_book.camp_of(roam_book.id_of(rec))
  if not camp then
    return false -- (a group on its way or fled from is no camp: nobody goes to clear it)
  end
  camp.holds_work = camp.holds_work or true -- (it holds the step asked for)
  return rec.fought == true or goer(surface, camp) ~= nil
end

-- The camp companion `cid` goes for (due_camps) -- the one her try is under way at before any other
-- --, and the ticks its fight may take; or nil.
local function camp_of(cid, surface)
  local found, needs
  for _, camp in ipairs(due_camps(surface)) do
    local m, ticks = goer(surface, camp)
    if m and m.cid == cid and (not found or camp_try.at(cid, camp.id)) then
      found, needs = camp, ticks
    end
  end
  return found, needs
end

-- Her fight with the camp that is hers to kill (camp_of), as a goal; nil with none, or with that
-- answer over (reached; past its deadline: sweep). Her guard's call home ends with it.
local function camp_goal(cid, e)
  local camp, ticks = camp_of(cid, e.surface)
  if not camp then
    return nil
  end
  local goal = { x = camp.x, y = camp.y, spread = 0, camp = camp.id }
  -- (its place in the id: its units moved, a new way to it)
  goal.id = string.format(CAMP_FIGHT .. "@%.0f,%.0f", camp.id, camp.x, camp.y)
  goal.deadline = camp_try.begin(cid, camp, game.tick + ticks + answer.walk_ticks(e, camp))
  if gathering.reached(cid, e, camp) then
    M.answered(cid, goal)
    return nil
  end
  recall.clear(cid, "guard")
  return goal
end

-- The danger that calls her home ({x, y, radius, id}): a camp in the base no one goes for, else the
-- area `wave` of the attack she does not answer (attack_book.wave_at: its spread and her watch round
-- its centre); nil when neither is.
local function home_danger(surface, wave)
  for _, camp in ipairs(base_camps(surface)) do
    if not goer(surface, camp) then
      -- (the camp's record id: kept while its group drifts, its place is no identity)
      return { x = camp.x, y = camp.y, radius = camp.radius, id = string.format("camp:%d", camp.id) }
    end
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

-- Her home goal while a camp no one beats sits in the base, a wave she does not answer is at it (asked
-- for an armed guard, `on_guard`), her charting is bound home, the controller calls her or she is
-- recalled (module header), or nil.
local function home(cid, e, on_guard)
  local danger = danger_at_base(e, on_guard)
  local why = home_why(cid, e, danger)
  return why and home_goal(e, danger, why) or nil
end

-- The home goal of the call that stands for her now, or nil: her combat loop's own answer (home), asked
-- between its looks -- no call made or ended by the question. None is walked home while a clearing owns
-- her (combat_errand.run) or the map is peaceful (combat_loop.tick).
local function called_to(cid, e)
  if nest_clear.owns(cid) or e.surface.peaceful_mode then
    return nil
  end
  local c = storage.companions and storage.companions[cid]
  local on_guard = c ~= nil and guards.guards(c) and arms.armed(e) ~= nil
  local stands = recall.stands(cid)
  local danger = (on_guard or stands) and danger_at_base(e, on_guard) or nil
  if stands or (on_guard and guard_cause(cid, danger)) then
    return home_goal(e, danger)
  end
  return nil
end

-- The place ({x, y, spread}) of the fight an armed member goes to before any camp's: the companion's
-- she was called to (any member's, guard or not), else the attack she answers; or nil.
local function first_fight(cid, e, nums, guard)
  local called = allies.call_of(cid)
  local attack = not called and answer.of(cid, e, nums, guard)
  return called or (attack and attack_book.area(attack)) or nil
end

-- The attack she answers as her goal; it comes before a camp: one gone for after it is a new try.
local function attack_goal(cid, e, nums, guard)
  local goal = answer.goal(cid, e, nums, guard)
  if goal then
    camp_try.drop(cid)
  end
  return goal
end

-- Whether a fight brings companion `cid`, no guard, from any work, as the controller's home call
-- does (module header).
function M.helps(cid)
  local c = storage.companions and storage.companions[cid]
  local nums = c and select(2, arms.armed(c.entity))
  if not nums then
    return false
  end
  return first_fight(cid, c.entity, nums, false) ~= nil or camp_of(cid, c.entity.surface) ~= nil
end

function M.goal(cid, e, nums, guard)
  local fight = nums
    and (allies.call_of(cid) or attack_goal(cid, e, nums, guard) or camp_goal(cid, e))
  if fight then
    return fight
  end
  local on_guard = guard and nums ~= nil
  if not (on_guard or recall.stands(cid)) then
    return nil -- (a member no guard, or a guard with no rounds: only a call or a recall brings her home)
  end
  return home(cid, e, on_guard)
end

function M.nears_camp(cid, e, nums, guard)
  if first_fight(cid, e, nums, guard) then
    return false
  end
  local camp = camp_of(cid, e.surface)
  return camp ~= nil and not gathering.reached(cid, e, camp)
end

function M.nears(cid, e, nums, guard)
  local fight = nums and first_fight(cid, e, nums, guard)
  if fight then
    return u.distance(e.position, fight) > fight.spread + u.ARRIVE
  end
  local camp = nums and camp_of(cid, e.surface)
  return not (camp and gathering.reached(cid, e, camp))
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

function M.is_home(cid, e)
  local base = e.force.get_spawn_position(e.surface)
  return M.at_home(cid, e, called_to(cid, e) or { home = true, x = base.x, y = base.y })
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

function M.refuse(cid, id, why)
  local camp = camp_named(id)
  if camp then
    camp_try.leave(cid, camp, why)
    return
  end
  if type(id) ~= "number" then
    return -- (a home goal's or a companion's call's: no attack)
  end
  answer.refuse(cid, id)
end

function M.fled(cid, was, group)
  if was and was.state == "defend" then
    M.refuse(cid, was.wave, "she fled")
    return
  end
  local camp = camp_try.of(cid)
  if camp and #(group.units or {}) > 0 then
    camp_try.leave(cid, camp, "she fled")
  end
end

-- Whether companion `cid`'s try at the camp `camp` (its id) stands: in a fight, or the camp still hers.
local function try_stands(cid, camp)
  local fight = storage.combat_loop and storage.combat_loop[cid]
  if fight and fight.state == "engage" then
    return true
  end
  local c = storage.companions and storage.companions[cid]
  if not (c and c.entity and c.entity.valid) then
    return false
  end
  local hers = camp_of(cid, c.entity.surface)
  return hers ~= nil and hers.id == camp
end

function M.sweep()
  camp_try.sweep(try_stands)
end

-- Her goal `wave` reached with nothing left to answer there: a companion's call released (the
-- attack she refused stays refused), a camp with no unit left booked cleared, an attack refused.
function M.answered(cid, wave)
  if wave.help then
    allies.release(cid)
    return
  end
  local surface = wave.camp and storage.companions[cid].entity.surface
  if surface and roam_book.cleared(surface, { id = wave.camp }) then
    return
  end
  M.refuse(cid, wave.id, "units of it left, none at its place")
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
      recall.book(cid, "the controller's call", "controller", known.entity and known.entity.position)
    else
      recall.clear(cid, "controller")
    end
    u.json_response({ cid = cid, called = recall.called_by(cid, "controller") })
  end)
end)

return M
