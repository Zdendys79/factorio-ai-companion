-- A clearing order's fight, a member's move in it (factorio-ai docs/combat.md 3.5; P28, his words:
-- the companions shoot the units from a safe distance, trigger them in the nest and come back to the
-- backline, whose turrets kill them; a spawner left alone goes on making units; every companion shoots
-- at the same structure) -- for commands/nest_clear.lua.
--
-- Why: one shared target at a time kills each structure soonest. From the armed backline the companions go at
-- the structures at once and fight the units where they meet them, for a nest breeds while its units are
-- lured (docs/combat.md 7). Only grenades thrown at a worm from the edge of its range, each with a way out
-- and a heal after it, take longer than a crowd at her heels leaves her: there the units are lured to the
-- turrets first.
-- What:
-- - pauses(order): whether a member of the order heals now, in her loop or first at its home (heal_first);
--   supplied(order, cid): whether member `cid`, out of rounds, gets those another one holds (nest_supply);
-- - move(order, cid, e, nums): her next move in the fight phase of nest_clear's step -- beside the others at
--   the point commands/nest_together.lua meets at, while one of them is busy with work of her own (WORK) or
--   they are parted -- but at the side of one who flees with no round left (to_unarmed); with no round left
--   herself (`nums` nil) while a structure stands she takes a loaded turret of hers inside the nest back,
--   else at the home the magazines another member holds, else any loaded turret placed for the order, round
--   the nest where the straight way to it leads into a worm's reach (rearmed): the attack ends for want of
--   rounds only when the group has none (P28);
--   with no structure standing she picks up her turrets (nest_backline_place.pickup), else stands;
--   below the reserve (or what leaving the worms' ranges may cost: worm_toll) she flees: in a worm's range
--   before any rest or fetch, out of every range from the attack alone (her heal at the home is no danger);
--   healed first out of the target's reach, or in a worm's when a fight broke her steps off, once her health
--   does not cover her next go at it (nest_worm_fight.goes_from), then to HEAL_SHARE (at the home; not
--   healed within combat_threat.heal_ticks, the order ends: the units keep her from healing);
--   a rest -- a heal, a wait for a member, a walk to the others -- is taken off the worms' reach, one at the
--   home round the nest, or on the spot where no way out of their reach is free (rest_way);
--   "units": the lure (nest_lure) -- healed first wherever she stands, begun by every member together from
--   the backline's home (muster); her walk to the group's shortest gun's range of the live unit nearest the
--   backline, on its line towards the backline's home and off every standing worm's keep-off, her way there
--   too; her combat loop then shoots and flees to the backline's turrets (combat_loop decide: `luring`);
--   round after round while each leaves fewer units, then over for good: those that stay are fought where
--   they meet her;
--   off the lure -- between its rounds, and where there is none -- her turrets inside the nest placed first
--   (nest_backline_place, forward: a spot that fails is dropped, never the order's end), then a damaged
--   backline turret off every danger repaired by a member holding a pack (nest_backline_repair), and with the
--   whole line empty and no member's magazines for it a loaded turret inside the nest taken back;
--   "worms" and "spawners": the target is the one nearest the backline's home (the gather point with none),
--   every member at the same one; a worm by its technique (nest_worm_fight), false and why when it has none;
--   a spawner from wherever her gun reaches it, her walk's goal its range less her walk's arrival;
--   a camp's order: commands/nest_camp_fight.lua;
-- - meets(order, worms): `worms` (records) joined the nest in the fight: one whose reach a member stands in
--   is her fight from then on -- her loop would flee it look by look before her technique's first step;
--   Each move names its `kind` (lure, muster, way home, heal, held for #N ...): what her loop tells of it;
-- - stage, rushes, lured, units_of, left, at_home, target: what of the nest stands (commands/nest_stage.lua).
local u = require("commands.init")
local camp_fight = require("commands.nest_camp_fight")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local toll = require("commands.worm_toll")
local worm_fight = require("commands.nest_worm_fight")
local lures = require("commands.nest_lure")
local stages = require("commands.nest_stage")
local longer = require("commands.nest_backline_longer")
local place = require("commands.nest_backline_place")
local backline_way = require("commands.nest_backline_way")
local home_way = require("commands.nest_way_home")
local rearm = require("commands.nest_backline_rearm")
local repair = require("commands.nest_backline_repair")
local strengths = require("commands.nest_strength")
local supply = require("commands.nest_supply")
local together = require("commands.nest_together")

local M = {}

M.stage, M.rushes, M.lured, M.units_of = stages.stage, stages.rushes, stages.lured, stages.units_of
M.left, M.at_home, M.target = stages.left, stages.at_home, stages.target
local home_of, worm_bodies = stages.home_of, stages.worm_bodies

-- the kinds of her moves that are work of her own, for which the others come home and wait: none is left
-- alone at it, none fights without her (P28) -- a turret inside the nest, set or taken back, is part of the
-- attack
local WORK = { heal = true, refill = true, repair = true, ["magazines for another"] = true,
  ["magazines from a turret"] = true }

-- `move` (nil or false: none) told as `kind`.
local function as(kind, move)
  if move then
    move.kind = kind
  end
  return move
end

-- Her move to the home of `order`, round every other nest on her way: stood at once there.
local function go_home(order, cid, e)
  local home = home_of(order)
  if u.distance(e.position, home) <= u.ARRIVE then
    return { stand = true }
  end
  return home_way.off_others(order, cid, e, { walk = home }, worm_bodies(order))
end

-- Whether member `cid`'s heal at the home (heal_first) still runs: marked at her last look.
local function heals_first(order, cid)
  local mark = order.unhealed and order.unhealed[cid]
  return mark ~= nil and game.tick - mark.last <= threat.LOOK_TICKS
end

-- Her move while the attack waits for her heal (module header): her health below `least`, or her heal begun
-- and not at its end (HEAL_SHARE), back at the order's home to heal there; else nil (and its start
-- forgotten). Not healed within her heal's time (combat_threat.heal_ticks: the units keep her from it) over
-- an unbroken run of her looks -- a look passed without this move (a flight, another stage) starts it afresh
-- --, false and why: the order cannot go on.
local function heal_first(order, cid, e, least)
  order.unhealed = order.unhealed or {}
  local begun = heals_first(order, cid)
  if e.health >= (begun and threat.HEAL_SHARE * e.max_health or least) then
    order.unhealed[cid] = nil
    return nil
  end
  local mark = begun and order.unhealed[cid] or { since = game.tick }
  mark.last = game.tick
  order.unhealed[cid] = mark
  local ticks, share = game.tick - mark.since, math.floor(100 * e.health / e.max_health)
  if ticks > threat.heal_ticks(e) then
    local text = "the units keep #%d from healing (%d %% of her health after %d ticks)"
    return false, strengths.note(order) .. string.format(text, cid, share, ticks)
  end
  return as("heal", go_home(order, cid, e))
end

function M.pauses(order)
  for cid in pairs(order.members) do
    local rec = storage.combat_loop and storage.combat_loop[cid]
    if rec and rec.state == "heal" or heals_first(order, cid) then
      return true
    end
  end
  return false
end

function M.supplied(order, cid)
  return supply.supplied(order, cid, home_of(order))
end

-- Her move beside the others (module header; `target`: the structure attacked, nil at a camp), or nil: the
-- attack goes on.
local function beside(order, cid, e, target)
  local other, does = together.waits_for(order, cid)
  if other then
    return as(string.format("held for #%s (%s)", tostring(other), does), go_home(order, cid, e))
  end
  local meet = order.meet
  if not meet or meet.busy or together.goes_on(order, cid, e)
    or (target and worm_fight.goes_in(order, cid, e, target.entity)) then
    return nil -- (`busy`: her own work, done)
  elseif meet.home then
    return as("to the others", go_home(order, cid, e))
  elseif u.distance(e.position, meet) <= u.ARRIVE then
    return as("to the others", { stand = true })
  end
  local walk = { walk = { x = meet.x, y = meet.y }, meets = true }
  return as("to the others", home_way.off_others(order, cid, e, walk, worm_bodies(order)))
end

-- Her technique's step `move` round the worm `target` booked, `off` tiles off it (`was`: the last one, her
-- place read at this look: nest_clear_reads.fought_worm, whether the worm's spit is the technique's own):
-- `line` a move that keeps one direction, a walk, or none; `moving` the last look that found her moved.
local function book_step(order, cid, e, target, off, was, move)
  local q, line = target.entity.position, (move.walk or move.stand) ~= nil
  local read = was and was.tick == game.tick
  local moving = read and was.moving or nil
  if not (read or line) then
    moving = game.tick
  end
  order.technique_step[cid] = { unit = target.entity.unit_number, x = q.x, y = q.y, off = off, line = line,
    at = { x = e.position.x, y = e.position.y }, tick = game.tick, booked = game.tick, moving = moving }
end

function M.meets(order, worms)
  order.technique_step = order.technique_step or {}
  for cid in pairs(order.members) do
    local e = u.body(cid)
    for _, worm in ipairs(e and worms or {}) do
      local off, entity = u.distance(e.position, worm), nest_book.entity_of(worm.unit)
      if entity and off <= threat.structure_reach(worm.name, e) then
        book_step(order, cid, e, { entity = entity }, off, nil, { stand = true })
      end
    end
  end
end

-- Her move at a structure (a spawner, or a worm by its technique; `was`: her last look's step round it):
-- false and why when the order cannot go on.
local function at_structure(order, cid, e, target, nums, was)
  local move, why = worm_fight.move(order, cid, e, target, nums)
  if move == false then
    return move, why
  elseif move ~= nil then
    book_step(order, cid, e, target, worm_fight.stand_off(order, e, nums), was, move)
    return move, why
  end
  if target.distance <= nums.range then
    return { target = target.entity }
  end
  -- (her walk may end anywhere within its arrival of its goal: within her gun's range all the same)
  return { walk = u.toward(target.entity.position, e.position, nums.range - u.ARRIVE) }
end

-- The health her body `e` goes on in the attack on `target` from without a heal first: healed (HEAL_SHARE) in
-- the lure (`units`), wherever she stands; what her next go takes with the `nums` of her gun and armour
-- (nest_worm_fight.goes_from) out of the target's reach, or in a worm's when a fight with units broke her
-- technique's steps off (`was`: her last one), until she is out of it; nil: she is in the midst of a go.
local function goes_on_from(order, cid, e, nums, units, target, was)
  if units then
    return threat.HEAL_SHARE * e.max_health
  elseif target.distance <= threat.structure_reach(target.entity.name, e) then
    local broken = heals_first(order, cid) or not (was and game.tick - (was.booked or 0) <= threat.LOOK_TICKS)
    if target.entity.type ~= "turret" or not broken then
      return nil
    end
  end
  return worm_fight.goes_from(order, e, nums, target.entity)
end

-- Her step out of the worms' reach, booked as the attacked one's fight; nil out of it or let be (leave).
local function out_of_reach(order, cid, e, target, was)
  local out = worm_fight.leave(order, cid, e, target.entity)
  if out then
    book_step(order, cid, e, target, target.distance + worm_fight.clear_of(e, target.entity), was, out)
  end
  return out
end

-- Her rest `move` off the worms' reach: a walk that enters one's keep-off is not begun, she waits where she
-- is. It would be a danger fled, the end of the whole group's attack.
local function off_worms(order, e, move)
  return move.walk and backline_way.crosses(order, e, move.walk) and { stand = true } or move
end

-- The tiles her body `e` keeps off a worm on her ways, as nest_way_home asks them.
local function clear_for(e)
  return function(worm)
    return worm_fight.clear_of(e, worm)
  end
end

-- Her walk to the backline's home before a round or for a rest, off the nest's standing worms; nil with no
-- way in time.
local function way_home(order, cid, e)
  return home_way.move(order, cid, e, worm_bodies(order), clear_for(e))
end

-- Her rest where the worms let her be (nest_worm_fight.leave: she stands in the keep-off of one, out of every
-- range, and no way out is free): `move`, or none for a rest at `home` -- a walk there would lead through a
-- range. Booked as the attacked one's fight, else her loop flees that worm at its next look, the end of the
-- whole group's attack; yet no step of her technique: hurt she heals before she goes in (goes_on_from).
local function let_be(order, cid, e, target, move, home, was)
  local rest = home and { stand = true } or move
  -- (as far off as takes in every worm whose keep-off holds her here, one behind her too)
  book_step(order, cid, e, target, target.distance + worm_fight.clear_of(e, target.entity), was, rest)
  order.technique_step[cid].booked = nil
  return rest
end

-- Her rest `move`, off the worms' reach: out of it by her steps, then home round the nest where a backline
-- has one -- a stand on the nest's far side, the straight way home crossing it, let its units gather on her
-- alone --, but a walk to where the members meet (`meets`): straight there; else off_worms; with no way out
-- of it let_be.
-- Each rest's way has a time of its own (order.rest_look: her last look at rest).
local function rest_way(order, cid, e, target, move, was)
  order.rest_look = order.rest_look or {}
  local last = order.rest_look[cid]
  order.rest_look[cid] = game.tick
  local homeward = order.backline and move.walk and not move.meets
  if order.backline and not (homeward and last and game.tick - last <= 2 * threat.LOOK_TICKS) then
    home_way.done(order, cid)
  end
  local way = homeward and way_home(order, cid, e)
  local out = out_of_reach(order, cid, e, target, was)
  if out then
    return out
  end
  local rest = way or off_worms(order, e, move)
  if target.entity.type == "turret" and order.worm_state[cid].way then
    return let_be(order, cid, e, target, rest, move.walk == home_of(order), was)
  end
  return rest
end

-- A rest of hers that is over closed: the next round's way home has its own time.
local function rest_over(order, cid)
  if order.rest_look and order.rest_look[cid] then
    order.rest_look[cid] = nil
    home_way.done(order, cid)
  end
end

-- Her move while the backline is to hold more magazines for the units the order reckons with now: home round
-- the nest, the turrets she adds to it set there (nest_backline_longer), then hers one by one; nil with none
-- of hers to load, or no way to it; false and why when the line cannot be made as long as the nest takes.
local function load_first(order, cid, e, target, was)
  local stage = rearm.loading(order, cid)
  if stage == "home" and not place.by_home(order, e) then
    local move = rest_way(order, cid, e, target, { walk = order.backline.home }, was)
    if not move.stand then
      return as("home to load", move)
    end
    rearm.loaded(order, cid) -- (no way home is free: she loads none)
    return nil
  elseif stage == "home" then
    rearm.at_home(order, cid)
    local why = longer.set(order, cid, e)
    if why then
      return false, why
    end
  end
  return stage and as("load", rearm.load(order, cid, e)) or nil
end

-- Her work on the backline's turrets off every danger: magazines where none stands armed (the attack counts
-- on one: nest_clear_reads.expects), else a repair; nil: none.
local function mending(order, cid, e)
  return as("refill", not place.armed(order) and rearm.refill(order, cid, e, false) or nil)
    or as("repair", repair.move(order, cid, e, repair.damaged(order, e)))
end

-- Her work at the home while the attack rests for the others: her magazines for one who has none, else -- not
-- in the lure (`units`) -- the backline's turrets; nil: none; false and why when the order cannot go on.
local function work_meanwhile(order, cid, e, units)
  local move, why = supply.give(order, cid, e, home_of(order))
  if move ~= nil then
    return as("magazines for another", move), why
  end
  return order.backline and not units and mending(order, cid, e) or nil
end

-- Her walk to a member who flees with no round left: held at the home she would leave her to the units that
-- keep her from it; nil with none, or a danger on the way there.
local function to_unarmed(order, cid, e)
  local other, goal = together.out_of_rounds(order, cid, e)
  return other and as("to #" .. other .. ", who has no round left", backline_way.safe_walk(order, e, goal))
end

-- Her move while the attack on `target` rests: healed first where her health does not do (goes_on_from,
-- heal_first), her turrets loaded (load_first), then beside one with no round left (to_unarmed), else beside
-- the others, at work on the turrets meanwhile, in either off the worms' reach (`was`: her last look's step);
-- or nil (false and why: the order cannot go on).
local function rests(order, cid, e, nums, units, target, was)
  local least, move, why = goes_on_from(order, cid, e, nums, units, target, was), nil, nil
  if least then
    move, why = heal_first(order, cid, e, least)
  end
  if move == nil then
    move, why = load_first(order, cid, e, target, was)
    if move ~= nil then
      return move, why
    end
  end
  local helps = move == nil and to_unarmed(order, cid, e)
  if helps then
    return helps
  end
  local rest = move == nil and beside(order, cid, e, target)
  if rest then
    local work, refused = work_meanwhile(order, cid, e, units)
    if work ~= nil then
      return work and out_of_reach(order, cid, e, target, was) or work, refused
    end
    move = rest
  end
  return move and as(move.kind, rest_way(order, cid, e, target, move, was)) or move, why
end

-- Whether every other member of `order` than `cid` is at the backline's home or out in the lure already.
local function others_ready(order, cid)
  for other in pairs(order.members) do
    local body, rec = other ~= cid and u.body(other), lures.under_way(order, other)
    if body and not (rec and rec.out or place.at_backline(order, body)) then
      return false
    end
  end
  return true
end

-- Her move before a lure begins: home, round the arc, and there till the others are ready -- one who set
-- out alone, from where her last flight ended, met the whole nest without the other and with no turret
-- behind her; nil once it begins (`own`.out: her record, nest_lure), or when no way leads home
-- (nest_way_home: she counts as out, the others wait for her no longer; `rest`: next_round).
local function muster(order, cid, e, own, rest)
  if not place.armed(order) then
    -- (the other member fills hers: no lure before one stands armed)
    return as("muster (no turret armed)", rest(go_home(order, cid, e)))
  elseif own.out then
    return nil
  elseif not place.at_backline(order, e) then
    local move = way_home(order, cid, e)
    return move and as("way home", rest(move)) or nil
  end
  home_way.done(order, cid)
  return not others_ready(order, cid) and as("muster", go_home(order, cid, e)) or nil
end

-- Her move while `units` are lured: her turrets that shot their magazines off filled again, then the lure;
-- nil once that is over; false and why when the order cannot go on. `rest`(move): a move of hers in no
-- attack, off the worms' reach.
local function next_round(order, cid, e, nums, units, rest)
  local rec, fought = lures.look(order, cid)
  local move, why
  if order.backline then
    move, why = rearm.refill(order, cid, e, fought)
    if move == false and place.armed(order) then
      move, why = nil, nil -- (no way to one of them: the others are refuge enough)
    end
  end
  if move or (rec.shot and place.at_backline(order, e)) then
    rec.out, rec.shot = nil, nil
  end
  if move ~= nil then
    return as("refill", move), why
  end
  move = muster(order, cid, e, rec, rest)
  if move then
    return move
  end
  home_way.done(order, cid)
  if not lures.begins(order, units) then
    return nil
  end
  move = as("lure", lures.move(order, e, nums, units))
  rec.out, rec.shot = true, rec.shot or (move ~= nil and move.target ~= nil)
  return move
end

-- Her move off the lure before she goes at the target: a turret of hers inside the nest, once the backline
-- stands armed, else work on the turrets.
local function turrets_first(order, cid, e)
  local armed = place.armed(order)
  local inside = armed and place.place_move(order, cid, e, true)
  local spent = not armed and not rearm.can_refill(order)
  return as("turret inside", inside or nil)
    or mending(order, cid, e)
    or as("turret inside back", spent and place.pickup(order, cid, e, "loaded") or nil)
end

-- Her move to the home for another member's magazines, and there.
local function fetch_rounds(order, cid, e, target, was)
  return supply.take(order, cid, e, home_of(order))
    or rest_way(order, cid, e, target, go_home(order, cid, e), was)
end

-- Her move with no round left: out of the worms' reach, then a turret of hers inside the nest taken back with
-- its magazines, else another member's magazines, else any loaded turret taken so -- home round the nest
-- first where the straight walk to it leads into a worm's reach, which her steps out of it would only undo
-- --; false and why with none left.
local function rearmed(order, cid, e, target, was)
  local move, kind = out_of_reach(order, cid, e, target, was), "out of a worm's reach"
  if not move then
    move, kind = place.pickup(order, cid, e, "inside"), "turret inside back"
    if not move and M.supplied(order, cid) then
      return as("another's magazines", fetch_rounds(order, cid, e, target, was))
    end
    if not move then
      move, kind = place.pickup(order, cid, e, "loaded"), "magazines from a turret"
    end
    if not move then
      return false, strengths.note(order, true) .. "unarmed: #" .. cid
    elseif move.walk and not home_way.straight(e.position, move.walk, worm_bodies(order), clear_for(e)) then
      move = rest_way(order, cid, e, target, move, was)
    else
      rest_over(order, cid)
    end
  end
  return as(kind, move)
end

-- Her move in the attack on `target`, rested: a round of the lure of `units`, if any, else her turrets first,
-- then the structure; false and why when the order cannot go on.
local function attack_move(order, cid, e, target, nums, units, was)
  local move, why
  if units then
    move, why = next_round(order, cid, e, nums, units, function(rest)
      return out_of_reach(order, cid, e, target, was) or rest
    end)
  else
    home_way.done(order, cid) -- (no lure, or its round is over)
    move = order.backline and turrets_first(order, cid, e) or nil
  end
  if move ~= nil then
    return move, why
  end
  move, why = at_structure(order, cid, e, target, nums, was)
  return as("attack " .. target.entity.name, move), why
end

-- Her move in a camp's order: the magazines of one member brought to another who has none, both at the home;
-- beside the others; else commands/nest_camp_fight.lua. False and why when the order cannot go on.
local function camp_move(order, cid, e, nums)
  local home = home_of(order)
  if not nums then
    return as("another's magazines", supply.take(order, cid, e, home) or go_home(order, cid, e))
  end
  local rest = beside(order, cid, e)
  if not rest then
    return as("camp", camp_fight.move(order, cid, e))
  end
  local move, why = supply.give(order, cid, e, home)
  if move ~= nil then
    return as("magazines for another", move), why
  end
  return rest
end

-- Her next move (module header: move), not booked yet as work of her own.
local function next_move(order, cid, e, nums)
  if order.camp then
    return camp_move(order, cid, e, nums)
  end
  order.technique_step = order.technique_step or {}
  local was = order.technique_step[cid]
  order.technique_step[cid] = nil
  local target = M.target(order, e)
  if not target then
    return as("pick-up", place.pickup(order, cid, e) or { stand = true }) -- (every structure killed)
  end
  local worm_at, leaves_at = toll.hold(e, nums, worm_bodies(order))
  local spent = e.health < leaves_at
  if spent and worm_at then
    return { flee = worm_at } -- (her life before any rest: a worm shoots at her while she heals or waits)
  elseif not nums then
    return rearmed(order, cid, e, target, was)
  end
  local units = M.lured(order)
  local move, why = rests(order, cid, e, nums, units, target, was)
  if move ~= nil then
    return move, why
  end
  rest_over(order, cid)
  if spent then
    return { flee = target.entity.position }
  end
  return attack_move(order, cid, e, target, nums, units, was)
end

function M.move(order, cid, e, nums)
  local move, why = next_move(order, cid, e, nums)
  if move and WORK[move.kind] then
    together.works(order, cid, move.kind)
  elseif move and move.kind == "turret inside" then
    together.sets(order, cid)
  end
  return move, why
end

return M
