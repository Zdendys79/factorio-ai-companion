-- A clearing ordered to the companions (factorio-ai docs/combat.md 3.5; P28: they destroy the enemies' bases
-- together): commands/nest_clear.lua's command gives it, its steps carry it out.
--
-- Why: who goes, on which way and with what is settled before anyone leaves her work: an order that ends on
-- its walk cost every companion her time for nothing.
-- What:
-- - order(x, y, was, keep): the nest at (x, y) ordered to every companion (nest_safety.members) when the
--   group is safe there, else why not and what a member lacks -- "alone: ..." (nest_gather.alone), "far: ..."
--   (a member far off the base whose way to the gather point is not safe: no kit made for her), "gun: ...",
--   "arms: ...",
--   "unwinnable: ...", "ammo: ...", "unarmed: #cid", "busy: ..." / past its bound "unsafe: ..." (a member not
--   safe: nest_gather.busy), "peaceful", "no nest", "no companion", and the way there judged first
--   (commands/nest_approach.lua: "no gather point: ...", "barred: ...", "gather: ...").
--   What the fight takes is asked at once of every member, fight_kit's share of it: her whole kit, counted
--   once. The group goes when that kit is whole in its hands, or the whole kit of the enemies there now where
--   they became fewer, and not before: while a part is missing the refusal names it, what was taken of it
--   since too (arms_asks.missing). A nest that bred meanwhile asks for nothing more while the bare fight, the
--   births counted, is won with it. The kit is counted anew, told with the old number and the new one, only
--   when that fight is lost (or no item wins any more), a member fell or joined, their arms got better
--   (nest_spent.better: other magazines, fewer of them) or its order was given (arms_asks.used);
--   `was`: the order planned anew (nest_clear): its nest sought by a structure of it that stands, its
--   members, in the fight already, waited for by nobody, and judged by the bare fight, for its kit is part
--   spent (fight_kit) -- but one lost for want of rounds (was.whole) for the whole kit of the next order.
--   `keep`: the target that goes before it, its kit being made (arms_asks' target): a fight that would use
--   up what the members hold for it is refused "kept: ..." -- the turrets come back with them;
-- - order_camp(x, y, was, keep): the camp holding (x, y) (roam_book: a group fled from again and again on
--   one place) ordered so, the units of every camp her walk and fight will see (roam_book.met_on) judged
--   against their guns and ammo (nest_camp_judge.judge) -- never a camp with a seen nest in its danger;
-- - plan(x, y, was): the clearing of the nest at (x, y) before the judge: {group, surface, members, parts,
--   base, gather, turn} -- or nil and why (no companion, peaceful, no nest); `why` also with the plan when no
--   gather point can be had (nest_approach.site) or no member has a way to it; its ways in plan.ways, the
--   members with none in plan.cannot and their reason in plan.way_why;
-- - goes_for(surface, rec): whether the camp of the record `rec` (roam_book) is being cleared by an order, or
--   would be won by one given now (the order's own rule for its kit; a wound heals first): the step it
--   holds waits for that fight (commands/camp_hold.lua, commands/task_pool.lua), else it is refused;
-- - orders(): the open orders, storage.nest_clear[cid] = the group's order {x, y, units, members, phase,
--   gather, turn, left, acts, stretch, deadline, killed, again, earlier, first (it was planned anew and
--   nothing fell since; what fell for the orders before it; the tick the first of them was given), technique,
--   backline, placed, near, reckoned, lesson} (one table, every member's key).
local nest_book = require("commands.nest_book")
local clear_progress = require("commands.clear_progress")
local fight_kit = require("commands.fight_kit")
local camps = require("commands.nest_camp_judge")
local camp_stand = require("commands.camp_stand")
local safety = require("commands.nest_safety")
local ArmsKeep = require("commands.arms_keep")
local arms_asks = require("commands.arms_asks")
local combat_log = require("commands.combat_log")
local turrets_left = require("commands.nest_turret_left")
local gathering = require("commands.nest_gather")
local approach = require("commands.nest_approach")
local roam_book = require("commands.roam_book")
local place = require("commands.nest_backline_place")
local spent = require("commands.nest_spent")
local reckoning = require("commands.nest_reckoning")
local strengths = require("commands.nest_strength")

local M = {}

function M.orders()
  storage.nest_clear = storage.nest_clear or {}
  return storage.nest_clear
end

-- The record of a structure of `order` that stands, or nil.
local function standing_part(order)
  for _, rec in ipairs(order.parts) do
    if order.units[rec.unit] and nest_book.entity_of(rec.unit) then
      return rec
    end
  end
  return nil
end

-- Whether the order planned after `was` (nil: none) waits until every member is safe: not one planned anew in
-- its own fight.
local function waits_for_safety(was)
  return not was or was.paused ~= nil
end

-- Whether the order planned after `was` (nil: none) starts with its whole kit (module header: order).
local function takes_whole_kit(was)
  return not was or was.whole == true
end

function M.plan(x, y, was)
  local group = safety.members()
  local first = group[1]
  if not first then
    return nil, "no companion"
  end
  local surface = first.e.surface
  if surface.peaceful_mode then
    return nil, "peaceful"
  end
  local members = nest_book.members(surface.index, was and standing_part(was) or { x = x, y = y })
  if not members then
    return nil, "no nest"
  end
  local parts = gathering.parts_of(first.e, members)
  local base = first.e.force.get_spawn_position(surface)
  local plan = { group = group, surface = surface, si = surface.index, members = members, parts = parts }
  plan.x, plan.y, plan.base = x, y, base
  local way, why = approach.site(plan, group)
  if not way then
    return plan, why
  end
  plan.ways, plan.cannot, plan.way_why = way.ways, way.cannot, way.why
  return plan, #plan.cannot == #group and plan.way_why or nil
end

-- The order `order` given to every member of `group` with their ways (`ways`: cid -> waypoints,
-- nest_gather.ways), its first stretch begun; true. (What its fight takes of them stays theirs till the
-- target is gone, the next order's kit is counted anew: arms_asks.used.)
local function start(order, group, about, ways)
  order.ways = {}
  for _, m in ipairs(group) do
    order.members[m.cid] = true
    order.ways[m.cid] = ways[m.cid]
    M.orders()[m.cid] = order
    combat_log.change(m.cid, m.e, "clear", about, "ordered")
  end
  order.started = game.tick
  arms_asks.used(order.camp and { camp = order.camp.id } or { units = order.units })
  clear_progress.idle(order, false)
  return true
end

-- What a member has of an item for the attack on `target`, as its judge counts it (nest_safety.held; the
-- turrets of a camp's: camp_stand.holds): with the turrets of hers an earlier order left standing there.
local function held_for(target)
  local left = target.units and turrets_left.standing(target.units) or {}
  return function(m, item)
    if item ~= arms_asks.TURRET then
      return safety.held(m, item)
    elseif target.camp then
      return camp_stand.holds(m)
    end
    local count = safety.held(m, item)
    for _, rec in ipairs(left) do
      count = count + (rec.holder == m.cid and 1 or 0)
    end
    return count
  end
end

-- The kit booked for `target` and the arms `group` has now, or nil.
local function booked_kit(target, group)
  local kit = not safety.unarmed(group) and arms_asks.fixed(target, group) or nil
  return kit and not spent.better(kit.arms, group) and kit or nil
end

-- The answers of `judge(group, whole)` for an attack of `group` on `target` (arms_asks') with its whole kit
-- (module header: order), after whether the kit booked for it stands: false, none did, or it is outgrown, or
-- no item wins the fight any more.
local function with_whole_kit(target, group, judge)
  local kit, lacks, need = booked_kit(target, group), nil, nil
  if kit then
    lacks, need = arms_asks.missing(kit, group, held_for(target))
  end
  local now = lacks and arms_asks.apart(group) or group
  local why, first, second, third = judge(now, true)
  if not (kit and why) then
    return kit ~= nil, why, first, second, third
  elseif lacks and arms_asks.asks_none(now) then
    arms_asks.none(group)
    return false, why, first, second, third
  elseif lacks then
    return true, lacks, need
  end
  local fighters = arms_asks.apart(group)
  local lost, more, technique, backline = judge(fighters, false)
  if lost and more then -- (what serves of her magazines loses the bare fight: the booked kit is made whole)
    if arms_asks.missing(kit, arms_asks.apart(group), held_for(target), true) then
      return true, arms_asks.missing(kit, group, held_for(target), true)
    end
  end
  if lost and (more or arms_asks.asks_none(fighters)) then
    return false, why, first, second, third
  end
  return true, lost, more, technique, backline
end

-- What each of `group` has for the kit booked for `target` noted, or (not `stands`) a kit counted anew for
-- it: what its fight just judged asks, for the arms they have (`whole`: her whole kit; else the bare
-- fight's).
local function book_kit(target, group, stands, whole)
  if stands then
    return ArmsKeep.note_hands(group)
  end
  local before = arms_asks.in_words(arms_asks.booked(target, group))
  -- (counted for the arms it asks too: those made make it no new one)
  local arms = whole and not safety.unarmed(group) and spent.arms(group.armed or group)
  ArmsKeep.note_asks(target, group, arms)
  local now = arms_asks.in_words(arms_asks.booked(target, group))
  if before ~= "" and now ~= before then
    local text = "[ai-companion] clearing: tick=%d the kit for (%.0f,%.0f) counted anew: %s (before: %s)"
    log(string.format(text, game.tick, target.x, target.y, now ~= "" and now or "none", before))
  end
end

-- The judge of an order for `target` (arms_asks') planned after `was` (nil: none), as nest_gather.party asks
-- it (`target`: with its place {x, y}): `judge(group, whole)` -- nil and its answers, or why not and what a
-- member lacks -- with what it asks of each booked.
local function by_kit(target, was, judge)
  local whole = takes_whole_kit(was)
  return function(group)
    local answers = whole and table.pack(with_whole_kit(target, group, judge))
      or table.pack(false, judge(group, false))
    book_kit(target, group, answers[1], whole)
    return table.unpack(answers, 2, answers.n)
  end
end

-- What the judged `group` holds for the nearer target `keep` (nil: none), as why this fight does not go.
local function kept_for(keep, group)
  local spends = keep and arms_asks.spends(keep, group)
  return spends and "kept: " .. spends or nil
end

function M.order(x, y, was, keep)
  local plan, refused = M.plan(x, y, was)
  if refused or not plan then
    return nil, approach.refused(plan, refused) -- (before the judge: no kit for one who cannot come)
  end
  local parts, gather = plan.parts, plan.gather
  local area = gathering.nest_area(parts, x, y)
  local busy = waits_for_safety(was) and gathering.busy(plan.group, area)
  if busy then
    return nil, busy -- (it waits until every member is safe)
  end
  local evo = game.forces.enemy.get_evolution_factor(plan.surface)
  local judge = by_kit({ units = nest_book.units_of(plan.members), x = x, y = y }, was, function(group, whole)
    return safety.judge(group, parts, evo, gather, area, whole)
  end)
  local party, why, technique, backline =
    gathering.party(plan.group, plan.ways, plan.cannot, plan.way_why, judge)
  if not party then
    return nil, approach.refused(plan, why), technique -- (its third value: what a member lacks)
  end
  local order = { x = x, y = y, si = plan.si, base = plan.base, gather = gather, turn = plan.turn,
    units = nest_book.units_of(parts), parts = parts, left = #parts, members = {}, phase = "gather",
    technique = technique, backline = backline }
  local barred = kept_for(keep, party.group) or approach.onward(order, party.group)
  if barred then
    return nil, barred
  end
  reckoning.reckon(order, party.group, parts, evo, area)
  order.placed = turrets_left.adopt(order.units) -- (an earlier order's turrets on this nest)
  place.adopted(order)
  local about = string.format("nest=(%.0f,%.0f) parts=%d", x, y, #parts)
  return start(order, party.group, about, party.ways)
end

-- Why `camp` (a row of roam_book.camps) on `surface` is no camp's order, or nil: a seen nest lies in its
-- danger (its units stand under the nest's worms: a camp's stands cannot reach them).
function M.in_nest(surface, camp)
  local nest = nest_book.within(surface.index, camp, function()
    return camp.radius
  end, camp.radius)
  local why = "the camp lies in the nest of %s at (%.0f,%.0f): cleared as that nest"
  return nest and string.format(why, nest.name, nest.x, nest.y) or nil
end

-- The judge of an order of `camp` against its units `names` (name -> count) at the strength they proved
-- (nest_camp_judge.judge: why `members` do not win it, and what they lack or the plan of the fight);
-- `whole`: with its whole kit in hand.
local function camp_judge(camp, names)
  local proved, strength = strengths.names(camp, names)
  return function(members, whole)
    return camps.judge(members, proved, whole and fight_kit.over(strength) or 1)
  end
end

function M.goes_for(surface, rec)
  local camp = roam_book.camp_of(roam_book.id_of(rec))
  if not camp then
    return false -- (a group on its way or fled from is no camp: nobody goes to clear it)
  elseif rec.fought then
    return true
  end
  local group = safety.members()
  if M.in_nest(surface, camp) or gathering.alone(group) then
    return false
  end
  local _, why = with_whole_kit({ camp = camp.id }, group, camp_judge(camp, camp.names))
  return why == nil or why:sub(1, 5) == "busy:"
end

-- The order of the camp `camp` (a row of roam_book.camps) on `surface`, before its gather point and its
-- judge.
function M.of_camp(surface, camp, base)
  return { x = camp.x, y = camp.y, units = {}, members = {}, phase = "gather", left = 0, parts = {},
    si = surface.index, base = base,
    camp = { id = camp.id, x = camp.x, y = camp.y, radius = camp.radius } }
end

-- The camp's `order` reckons with `count` units (`names`: name -> count) that `group` beats by `plan`
-- (nest_camp_judge.judge's), and with what losing that fight would teach.
function M.reckon_camp(order, group, names, count, plan)
  order.camp.units = count
  order.on_loss = strengths.lesson(order, group, 0, { live = count, booked = 0, names = names }, plan.turrets)
  order.on_dry = camps.dry(group, names, plan)
end

-- The camp's `order` given to `group` by `ways` against those units (reckon_camp); true.
function M.start_camp(order, group, ways, names, count, plan)
  M.reckon_camp(order, group, names, count, plan)
  roam_book.fight(order.si, order.camp, true)
  return start(order, group, string.format("camp=(%.0f,%.0f) units=%d", order.x, order.y, count), ways)
end

function M.order_camp(x, y, was, keep)
  local group = safety.members()
  local first = group[1]
  if not first then
    return nil, "no companion"
  end
  local surface = first.e.surface
  local camp = roam_book.camp_at(surface.index, { x = x, y = y })
  if surface.peaceful_mode or not camp then
    return nil, surface.peaceful_mode and "peaceful" or "no camp"
  end
  local inside = M.in_nest(surface, camp)
  if inside then
    return nil, inside
  end
  local busy = waits_for_safety(was) and gathering.busy(group, camp)
  if busy then
    return nil, busy -- (it waits until every member is safe)
  end
  local order = M.of_camp(surface, camp, first.e.force.get_spawn_position(surface))
  local way, barred = approach.site(order, group)
  if not way then
    return nil, approach.refused(order, barred)
  end
  local names, count = roam_book.met_on(surface.index, order.gather, camp) -- (what her look will count)
  -- (`need`: what a member lacks, or the plan of the fight they win)
  local judge = by_kit({ camp = order.camp.id, x = x, y = y }, was, camp_judge(order.camp, names))
  local coming, why, need = gathering.party(group, way.ways, way.cannot, way.why, judge)
  if not coming then
    return nil, why, need
  end
  local kept = kept_for(keep, coming.group)
  if kept then
    return nil, kept
  end
  return M.start_camp(order, coming.group, coming.ways, names, count, need)
end

return M
