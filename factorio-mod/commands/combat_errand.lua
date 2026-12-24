-- A companion's errands in her combat loop (factorio-ai docs/combat.md 3.5, 3.6;
-- commands/combat_loop.lua), while no threat is on her and she is out of any fight but her
-- errand's: a guard's defence of the base first (commands/combat_defend.lua: she walks to the
-- attack hitting it; its units in her sight are the engage rule's) unless the group's clearing
-- holds her, then the group's nest clearing, every member's (commands/nest_clear.lua: her next
-- move -- walk to the gather point or her stand, shoot a structure, wait, flee, or a step in
-- turns in a worm's range: commands/nest_fight.lua; in the fight never standing: fight_step).
-- A clearing's walk leaves the base only with her magazines full (arms_ready.waits; its fight is
-- never held); a defence of the base never waits for them -- she goes with what she has.
--   run(cid, c, e, rec, nums, loop) -- whether she has one (done with none: the loop's record
--                                      left); `loop`: the loop's enter, leave, flee, stop_walk
--                                      and guards (combat_loop.errand_loop)
-- An errand's walk is a walking queue (rec.walk), set again only once its goal moved farther than
-- her walk's arrival (u.ARRIVE: a nearer move ends the walk at the same place) from the goal it
-- was asked for -- never for its target moved onto walkable ground (walk_tick.lua): set
-- again, a walk drops its path and she stands while the next one is found; once it ended, its
-- caller goes on from the spot reached or drops a way given up (nest_gather.ended_at).
-- storage.combat_defend_way[cid] = {id, to, post, order | refused, route, walk, from}: her way to the
-- defence's goal (way_to) -- a walk home's planned anew once its place moved from `to` because another
-- turret (`post`) faces the danger, or once she reached `to`: a point off the danger moves with every hit
-- while she walks --, or why her walk there was given up -- the walker's verdict on the ground -- or its
-- route refused (`route` its points, `walk` its walk: held while it enters a keep-off):
-- a walk home's kept while she is stranded, an attack's (`from`: where she stood) while she is
-- within her watch of there -- planned again at every look instead, it would take her from her work
-- and give her back to it look by look.
-- An attack is judged before the walk to it (hopeless): one whose units she does not outlive,
-- alone or with the companions who reach it in time, is refused where she stands, as her flight
-- from it would refuse it (combat_defend.refuse) -- never walked into only to flee. A camp's fight
-- was judged where it was taken (combat_defend's camp goal).
--   walks_by(cid, c, e, rec, group, nums, loop) -- whether she walks on by `group`, one she kills,
--                                      on the defence's errand (function)
--   migrate() -- a way kept by an older version dropped, a stranded member's too (looked for again
--                at the next look), and its records of her answers (combat_answer.migrate)
local u = require("commands.init")
local combat_log = require("commands.combat_log")
local nest_clear = require("commands.nest_clear")
local defend = require("commands.combat_defend")
local answer = require("commands.combat_answer")
local gathering = require("commands.nest_gather")
local stranded = require("commands.combat_stranded")
local recall = require("commands.home_recall")
local rule = require("commands.combat_engage_rule")
local arms_ready = require("commands.arms_ready")
local walks = require("commands.walk")
local flight_way = require("commands.combat_flight")
local threat = require("commands.combat_threat")
local allies = require("commands.combat_allies")
local arms = require("commands.combat_arms")
local backline = require("commands.nest_backline")
local rest = require("commands.combat_rest")

local M = {}

-- Her walk to `goal` as the errand's (module header).
local function walk_to(cid, rec, goal)
  local walk = rec.walk
  if walks.is_mine(cid, walk) and u.distance(walk.asked or walk.target, goal) < u.ARRIVE then
    return
  end
  rec.walk = walks.set(cid, {
    target = { x = goal.x, y = goal.y },
    asked = { x = goal.x, y = goal.y }, -- (its target the walker may move onto free ground)
    giveup_enabled = true,
  }, "combat errand")
end

-- Whether her kept way `held` (module header) still answers the defence's goal `goal`.
local function answers(cid, e, held, goal)
  local moved = goal.home
    and u.distance(held.to, goal) >= u.ARRIVE
    and (held.post ~= goal.post or gathering.reached(cid, e, held.to))
  if moved or held.id ~= goal.id or (held.route and not flight_way.way_enters(e, held.route, held.walk)) then
    return false
  end
  local going = storage.combat_loop and storage.combat_loop[cid]
  if (going and going.state == "defend") or stranded.stands(cid) then
    return true
  end
  return held.from ~= nil and u.distance(held.from, e.position) <= threat.WATCH
end

-- Her way to the defence's goal `goal` (nest_gather.ways: straight, round a danger, or by the
-- base) for a walk home or to a fight (combat_flight.bars: a fight's own units are not in its
-- way), as a one-member order for nest_gather.move -- kept for that goal while her errand goes
-- on, looked for afresh when it begins again (after a flight, a heal or a task: a camp booked
-- meanwhile is gone round) and at every look while none is found (a group on it asked again
-- each look whether it bars it still); a refused one held as answers says (no request of it again
-- before); nil while she has none.
local function way_to(cid, e, goal)
  storage.combat_defend_way = storage.combat_defend_way or {}
  local kept = storage.combat_defend_way[cid]
  if kept and answers(cid, e, kept, goal) then
    return kept.order, kept.refused
  end
  storage.combat_defend_way[cid] = nil
  local base = e.force.get_spawn_position(e.surface)
  local walk = { purpose = goal.home and "home" or "fight", goal = goal }
  local ways, _, why = gathering.ways({ { cid = cid, e = e } }, base, goal, walk)
  if not ways[cid] then
    return nil, why
  end
  local order = { ways = ways, base = { x = base.x, y = base.y }, gather = { x = goal.x, y = goal.y } }
  order.walk = walk
  storage.combat_defend_way[cid] = { id = goal.id, to = order.gather, post = goal.post, order = order }
  return order
end

-- The defence's walk `walk` set (none: hers stopped). What lies on her way is her way's
-- (nest_gather.move plans it anew round every booked group, a wave's units too); past her call's
-- bound nothing on it stops her (commands/combat_stranded.lua's least exposed way).
local function defend_walk(cid, e, rec, loop, walk)
  if walk then
    walk_to(cid, rec, walk)
  elseif rec.walk then
    loop.stop_walk(cid, e)
    rec.walk = nil
  end
end

-- Her move to the defence's goal `wave` by her way (way_to) -- home with none, or with it refused
-- (no way now: asked again at the next look; its route: held while it enters a keep-off) or its
-- walk given up (kept while she is stranded), or her recall past its one bound
-- (stranded.overdue), the bounded stranding's (commands/combat_stranded.lua); an attack answered
-- keeps her stranding and its bound, not its way (stranded.off_way). Second, for a fight: why none.
local function way_move(cid, e, wave)
  local order, refused = way_to(cid, e, wave)
  local move, rests
  if order then
    move, refused, rests = gathering.move(cid, e, order)
  end
  if order and not move and rests ~= true then -- (no way now: asked again at the next look)
    local from = not wave.home and { x = e.position.x, y = e.position.y } or nil
    storage.combat_defend_way[cid] = {
      id = wave.id,
      to = order.gather,
      post = wave.post,
      refused = refused,
      route = rests,
      walk = order.walk,
      from = from,
    }
  end
  if not wave.home then
    stranded.off_way(cid)
    return move, refused
  elseif move and not stranded.overdue(cid) then
    stranded.clear(cid)
    return move
  end
  return stranded.move(cid, e, wave, string.format("%s: %s", wave.why, tostring(refused or "past its bound")))
end

-- Whether the attack `wave` she has not set out to yet is a fight she would only flee from (module
-- header): its units seen at the base now, round its centre within its spread and her watch --
-- not one she carries free gun turrets to: her stand beside them is judged there (combat_stand),
-- and no camp's, home's or companion's call, each judged where it was taken.
local function hopeless(cid, e, wave, nums)
  local going = storage.combat_loop and storage.combat_loop[cid]
  local set_out = going and going.state == "defend" and going.wave == wave.id
  if wave.home or wave.help or wave.camp or set_out then
    return false
  end
  if backline.free_turrets({ cid = cid, e = e }) > 0 then
    return false
  end
  local group, kit = answer.attackers(e, wave, nums), arms.loadout(e)
  return not rule.survives(e, group, kit, nums) and not allies.wins(cid, e, group, kit, nums)
end

-- The defence's goal she goes for now (combat_defend.goal), every hopeless attack left to the
-- turrets: the next goal in its place, as after a flight from it (each one refused is asked no more).
local function goal_of(cid, e, nums, guard)
  local wave = defend.goal(cid, e, nums, guard)
  while wave and hopeless(cid, e, wave, nums) do
    defend.refuse(cid, wave.id)
    wave = defend.goal(cid, e, nums, guard)
  end
  return wave
end

-- The camp's fight `wave` given up with `why` (none: no way to it): the camp's own wait bounds her
-- next try, which looks for its way anew.
local function give_up_camp(cid, wave, why)
  defend.refuse(cid, wave.id, tostring(why or "no way to it"))
  storage.combat_defend_way[cid] = nil
end

-- The base's defence: she walks to the attack hitting it (combat_defend.goal) -- or home while a
-- camp sits in the base or her charting is bound home, free for her tasks once there
-- (combat_defend.at_home), or to the camp in the base that is hers to kill, given up at once with no
-- way to it (the next nearest goes) -- by a way a flight may take (way_to: known ground off
-- every seen nest and camp, round one danger or by the base; with none home, a bounded hold and
-- then the least exposed way: commands/combat_stranded.lua); its units in her sight are the
-- engage rule's. Whether she has one.
local function defend_errand(cid, e, nums, loop, guard)
  local wave = goal_of(cid, e, nums, guard)
  if not wave or defend.at_home(cid, e, wave) then
    stranded.clear(cid)
    if wave then
      recall.clear(cid) -- (her recall answered: she is home)
    end
    return false -- (home reached: a place, not a fight -- she is free for her tasks)
  end
  if not wave.home and u.distance(e.position, wave) <= wave.spread + u.ARRIVE then
    defend.answered(cid, wave) -- (at its area with no unit in sight: nothing left to answer)
    return false
  end
  local move, refused = way_move(cid, e, wave)
  if not move then
    if wave.camp then
      give_up_camp(cid, wave, refused)
    end
    return false -- (no safe way from here: looked at again as she moves)
  end
  local about = wave.home and wave.id or string.format("attack=%s", tostring(wave.id))
  local why = wave.home and wave.why or (wave.camp and "a camp in the base's way" or "the base attacked")
  local rec = loop.enter(cid, e, "defend", wave.deadline, about, why)
  rec.wave, rec.target, rec.step, rec.deadline = wave.id, nil, nil, wave.deadline
  defend_walk(cid, e, rec, loop, move.walk)
  return true
end

-- A way kept by an older version may lack a field nest_gather.move reads (its order's base): every
-- kept way dropped on a mod change, found again by way_to at her next look; a stranded member's
-- way too, whose record may lack whether its hold is over (combat_stranded).
function M.migrate()
  answer.migrate()
  storage.combat_defend_way = {}
  for cid in pairs(storage.combat_stranded or {}) do
    stranded.off_way(cid)
  end
end

-- Her step in the clearing's fight where its move holds her place (a structure shot from range, a
-- wait at the backline's home): round the target at her distance from it, off every other nest's
-- danger (combat_engage_rule.safe_orbit), else milling where she stopped (mill_here) -- P28, his
-- word: she keeps moving in a fight, never holds a position. Out of the fight phase (gathering,
-- placing) nil.
local function fight_step(cid, e, target)
  if not nest_clear.fighting(cid, false) then
    return nil
  end
  if not (target and target.valid) then
    return rule.mill_here(cid, e)
  end
  local distance = math.max(u.distance(e.position, target.position), u.ARRIVE)
  return rule.safe_orbit(cid, e, target.position, distance, nest_clear.fighting(cid, true))
end

-- A nest clearing's next move (nest_clear.step). Whether she has one.
local function clear_errand(cid, c, e, nums, loop)
  local move = nest_clear.step(cid, c, nums)
  if not move then
    return false
  end
  if move.flee then
    loop.flee(cid, e, { x = move.flee.x, y = move.flee.y, pursue_distance = 0, pursue_ticks = 0 }, "nest")
    return true
  end
  if move.walk and not nest_clear.fighting(cid, false) and arms_ready.waits(cid, c, "a clearing") then
    return false -- (her magazines topped up at the base first; never in the fight)
  end
  local target = move.target
  local about = target and combat_log.about(nil, target) or "walk"
  local rec = loop.enter(cid, e, "clear", nest_clear.deadline(cid), about, "ordered")
  rec.target, rec.step = target, move.step
  if move.walk then
    walk_to(cid, rec, move.walk)
    return true
  end
  if rec.walk then
    loop.stop_walk(cid, e)
    rec.walk = nil
  end
  if move.still then
    walks.still(e) -- (she mines: a step would end it)
    return true
  end
  rec.step = rec.step or fight_step(cid, e, target)
  return true
end

-- Whether what she does in her loop (`rec`, nil: nothing) gives way to an errand: an errand under way, or
-- her steps out of a group's way -- never a rest, one those steps only interrupt neither.
local function gives_way(rec)
  return rec == nil or rec.state == "defend" or rec.state == "clear"
    or (rec.state == "aside" and not rest.under_way(rec))
end

function M.run(cid, c, e, rec, nums, loop)
  recall.pause(cid, nest_clear.owns(cid) ~= nil) -- (a clearing's time is the order's, not her call's)
  if not gives_way(rec) then
    return false
  end
  -- (the defence is a guard's own; the controller's home call, a recall, a companion's call to her
  -- fight, an attack she beats beside her carried turrets and a camp in the base any member's; a
  -- clearing is every member's -- the group's trip first)
  local guard = loop.guards(c)
  local owned = nest_clear.owns(cid)
  local home_bound = not owned and (guard or defend.helps(cid) or recall.stands(cid))
  if not home_bound then
    stranded.clear(cid) -- (the call ended, or a clearing owns her: no stranding of hers stands)
  end
  local defends = home_bound and defend_errand(cid, e, nums, loop, guard)
  if defends or clear_errand(cid, c, e, nums, loop) then
    return true
  end
  if not rec or rec.state == "aside" then
    return false
  end
  loop.leave(cid, e, "errand done")
  return true
end

-- Whether she walks on by `group`, one she kills, on her errand of the defence -- under way, whatever
-- its goal, or about to start to the camp in the base that is hers to kill, or to any goal past a
-- group left alone (combat_engage_rule.left_alone): on that way a fight starts only in her reach
-- (begun from farther she would only circle it, and the few units left of a wave would keep the
-- base's ground shut), or once she is at her goal's place with a unit of it in her SIGHT; a group
-- beyond that never ends the errand, which would only begin again at her next look.
function M.walks_by(cid, c, e, rec, group, nums, loop)
  if rule.in_reach(e, group, nums, threat.LOOK_TICKS) then
    return false
  end
  local on = rule.left_alone(cid, rec, e, group, nums, threat.LOOK_TICKS)
  if rec == nil then
    on = on or defend.nears_camp(cid, e, nums, loop.guards(c))
  else
    on = rec.state == "defend"
      and (on or not threat.sighted(group) or defend.nears(cid, e, nums, loop.guards(c)))
  end
  return on and M.run(cid, c, e, rec, nums, loop)
end

return M
