-- A guard's defence of the base (factorio-ai docs/combat.md 3.6 "Seline answers an attack"; P28:
-- she keeps the base safe). An attack hitting the base (commands/attack_book.lua hot) pulls an
-- armed guard out of a fight's calm back to it -- the combat loop's "defend" state, her spiral
-- and her clearing held -- when every attacker kind is one she kills by the engage rule
-- (nest_safety.too_strong) and her rounds cover the units standing at it now (rounds_for: no
-- defend runs her out of ammo); once its units are in her sight the loop's engage rule decides on the
-- group itself, and a flight from it leaves that attack to the turrets (`refuse`). An attacker
-- the game did not name (attack_book's "unknown") is judged by the engage rule once in her sight.
-- Her answer is bounded: the attack's last hit + its hot span + WALK_SLACK x her run, set when
-- she first answers it; past it the attack is refused.
-- A camp sits in the base when its danger holds a building of ours that is no turret, wall or gate
-- (base_map.ours_at: a turret left at a nest is no base). One a companion beats by the engage rule
-- (combat_engage_rule.killable, on the units her look will count: roam_book.met_on) is a fight, not
-- a home call: the nearest armed companion who does and can start now -- guard or not; idle, on a walk
-- home or in a fight at that camp already; in no clearing, no other caller's trip home, no answer to
-- an attack or a call -- goes to its place and kills it, from any work and with no order; there with
-- nothing left it is booked cleared; past her answer's deadline, with no way to it, or once she fled
-- from units in that try, she leaves it for a wait (CAMP_RETRY, the one retry rule: a camp's own) and
-- the next nearest goes; a try that is no longer hers ends with its deadline (sweep). A few units
-- left of a wave never shut the base's ground off until a turret group stands.
-- A camp no one beats, or a wave at the base she does not answer (beyond her gun, refused, past her
-- answer's deadline), calls her home -- her spiral held, she walks to the base (its spawn, or the
-- nearest point off the danger: off_danger) until the camp is cleared with her (P28: they clear
-- together, commands/nest_clear.lua) or gone and the wave rests; the home goal's deadline is renewed
-- at every look of that walk. Her charting bound home (commands/scout_spiral.lua bound "home", set by
-- the controller while a nest within the base's reach stands; P28) calls her home the same way, to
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
-- free for her tasks (the clearing's kit first); only a threat makes her fight, and a task that takes
-- her out of the base calls her back.
--   goal(cid, e, nums, guard) -- the fight of a companion she is called to (combat_allies.call_of:
--                         any member armed, guard or not), else the attack a guard answers now
--                         ({x, y, spread, id, deadline}), else the camp in the base that is hers
--                         to kill (the same, camp = its record's id),
--                         else her home ({..., home = true, why}: a camp no one beats, a wave she
--                         does not answer, her charting bound home, the controller's call or a
--                         recall), or nil
--   helps(cid)         -- whether a fight brings her from any work: a companion's call to hers
--                         (combat_allies.call_of), or a camp in the base that is hers to kill
--   nears_camp(cid, e, nums, guard) -- whether that camp is her goal now (no call, no attack she
--                         answers) and she is still on her way to it: a fight with units she kills
--                         starts only in her reach until she is there (combat_loop)
--   camp_in_base(e)    -- whether a camp sits in the base on `e`'s surface (its spiral holds for it)
--   at_home(cid, e, goal) -- whether she is home for the home goal `goal` (above), read live
--   is_home(cid, e)    -- at_home for her home goal now (the spawn while no call stands)
--   refuse(cid, id, why) -- attack `id` not answered again by her; a camp's fight left for a wait
--                         (told with `why`); any other goal's id (home, a companion's call) is no
--                         attack: her answer to one stays as it is
--   fled(cid, was, group) -- her flight from `group` out of her loop's record `was`: the goal she
--                         walked to refused, a try at a camp too when units drove her off
--   sweep()            -- once a look: each try at a camp that is no longer hers dropped, one in a
--                         fight kept until that fight ends
--   answered(cid, wave) -- her goal reached with nothing left there: a call released, a camp booked
--                         cleared (one with units left refused), an attack refused
--   migrate()          -- an older version's records of her answers dropped
--   storage.combat_defend_answer[cid] = {id, deadline, refused}: the attack she answered last and
--                         until when (nil: none yet), and the attack she refused last (`refused`, its
--                         id): it stays refused while she answers another
--   storage.combat_camp_try[cid] = {id, deadline}: her try at the camp `id`, under way beside a
--                         refused attack
--   storage.combat_camp_off[cid] = {[camp id] = the wait before she goes for it again (back_off)}
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local back_off = require("commands.back_off")
local base_map = require("commands.base_map")
local safety = require("commands.nest_safety")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local roam_book = require("commands.roam_book")
local allies = require("commands.combat_allies")
local recall = require("commands.home_recall")
local arms_ready = require("commands.arms_ready")
local gathering = require("commands.nest_gather")
local ground = require("commands.combat_flight_ground")
local nest_clear = require("commands.nest_clear")
local rule = require("commands.combat_engage_rule")

local M = {}

-- a camp she failed to kill is tried again after the pause that ends an attack, doubled each time
local CAMP_RETRY = { base = attack_book.GAP, doublings = 3 }
local CAMP_FIGHT = "camp-fight:%d" -- (her fight goal's id of a camp's: "camp:" is a home danger's)

-- The camp's id in the goal id `id` of a camp's fight; nil for any other goal's.
local function camp_named(id)
  return type(id) == "string" and tonumber(id:match("^camp%-fight:(%d+)")) or nil
end

-- The rounds of her ammo (her `nums`) the attack `rec`'s units take: those standing within its
-- spread and her watch round its centre now (at the base: the base sees them).
local function rounds_for(rec, nums, e)
  local area = attack_book.area(rec)
  local near = { position = { x = area.x, y = area.y }, radius = area.spread + threat.WATCH }
  near.force, near.type = "enemy", "unit"
  local total = 0
  for _, unit in pairs(e.surface.find_entities_filtered(near)) do
    local row = nums.by_name[unit.name]
    total = total + (row and row.rounds or 0)
  end
  return total
end

-- Why her gun does not answer the attack `rec` (her `nums`), or nil: a kind too strong for her, or
-- too few rounds on her for its units (no defend runs her out of ammo).
local function beyond_her(rec, nums, e)
  for name in pairs(rec.kinds or {}) do
    local why = prototypes.entity[name] and safety.too_strong(name, nums, e.max_health)
    if why then
      return why
    end
  end
  local kit = arms.loadout(e)
  local need = rounds_for(rec, nums, e)
  if not kit or kit.rounds < need then
    return string.format("ammo: its units take %d rounds, she holds %d", need, kit and kit.rounds or 0)
  end
  return nil
end

-- The ticks her run to `place` may take.
local function walk_ticks(e, place)
  return math.ceil(threat.WALK_SLACK * u.distance(e.position, place) / threat.run_speed(e))
end

-- Her answers to the attacks, by companion id (module header).
local function answers()
  storage.combat_defend_answer = storage.combat_defend_answer or {}
  return storage.combat_defend_answer
end

-- The tries at a camp under way, by companion id (module header).
local function tries()
  storage.combat_camp_try = storage.combat_camp_try or {}
  return storage.combat_camp_try
end

-- The deadline of her answer to `id` in `book` (answers, tries): `latest`, as it was at her first answer.
local function deadline_of(book, cid, id, latest)
  local kept = book[cid] or {}
  book[cid] = kept
  if kept.id ~= id then
    kept.id, kept.deadline = id, latest
  end
  return kept.deadline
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

-- Whether her combat loop lets companion `cid` (body `e`) start for `camp` now: idle, on a walk home or
-- to a camp, or in a fight within its danger already; never in a flight, a heal, a fight elsewhere, or
-- on her way to an attack (its id a number) or to a companion's fight.
local function loop_allows(cid, e, camp)
  local fight = storage.combat_loop and storage.combat_loop[cid]
  if not fight then
    return true
  elseif fight.state == "defend" then
    return type(fight.wave) == "string" and not fight.wave:find("^help:")
  end
  return fight.state == "engage" and u.distance(e.position, camp) <= camp.radius
end

-- Whether member `m` can start for `camp` now: armed, free in her loop, in no clearing and no wait
-- after a try at it that failed, and called home by no one but her own guard's duty (a recalled member
-- comes home).
local function free_to_go(m, camp)
  local waits = storage.combat_camp_off and storage.combat_camp_off[m.cid]
  local called = recall.called_by(m.cid, "controller") or recall.called_by(m.cid, "recall")
  local recalled = recall.away(m.cid) and (called or not recall.stands(m.cid)) -- (no call: stranded)
  return m.kit ~= nil
    and loop_allows(m.cid, m.e, camp)
    and not nest_clear.owns(m.cid)
    and not back_off.held(waits, camp.id)
    and not recalled
end

-- The ticks member `m` may take to kill `camp`, or nil when it is no fight of hers: she does not beat
-- it, a seen nest's reach covers it (a clearing's, from its backline), or a wave too strong for her
-- is at the base.
local function ticks_to_kill(m, camp)
  local wave = attack_book.hot(m.e.surface.index)
  if ground.nest_danger(m.e, camp) or (wave and beyond_her(wave, m.nums, m.e)) then
    return nil
  end
  local group = group_at(m, camp)
  local kills, seconds = rule.killable(m.e, group, m.kit, m.nums)
  return kills and #group.units > 0 and rule.engage_ticks(m.e, group, m.nums, seconds) or nil
end

-- The companion who goes for `camp` on `surface` (module header) and the ticks its fight may take, or
-- nil: no one beats it.
local function goer(surface, camp)
  local best, ticks, nearest = nil, nil, math.huge
  for _, m in ipairs(safety.members()) do
    local distance = u.distance(m.e.position, camp)
    local able = m.e.surface == surface and distance < nearest and free_to_go(m, camp)
    local own = able and ticks_to_kill(m, camp)
    if own then
      best, ticks, nearest = m, own, distance
    end
  end
  return best, ticks
end

-- The camp in the base companion `cid` goes for, and the ticks its fight may take; or nil.
local function camp_of(cid, surface)
  for _, camp in ipairs(base_camps(surface)) do
    local m, ticks = goer(surface, camp)
    if m and m.cid == cid then
      return camp, ticks
    end
  end
  return nil
end

-- Her fight with the camp in the base that is hers to kill, as a goal; nil with none, or with that
-- answer over (reached, or past its deadline). Her guard's call home ends with it.
local function camp_goal(cid, e)
  local camp, ticks = camp_of(cid, e.surface)
  if not camp then
    return nil
  end
  local goal = { x = camp.x, y = camp.y, spread = 0, camp = camp.id }
  -- (its place in the id: its units moved, a new way to it)
  goal.id = string.format(CAMP_FIGHT .. "@%.0f,%.0f", camp.id, camp.x, camp.y)
  goal.deadline = deadline_of(tries(), cid, camp.id, game.tick + ticks + walk_ticks(e, camp))
  if gathering.reached(cid, e, camp) then
    M.answered(cid, goal)
    return nil
  elseif game.tick > goal.deadline then
    M.refuse(cid, goal.id, "past its deadline")
    return nil
  end
  recall.clear(cid, "guard")
  return goal
end

-- The danger that calls her home ({x, y, radius, id}): a camp in the base no one goes for, else the
-- wave `rec` she does not answer (its spread and her watch round its centre); nil when neither is.
local function home_danger(surface, rec)
  for _, camp in ipairs(base_camps(surface)) do
    if not goer(surface, camp) then
      -- (the camp's record id: kept while its group drifts, its place is no identity)
      return { x = camp.x, y = camp.y, radius = camp.radius, id = string.format("camp:%d", camp.id) }
    end
  end
  if not rec then
    return nil
  end
  local area = attack_book.area(rec)
  return {
    x = area.x,
    y = area.y,
    radius = area.spread + threat.WATCH,
    id = string.format("wave:%d", rec.id),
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

-- Whether her charting is bound home (scout_spiral's bound "home": a nest within the base's
-- reach stands -- she guards the base).
local function charting_home(cid)
  local s = storage.scout_spiral and storage.scout_spiral[cid]
  return s ~= nil and s.on and s.bound == "home"
end

-- Whether a fight brings her from any work, as the controller's home call does (module header).
function M.helps(cid)
  local c = storage.companions and storage.companions[cid]
  return allies.call_of(cid) ~= nil or (c ~= nil and camp_of(cid, c.entity.surface) ~= nil)
end

-- Why she is called home (module header), or nil: her guard's own call made (the danger at the
-- base `danger`, her charting bound home) or ended with its cause, then the one call's cause.
local WORDS = { recall = "recalled: %s", controller = "%s", guard = "%s" }
local function home_why(cid, e, danger)
  local own = danger and (danger.id:find("^camp:") and "a camp in the base" or "a wave she does not answer")
    or (charting_home(cid) and "her charting bound home")
  if own then
    recall.book(cid, own, "guard", e.position)
  else
    recall.clear(cid, "guard")
  end
  local kind = recall.kind(cid)
  return kind and string.format(WORDS[kind] or "%s", recall.why(cid)) or nil
end

-- Her home goal while a camp no one beats sits in the base, a wave she does not answer is at it, her
-- charting is bound home, the controller calls her or she is recalled (module header), or nil.
local function home(cid, e, rec)
  local base = e.force.get_spawn_position(e.surface)
  local danger = home_danger(e.surface, rec)
  local why = home_why(cid, e, danger)
  if not why then
    return nil
  end
  danger = danger or { x = base.x, y = base.y, radius = 0, id = "call:home" }
  local spawn = danger.radius > 0 and off_danger(danger, base, e.position) or base
  return {
    id = danger.id,
    x = spawn.x,
    y = spawn.y,
    spread = 0,
    deadline = game.tick + walk_ticks(e, spawn) + 2 * threat.LOOK_TICKS,
    home = true,
    why = why,
    avoid = danger.radius > 0 and danger or nil,
  }
end

-- The attack `rec` hitting the base as the goal of a guard who answers it, or nil: none, refused,
-- beyond her gun, or past her answer's deadline (refused from then on).
local function attack_goal(cid, e, nums, rec)
  local answer = answers()[cid]
  local refused = answer and answer.refused
  if not rec or rec.id == refused or beyond_her(rec, nums, e) then
    return nil
  end
  tries()[cid] = nil -- (the attack comes first: a camp gone for after it is a new try)
  local goal = attack_book.area(rec)
  goal.id = rec.id
  goal.deadline = deadline_of(answers(), cid, rec.id, rec.last + attack_book.HOT_TICKS + walk_ticks(e, goal))
  if game.tick > goal.deadline then
    M.refuse(cid, rec.id)
    return nil
  end
  return goal
end

-- The fight of an armed member that comes before any camp's: the companion's she was called to (any
-- member's, guard or not), else the attack a guard answers; or nil.
local function first_fight(cid, e, nums, guard)
  local rec = guard and attack_book.hot(e.surface.index) or nil
  return allies.call_of(cid) or attack_goal(cid, e, nums, rec)
end

function M.goal(cid, e, nums, guard)
  local fight = nums and (first_fight(cid, e, nums, guard) or camp_goal(cid, e))
  if fight then
    return fight
  end
  local on_guard = guard and nums ~= nil
  if not (on_guard or recall.stands(cid)) then
    return nil -- (a member no guard, or a guard with no rounds: only a call or a recall brings her home)
  end
  return home(cid, e, on_guard and attack_book.hot(e.surface.index) or nil)
end

function M.nears_camp(cid, e, nums, guard)
  if first_fight(cid, e, nums, guard) then
    return false
  end
  local camp = camp_of(cid, e.surface)
  return camp ~= nil and not gathering.reached(cid, e, camp)
end

function M.camp_in_base(e)
  return #base_camps(e.surface) > 0
end

function M.at_home(cid, e, goal)
  if not (goal and goal.home) then
    return false
  end
  if u.distance(e.position, goal) <= u.ARRIVE then
    return true
  end
  local off = not goal.avoid or u.distance(e.position, goal.avoid) > goal.avoid.radius
  local barred = ground.keep_off(e, goal) ~= nil -- (the goal in a keep-off: no way to it is clear)
  return off and arms_ready.at_base(e) and (barred or gathering.way_back(cid, e, e.position, goal))
end

function M.is_home(cid, e)
  local base = e.force.get_spawn_position(e.surface)
  return M.at_home(cid, e, home(cid, e, nil) or { home = true, x = base.x, y = base.y })
end

-- Her try at the camp `camp` (its goal `id`) ended with it standing, told with `why`: a wait before her
-- next try at it, waits no longer worth keeping dropped.
local function leave_camp(cid, camp, id, why)
  storage.combat_camp_off = storage.combat_camp_off or {}
  local waits = storage.combat_camp_off[cid] or {}
  storage.combat_camp_off[cid] = waits
  for known in pairs(waits) do
    if back_off.over(waits, known, CAMP_RETRY) then
      waits[known] = nil
    end
  end
  local wait = back_off.hold_off(waits, camp, CAMP_RETRY)
  tries()[cid] = nil -- (the next try has its own deadline)
  local text = "[ai-companion] [WHY] defence: #%d leaves %s until tick %d (try %d: %s)"
  log(string.format(text, cid, id, wait.until_tick, wait.n, why or "ended"))
end

function M.refuse(cid, id, why)
  local camp = camp_named(id)
  if camp then
    leave_camp(cid, camp, id, why)
    return
  end
  if type(id) ~= "number" then
    return -- (a home goal's or a companion's call's: no attack)
  end
  local answer = answers()[cid] or {}
  answers()[cid] = answer
  answer.refused = id
end

function M.fled(cid, was, group)
  if was and was.state == "defend" then
    M.refuse(cid, was.wave, "she fled")
    return
  end
  local try = tries()[cid]
  if try and #(group.units or {}) > 0 then
    leave_camp(cid, try.id, string.format(CAMP_FIGHT, try.id), "she fled")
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
  for cid, try in pairs(tries()) do
    if not try_stands(cid, try.id) then
      tries()[cid] = nil
    end
  end
end

function M.migrate()
  storage.combat_defend_off, storage.combat_defend_until = nil, nil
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
