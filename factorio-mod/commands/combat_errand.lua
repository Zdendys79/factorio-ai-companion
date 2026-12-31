-- A companion's errands in her combat loop (factorio-ai docs/combat.md 3.5, 3.6;
-- commands/combat_loop.lua), while no threat is on her and she is out of any fight but her
-- errand's: unless the group's order holds her -- while it gathers, a fight of another of its members calls
-- her still --, first what calls her elsewhere (commands/combat_defend.lua:
-- the fight of a companion who needs her -- its units in her sight are the engage rule's --, or home), then
-- the group's nest clearing, every member's (commands/nest_clear.lua: her next
-- move -- walk to the gather point or her stand, shoot a structure, wait, flee, or a step in
-- turns in a worm's range: commands/nest_fight.lua; in the fight never standing: fight_step), a line each
-- time that move changes its kind (tell: a fight's ticks with no change of her state are read from the log).
-- Neither waits for her own keep of magazines: a clearing's kit is judged before it is ordered, and held at
-- the base for more she would leave the others at the gather point; a defence goes with what she has.
--   run(cid, c, e, rec, nums, loop) -- whether she has one (done with none: the loop's record
--                                      left); `loop`: the loop's enter, leave, flee, stop_walk
--                                      and guards (combat_loop.errand_loop)
-- An errand's walk is a walking queue (rec.walk), set again only once its goal moved farther than
-- her walk's arrival (u.ARRIVE: a nearer move ends the walk at the same place) from the goal it
-- was asked for -- never for its target moved onto walkable ground (walk_tick.lua): set
-- again, a walk drops its path and she stands while the next one is found; once it ended, its
-- caller goes on from the spot reached or drops a way given up (nest_arrival.ended_at).
-- storage.combat_defend_way[cid] = {id, to, post, order | refused, route, walk, from}: her way to the
-- defence's goal (way_to) -- a walk home's planned anew once its place moved from `to` because another
-- turret (`post`) faces the danger, or once she reached `to`: a point off the danger moves with every hit
-- while she walks --, or why her walk there was given up -- the walker's verdict on the ground -- or its
-- route refused (`route` its points, `walk` its walk: held while it enters a keep-off):
-- a walk home's kept while she is stranded, a fight's (`from`: where she stood) while she is
-- within her watch of there -- planned again at every look instead, it would take her from her work
-- and give her back to it look by look.
--   joins(cid, e, rec, shared, nums, loop) -- whether she walks to the fight of another companion with units
--                                      out of her reach still (`shared`: combat_allies.shared), out of a
--                                      flight too: the two win it -- by her way there: buildings may stand
--                                      between them (function)
--   walks_by(cid, c, e, rec, group, nums, loop) -- whether she walks on by `group`, one she kills,
--                                      on the defence's errand (function)
local u = require("commands.init")
local combat_log = require("commands.combat_log")
local nest_clear = require("commands.nest_clear")
local defend = require("commands.combat_defend")
local gathering = require("commands.nest_gather")
local arrival = require("commands.nest_arrival")
local stranded = require("commands.combat_stranded")
local recall = require("commands.home_recall")
local rule = require("commands.combat_engage_rule")
local walks = require("commands.walk")
local flight_way = require("commands.combat_flight")
local dodge = require("commands.combat_dodge")
local threat = require("commands.combat_threat")
local allies = require("commands.combat_allies")
local rest = require("commands.combat_rest")
local stand = require("commands.combat_stand")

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

-- Whether the place of the defence's goal `goal` moved from the end of her kept way `held` to it (module
-- header): a companion's fight once it is out of sight of there.
local function moved_off(cid, e, held, goal)
  local off = u.distance(held.to, goal)
  if goal.help then
    return off > threat.SIGHT
  end
  return goal.home and off >= u.ARRIVE and (held.post ~= goal.post or arrival.reached(cid, e, held.to))
end

-- Whether her kept way `held` (module header) still answers the defence's goal `goal`.
local function answers(cid, e, held, goal)
  local moved = moved_off(cid, e, held, goal)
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
-- (stranded.overdue), the bounded stranding's (commands/combat_stranded.lua); a companion's call
-- keeps her stranding and its bound, not its way (stranded.off_way).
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
    return move
  elseif move and not stranded.overdue(cid) then
    stranded.clear(cid)
    return move
  end
  return stranded.move(cid, e, wave, string.format("%s: %s", wave.why, tostring(refused or "past its bound")))
end

-- Her walk to the defence's goal `wave` (way_move), her loop's "defend". Whether she has a way there.
local function goes(cid, e, wave, loop)
  local move = way_move(cid, e, wave)
  if not move then
    return false -- (no safe way from here: looked at again as she moves)
  end
  local why = wave.home and wave.why or "her companion needs her"
  local rec = loop.enter(cid, e, "defend", wave.deadline, wave.id, why)
  rec.wave, rec.target, rec.step, rec.deadline = wave.id, nil, nil, wave.deadline
  defend_walk(cid, e, rec, loop, move.walk)
  return true
end

-- At the turret of the call she shares with another (`wave`), the units still round it: she circles it,
-- nothing of her own begun (P28: all fight together).
local function hold_with(cid, e, wave, loop)
  local rec = loop.enter(cid, e, "defend", wave.deadline, wave.id, "beside her companion")
  if rec.walk then
    loop.stop_walk(cid, e)
  end
  rec.wave, rec.walk, rec.target, rec.deadline = wave.id, nil, nil, wave.deadline
  rec.step = dodge.round_refuge(cid, e, wave)
  return true
end

-- What calls her (combat_defend.goal): she walks to the fight of the companion who needs her, or home, free
-- for her tasks once there (combat_defend.at_home) and on a walk of theirs that ends there (heads_home) -- by
-- a way a flight may take (way_to: known ground off every seen nest and camp, round one danger or by the
-- base; with none home, a bounded hold and then the least exposed way: commands/combat_stranded.lua); its
-- units in her sight are the engage rule's. Whether she has one.
local function defend_errand(cid, e, nums, loop)
  local wave = defend.goal(cid, e, nums ~= nil)
  if not wave or defend.at_home(cid, e, wave) then
    stranded.clear(cid)
    if wave then
      recall.clear(cid) -- (her recall answered: she is home)
    end
    return false -- (home reached: a place, not a fight -- she is free for her tasks)
  end
  if defend.heads_home(cid, e, wave) then
    return false -- (between two parts of the base: her work's own walk brings her home)
  end
  if not wave.home and u.distance(e.position, wave) <= wave.spread + u.ARRIVE then
    if wave.holds then
      return hold_with(cid, e, wave, loop)
    end
    allies.release(cid) -- (at that fight with no unit in sight: nothing left to answer)
    return false
  end
  return goes(cid, e, wave, loop)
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

-- One line when what the clearing has her do (`doing`: nest_clear.doing) is not what it was (`rec`, her
-- loop's record, `rec.doing`); none when she has just entered the state: its own line told it.
local function tell(cid, e, rec, doing)
  if rec.doing and rec.doing ~= doing then
    combat_log.change(cid, e, "clear", doing, "after " .. rec.doing)
  end
  rec.doing = doing
end

-- Her clearing's next move (nest_clear.step), but first she takes back what she set down on her way to it
-- (combat_stand.take_back); nil: none.
local function order_move(cid, c, e, nums)
  local move = nest_clear.step(cid, c, nums)
  if not move or move.flee then
    return move
  end
  return stand.take_back(cid, e) or move
end

-- A nest clearing's next move (order_move). Whether she has one.
local function clear_errand(cid, c, e, nums, loop)
  local move = order_move(cid, c, e, nums)
  if not move then
    return false
  end
  if move.flee then
    loop.flee(cid, e, { x = move.flee.x, y = move.flee.y, pursue_distance = 0, pursue_ticks = 0 }, "nest")
    return true
  end
  local target, doing = move.target, nest_clear.doing(cid, move)
  local about = target and doing .. " " .. combat_log.about(nil, target) or doing
  local rec = loop.enter(cid, e, "clear", nest_clear.deadline(cid), about, "ordered")
  tell(cid, e, rec, doing)
  -- (a walk's route knows no acid: her own steps lead her past it)
  rec.target, rec.step = target, move.step or (move.walk and dodge.walk(e, move.walk)) or nil
  if move.walk and not rec.step then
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

-- Whether her rest only waits (combat_rest.only_waits) while a fight needs her: the group's defence of the
-- base she is a member of, or, bound by no order, another companion's.
local function called_from_rest(cid, e, rec)
  if not rest.only_waits(rec, e) then
    return false
  elseif nest_clear.owns(cid) then
    return nest_clear.defends(cid)
  end
  return allies.call_of(cid) ~= nil
end

-- Whether the order `owned` that holds her (nil: none) lets her answer a call: while it gathers, that of a
-- fight (P28: all of it fight together).
local function may_answer(cid, owned, nums)
  return not owned or (nums ~= nil and nest_clear.gathers(cid) and allies.call_of(cid) ~= nil)
end

function M.run(cid, c, e, rec, nums, loop)
  recall.pause(cid, nest_clear.owns(cid) ~= nil) -- (a clearing's time is the order's, not her call's)
  if not (gives_way(rec) or called_from_rest(cid, e, rec)) then
    return false
  end
  local owned = nest_clear.owns(cid)
  if owned then
    stranded.clear(cid) -- (the group's order goes before every call: no stranding of hers stands)
  end
  local defends = may_answer(cid, owned, nums) and defend_errand(cid, e, nums, loop)
  if defends or clear_errand(cid, c, e, nums, loop) then
    return true
  end
  if not rec or rec.state == "aside" then
    return false
  end
  loop.leave(cid, e, "errand done")
  return true
end

function M.joins(cid, e, rec, shared, nums, loop)
  local goal = shared.goal
  if not goal or (nest_clear.owns(cid) and not nest_clear.gathers(cid)) then
    return false
  elseif not goal.turret and rule.in_reach(e, shared.units, nums, threat.LOOK_TICKS) then
    return false -- (to a turret she goes on, firing: in the open the fight is not the one reckoned)
  end
  local ahead = u.distance(e.position, goal) > goal.spread + u.ARRIVE
  return ahead and (goal.turret or gives_way(rec) or rec.state == "flee") and goes(cid, e, goal, loop)
end

-- Whether her clearing goes on at once after a fight of hers (`rec`, her loop's record) none of whose
-- units is left: in its nest's fight, also in the reach of a worm her technique had led her into: her next
-- step there -- on with it, or out to heal -- is the order's (nest_fight), off it by a flight she would end
-- the whole group's attack.
function M.goes_on(cid, rec)
  return rec ~= nil and rec.state == "engage" and nest_clear.fights_nest(cid)
end

-- Whether she walks on by `group`, one she kills, on her errand of the defence -- under way, whatever
-- its goal, or to any goal past a group left alone (combat_engage_rule.left_alone): on that way a
-- fight starts only in her reach (begun from farther she would only circle it), or once she is at her
-- goal's place with a unit of it in her SIGHT; a group beyond that never ends the errand, which would
-- only begin again at her next look.
function M.walks_by(cid, c, e, rec, group, nums, loop)
  if rule.in_reach(e, group, nums, threat.LOOK_TICKS) then
    return false
  end
  local on = rule.left_alone(cid, rec, e, group, nums, threat.LOOK_TICKS)
  if rec ~= nil then
    on = rec.state == "defend"
      and (on or not threat.sighted(group) or defend.nears(cid, e))
  end
  return on and M.run(cid, c, e, rec, nums, loop)
end

return M
