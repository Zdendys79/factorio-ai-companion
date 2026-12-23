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
-- A camp sitting in the base (commands/roam_book.lua: its danger holds a building of ours), or a
-- wave at it she does not answer (beyond her gun, refused, past her answer's deadline), calls her
-- home -- her spiral held, she walks to the base (its spawn, or the nearest point off the danger:
-- off_danger) until the camp is cleared with her (P28: they clear together, commands/nest_clear.lua)
-- or gone and the wave rests; the home goal's deadline is renewed at every look of that walk. Her
-- charting bound home (commands/scout_spiral.lua bound "home", set by the controller while a nest
-- within the base's reach stands; P28) calls her home the same way, to the spawn itself, and so
-- does the controller's call of any member, guard or not (`/fac_home_call <cid> on|off`: a member
-- named in a clearing's way refusal, src/rl/chart_bound.py recall) and the mod's own recall of a
-- member left out of the base (commands/home_recall.lua) -- a member no guard, or a guard with no
-- rounds, answers no attack, only the call. Every call is one record (commands/home_recall.lua:
-- its kind, cause, place and first tick -- one bound from it -- and its callers), each caller
-- ending its own (the controller's off, a guard's danger gone), the home test every call but the
-- controller's (kept, answered, until he ends it). Home is a
-- place, not a fight, and one test for every call (`at_home`, read live): at the goal itself,
-- or off the danger that called her at the base proper (arms_ready.at_base: a building of ours
-- within her watch that is no turret, wall or gate -- a clearing's backline is no base) with a
-- way to the goal -- the spawn, or the point off a danger at the base -- off every seen keep-off
-- (nest_gather.way_back: an outlying
-- building beyond a nest is no home; a goal itself in a keep-off or a camp's danger needs none);
-- home, she is free for
-- her tasks (the clearing's kit first); only a threat makes her fight, and a task that takes her
-- out of the base calls her back.
--   goal(cid, e, nums, guard) -- the fight of a companion she is called to (combat_allies.call_of:
--                         any member armed, guard or not), else the attack a guard answers now
--                         ({x, y, spread, id, deadline}),
--                         else her home ({..., home = true, why}: a camp in the base, a wave she
--                         does not answer, her charting bound home, the controller's call or a
--                         recall), or nil
--   helps(cid)         -- whether a companion's call to her fight stands (combat_allies.call_of)
--   camp_in_base(e)    -- whether a camp sits in the base on `e`'s surface (its spiral holds for it)
--   at_home(cid, e, goal) -- whether she is home for the home goal `goal` (above), read live
--   is_home(cid, e)    -- at_home for her home goal now (the spawn while no call stands)
--   refuse(cid, id)    -- attack `id` not answered again by her
--   answered(cid, wave) -- her goal reached with nothing left there: a call released, an attack refused
--   storage.combat_defend_off[cid] = id; storage.combat_defend_until[cid] = {id, deadline}
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local safety = require("commands.nest_safety")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local roam_book = require("commands.roam_book")
local allies = require("commands.combat_allies")
local recall = require("commands.home_recall")
local arms_ready = require("commands.arms_ready")
local gathering = require("commands.nest_gather")
local ground = require("commands.combat_flight_ground")

local M = {}

-- The rounds of her ammo (her `nums`) the attack `rec`'s units take: those standing within its
-- spread and her watch round its centre now (at the base: the base sees them).
local function rounds_for(rec, nums, e)
  local spread = math.sqrt((rec.x2 - rec.x1) ^ 2 + (rec.y2 - rec.y1) ^ 2) / 2
  local centre = { x = (rec.x1 + rec.x2) / 2, y = (rec.y1 + rec.y2) / 2 }
  local near = { position = centre, radius = spread + threat.WATCH, force = "enemy", type = "unit" }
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

-- The deadline of her answer to attack `rec` (module header), set at her first answer.
local function deadline_of(cid, e, rec, x, y)
  storage.combat_defend_until = storage.combat_defend_until or {}
  local kept = storage.combat_defend_until[cid]
  if kept and kept.id == rec.id then
    return kept.deadline
  end
  local run = u.distance(e.position, { x = x, y = y }) / threat.run_speed(e)
  local deadline = rec.last + attack_book.HOT_TICKS + math.ceil(threat.WALK_SLACK * run)
  storage.combat_defend_until[cid] = { id = rec.id, deadline = deadline }
  return deadline
end

-- Whether a building of ours (a player-force entity no character) stands within `radius` of `p`.
local function ours_within(surface, p, radius)
  local ours = { force = "player", position = { x = p.x, y = p.y }, radius = radius }
  local people = { type = "character", position = ours.position, radius = radius }
  return surface.count_entities_filtered(ours) > surface.count_entities_filtered(people)
end

-- The danger that calls her home ({x, y, radius, id}): a camp whose danger holds a building of
-- ours (the base's), else the wave `rec` she does not answer (its spread and her watch round its
-- centre); nil when neither is.
local function home_danger(surface, rec)
  for _, camp in ipairs(roam_book.camps(surface.index)) do
    if ours_within(surface, camp, camp.radius) then
      -- (the camp's record id: kept while its group drifts, its place is no identity)
      return { x = camp.x, y = camp.y, radius = camp.radius, id = string.format("camp:%d", camp.id) }
    end
  end
  if not rec then
    return nil
  end
  local spread = math.sqrt((rec.x2 - rec.x1) ^ 2 + (rec.y2 - rec.y1) ^ 2) / 2
  local x, y = (rec.x1 + rec.x2) / 2, (rec.y1 + rec.y2) / 2
  return { x = x, y = y, radius = spread + threat.WATCH, id = string.format("wave:%d", rec.id) }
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

-- Whether a companion's call to her fight stands for `cid` (combat_allies.call_of): it brings her
-- from any work, as the controller's home call does.
function M.helps(cid)
  return allies.call_of(cid) ~= nil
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

-- Her home goal while a camp sits in the base, a wave she does not answer is at it, her charting
-- is bound home, the controller calls her or she is recalled (module header), or nil.
local function home(cid, e, rec)
  local base = e.force.get_spawn_position(e.surface)
  local danger = home_danger(e.surface, rec)
  local why = home_why(cid, e, danger)
  if not why then
    return nil
  end
  danger = danger or { x = base.x, y = base.y, radius = 0, id = "call:home" }
  local spawn = danger.radius > 0 and off_danger(danger, base, e.position) or base
  local run = u.distance(e.position, spawn) / threat.run_speed(e)
  return {
    id = danger.id,
    x = spawn.x,
    y = spawn.y,
    spread = 0,
    deadline = game.tick + math.ceil(threat.WALK_SLACK * run) + 2 * threat.LOOK_TICKS,
    home = true,
    why = why,
    avoid = danger.radius > 0 and danger or nil,
  }
end

function M.goal(cid, e, nums, guard)
  local help = nums and allies.call_of(cid)
  if help then
    return help -- (a companion's fight she was called to: any member, guard or not)
  end
  if not (guard and nums) then
    -- (a member no guard, or a guard with no rounds: only a call or a recall brings her home)
    return recall.stands(cid) and home(cid, e, nil) or nil
  end
  local rec = attack_book.hot(e.surface.index)
  local off = storage.combat_defend_off and storage.combat_defend_off[cid]
  if not rec or rec.id == off or beyond_her(rec, nums, e) then
    return home(cid, e, rec)
  end
  local x, y = (rec.x1 + rec.x2) / 2, (rec.y1 + rec.y2) / 2
  local deadline = deadline_of(cid, e, rec, x, y)
  if game.tick > deadline then
    M.refuse(cid, rec.id)
    return home(cid, e, rec)
  end
  return {
    id = rec.id,
    x = x,
    y = y,
    spread = math.sqrt((rec.x2 - rec.x1) ^ 2 + (rec.y2 - rec.y1) ^ 2) / 2,
    deadline = deadline,
  }
end

function M.camp_in_base(e)
  return home_danger(e.surface, nil) ~= nil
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

function M.refuse(cid, id)
  storage.combat_defend_off = storage.combat_defend_off or {}
  storage.combat_defend_off[cid] = id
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
      recall.book(cid, "the controller's call", "controller", known.entity and known.entity.position)
    else
      recall.clear(cid, "controller")
    end
    u.json_response({ cid = cid, called = recall.called_by(cid, "controller") })
  end)
end)

return M
