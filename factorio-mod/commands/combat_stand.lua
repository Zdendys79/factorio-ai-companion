-- The stand beside her turrets (factorio-ai docs/combat.md 3.4; P28: she fights and flees from
-- large numbers; P6: her own pieces are picked up again).
--
-- Why: a group she cannot kill alone made her flee again and again while she carried gun turrets
-- and magazines -- a player in that spot sets a turret or two down, loads them and fights beside
-- them. Placing what she carries is no cheating.
-- What:
-- - check(cid, e, group, kit, nums, reach): the judge's plan for a stand against `group` now
--   (at a camp she clears -- nest_clear.camp_members -- her part of what the order's own judge plans:
--   nest_camp_judge.judge, camp_stand; so too with the others of an order that still gathers who are there
--   while she holds out: party; and, in no order, where she does not win alone, with whoever is:
--   combat_allies.comers)
--   -- in a flight units faster than her cut off from its refuge, else the stand of its last ground:
--   combat_last_ground.plan --, else, where no flight saves her (she does not escape them, no armed turret of
--   ours is in her flight's reach), in no camp's fight and none of hers set farther off, a whole group
--   or more of them, all here, won or not (unsaved)
--   ({seconds, rounds, magazines, new}: `new` turrets still to set down), or false -- nothing set
--   down (a flight's turn asks it: combat_engage_rule.turns); none in a clearing with a backline
--   (nest_clear.lined: its turrets, set beforehand off the trigger distance, are her refuge once
--   armed) but on that walk, where what comes at them is met with the turrets in their hands; none
--   against a group whose nearest unit does not see her (combat_threat.sees: it does not come to the
--   turrets, which she would leave behind as she walks on, P6); second, for a refusal: its kind (below);
-- - ready(cid, e, group, kit, nums, reach): whether she fights `group` beside her turrets now --
--   check's plan carried out (commands/combat_loop.lua's decide, when she cannot kill the group
--   alone). Her turrets of this
--   fight within `reach` of her are counted; while the judge (commands/combat_stand_judge.lua)
--   refuses, one more she carries is counted, up to MAX_TURRETS less the fight's turrets standing
--   farther off; the first count it passes is set down -- every new turret's spot found first
--   (none set down unless all are): free ground within `reach` of her, on her side away from the
--   group's centre (off the units' way to her), off every seen nest's danger, SPOT_GAP apart in a row,
--   where the row has no room for all of them wherever there is some --
--   and loaded from her magazines as real stacks (commands/turret_place.lua: her main inventory
--   first, then her ammo slot), a turret of hers beside her below its share of the fight topped
--   up the same way, the stand logged ("[combat] #cid stand") -- and while the judge refuses it, one that
--   fires its last magazine given the next: empty it helps nobody (keep_firing). Every refusal
--   is logged once a fight with its reason ("[combat] #cid stand-refused": no turret carried, her
--   ammo not a turret's, the judge's "gun", "ammo" or "strong", no ground, the fight's turrets
--   spent farther off); second, for a refusal: its kind (check's);
-- - beside(cid, e): the middle {x, y, spread} of her stand's turrets beside her (camp_stand.standing)
--   (`spread`: tiles to the farthest of them), or nil with none: what she fights beside and circles
--   (commands/combat_engage_rule.lua);
-- - wins(cid, e, group, kit, nums): whether `group` falls to her beside gun turrets she carries
--   free, wherever it meets her -- the judge alone, no ground asked, nothing set down (she steps
--   aside from no such group: commands/combat_aside.lua). In an attack on the base rounds that alone keep
--   her from it are asked of her, here and in check (ask_rounds);
-- - party(cid, group): with whom she shares one stand against `group`, she among them: her camp's order's
--   members in its fight, else those of an order that still gathers who come in time (combat_allies.comers,
--   the group's); nil: nobody, the stand is hers alone;
-- - shared(cid): the companions this look's stand was judged with who are to be called to it
--   (combat_allies.rally), or nil;
-- - set_beside(cid, e, group, kit, plan, count): `count` turrets of hers set down beside her as `plan` loads
--   them (check's), at a place a flight ended at (commands/combat_refuge.lua), whose fight it stays:
--   at_refuge(cid);
-- - take_back(cid, e): her order's walk, and a camp's fight, which counts them as hers (camp_stand.holds),
--   go on with what she set down before: her move to the next of her
--   stand's turrets, and her own mining of it; nil once she has them all (one that does not come down, or
--   stands in a danger, is left to her later pick-up: nest_turret_left);
-- - release(cid): her fight over -- its turrets still standing booked for her pick-up
--   (commands/nest_turret_left.lua: her own mining as a task of hers once their place is off every
--   seen nest's and wave's danger, at most its TRIES, then a fault), or in her open camp's order kept by
--   it, for she takes them back before she goes on (nest_clear.keep_turrets); the record dropped -- but
--   before her order's fight kept: she takes them back at once (take_back).
-- storage.combat_stand[cid] = {turrets = {{turret}}, told = {[kind] = true}, refuge = true (set at one),
--   clock = the one of her mining (felling.mine)}
-- Kept for the tick alone: shared's party.
local u = require("commands.init")
local geometry = require("commands.geometry")
local tools = require("commands.combat_tools")
local flight_way = require("commands.combat_flight")
local first_group = require("commands.first_group")
local last_ground = require("commands.combat_last_ground")
local combat_log = require("commands.combat_log")
local spots = require("commands.nest_turret_spots")
local turret_place = require("commands.turret_place")
local turrets_left = require("commands.nest_turret_left")
local judge = require("commands.combat_stand_judge")
local combat_arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local nest_clear = require("commands.nest_clear")
local camp_judge = require("commands.nest_camp_judge")
local camp_stand = require("commands.camp_stand")
local backline = require("commands.nest_backline")
local roam_members = require("commands.roam_members")
local felling = require("commands.felling")
local command_args = require("commands.command_args")
local attack_hot = require("commands.attack_hot")
local Asks = require("commands.arms_asks")
local ArmsKeep = require("commands.arms_keep")

local M = {}

local function stands()
  storage.combat_stand = storage.combat_stand or {}
  return storage.combat_stand
end

-- The refusal `why` of `kind` logged once in her fight; false (she does not stand) and `kind`.
local function refuse(cid, e, st, group, kind, why)
  if not st.told[kind] then
    st.told[kind] = true
    combat_log.change(cid, e, "stand-refused", combat_log.about(group), why)
  end
  return false, kind
end

-- The judge's stand: the healths of `near` and of carried turrets up to `guns`, the rounds in each
-- of `near`.
local function counted(near, guns, turret, ammo)
  local stand = { healths = {}, loads = {} }
  for _, one in ipairs(near) do
    stand.healths[#stand.healths + 1] = one.health
    stand.loads[#stand.loads + 1] = one.get_item_count(ammo) * turret.magazine
  end
  for _ = #near + 1, guns do
    stand.healths[#stand.healths + 1] = turret.health
  end
  return stand
end

-- Whether `at` suits a new turret (module header): within `reach` of her, farther from the group's
-- centre than she is, off every seen nest's danger and free now.
local function suits(e, group, reach, at)
  local p = e.position
  if u.distance(at, p) > reach or u.distance(at, group) <= u.distance(p, group) then
    return false
  end
  return not flight_way.nest_danger(e, at)
    and spots.state(e.surface, e.force, at) == "free"
end

-- `count` spots for new turrets (module header), all found before any is set down, or nil. The
-- search starts SPOT_GAP behind her, then that far to either side in turn, each start a whole
-- tile (a gun turret's centre), at most TRIES x `count` starts (nest_turret_spots.collect); a row with no
-- room for them all: the ground behind her, the nearest first.
local function spots_for(e, group, reach, count)
  local p, gap = e.position, spots.SPOT_GAP
  local dx, dy = geometry.heading(group, p)
  local function place_at(k)
    local side = k * gap
    local start = spots.whole({ x = p.x + dx * gap - dy * side, y = p.y + dy * gap + dx * side })
    return e.surface.find_non_colliding_position(tools.TURRET, start, reach - gap, 1)
  end
  local function fits(at)
    return suits(e, group, reach, at)
  end
  local row = spots.collect(count, {}, gap, place_at, fits)
  if row then
    return row
  end
  local behind = { x = p.x + dx * gap, y = p.y + dy * gap }
  local found = spots.first_of(spots.around(p, behind, reach), count, {}, fits)
  return #found == count and found or nil
end

-- Her turrets beside her topped up to their share (plan.tops), then `new` turrets set down --
-- every spot found first -- and loaded with `magazines` each; true, or a refusal.
local function set_down(cid, e, st, group, kit, plan, new, reach)
  for i, turret in ipairs(plan.near) do
    if plan.tops[i] > 0 then
      turret_place.fill(e, turret, kit.ammo, plan.tops[i])
    end
  end
  if new == 0 then
    return true -- (her turrets stand: she fights on beside them while the judge holds)
  end
  local found = spots_for(e, group, reach, new)
  if not found then
    local why = "no free ground off the units' way within %d tiles for %d turret(s)"
    return refuse(cid, e, st, group, "ground", string.format(why, reach, new))
  end
  for _, at in ipairs(found) do
    local turret, why = turret_place.place(e, at, kit.ammo, plan.magazines)
    if not turret then
      return refuse(cid, e, st, group, "ground", why) -- (the spot was free a moment ago)
    end
    st.turrets[#st.turrets + 1] = { turret = turret }
    combat_log.change(
      cid,
      e,
      "stand",
      string.format("turret=(%.1f,%.1f) magazines=%d", at.x, at.y, plan.magazines),
      plan.why
        or string.format("%d units fall in %.1f s to her and her turrets", #group.units, plan.seconds)
    )
  end
  return true
end

-- Her part of the stand she shares with `members` (party) against `group`'s
-- units: what the order's own judge plans for her (nest_camp_judge.judge), or nil and why.
local function camp_plan(cid, group, members)
  local names = roam_members.names_of(group)
  local why, _, plan = camp_judge.judge(members, names, 1, nest_clear.beside(cid, group))
  if why or plan.turrets == 0 then
    return nil, why or "turret: the camp's fight has none its members' rounds load"
  end
  local part = plan.parts[cid]
  return { seconds = plan.seconds, magazines = plan.magazines, near = part.near, new = part.new,
    tops = part.tops }
end

-- The gun turret as it fires her ammo (combat_tools.turret), or nil when it does not fire it.
local function turret_for(e, kit)
  return judge.fires(kit.ammo) and tools.turret(e.force, kit.ammo) or nil
end

-- The `rounds` of the kind `ammo` in her gun whose lack alone keeps her from a stand in an attack on the base
-- asked of her until that attack is over (arms_asks: her own top-up gets them, for no clearing's kit is made
-- for a wave).
local function ask_rounds(e, ammo, rounds)
  local attack = attack_hot.hot(e.surface.index)
  if not attack then
    return
  end
  local one = { e = e }
  Asks.want(one, ArmsKeep.AMMO, math.ceil(rounds / combat_arms.magazine_rounds(ArmsKeep.AMMO, ammo)))
  ArmsKeep.note_asks({ attack = attack.id, body = e.unit_number }, { one })
end

-- The judge's plan with the fewest turrets, those of `near` beside her counted, at most `most` in
-- all; or nil and the last refusal (nil: none asked), rounds alone lacking asked of her (ask_rounds).
local function fewest(e, group, kit, nums, turret, near, most)
  local why, rounds
  for guns = math.max(1, #near), most do
    local stand = counted(near, guns, turret, kit.ammo)
    local ok, plan, lacked = judge.judge(e, group, kit, nums, turret, stand)
    if ok then
      plan.new, plan.near = guns - #near, near
      return plan
    end
    why, rounds = plan, lacked
  end
  if rounds then
    ask_rounds(e, kit.ammo, rounds)
  end
  return nil, why
end

-- Her order until its fight begins, or nil.
local function order_before_fight(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.phase ~= "fight" and order or nil
end

-- Those the judge of `group` says share her stand against it (combat_allies.comers), or nil.
local function comers_of(group)
  return group.comers and group.comers(group) or nil
end

function M.party(cid, group)
  if nest_clear.gathers(cid) then
    return comers_of(group)
  end
  return nest_clear.camp_members(cid, group)
end

-- The parties of this look's stands (shared), by cid.
local parties = { tick = -1 }

function M.shared(cid)
  return parties.tick == game.tick and parties[cid] or nil
end

local function share_with(cid, members)
  if parties.tick ~= game.tick then
    parties = { tick = game.tick }
  end
  parties[cid] = members
end

-- Her fight's record, begun with none.
local function record_of(cid)
  local st = stands()[cid] or { turrets = {}, told = {} }
  stands()[cid] = st
  return st
end

-- The member `me` as the judge reads her once `damage` was done to her.
local function hurt_by(me, damage)
  local e = threat.with_health(me.e, me.e.health - damage)
  return { cid = me.cid, e = e, kit = me.kit, nums = me.nums }
end

-- Her part of the stand she shares with the fewest of `party` (combat_allies.comers', she the first) who win
-- it, the soonest there first -- the units on her alone until the last of them is there --, and those; or
-- nil, nil and why.
local function shared_plan(cid, group, party)
  local me, why = party[1], nil
  local guns = camp_stand.holds(me)
  for count = 2, #party do
    local last = party[count].run
    local damage = judge.bitten(group, guns, last)
    local members = { hurt_by(me, damage) }
    for i = 2, count do
      members[i] = party[i]
    end
    local plan, lost = camp_plan(cid, group, members)
    if plan then
      return plan, members
    end
    why = damage > 0 and string.format("late: #%d is there in %.1f s, %.0f damage on her till then",
      party[count].cid, last, damage) or lost
  end
  return nil, nil, why
end

-- The plan of a stand of `me` ({cid, e, kit, nums}) alone or with others in no camp's fight: with those of
-- her order who come while it gathers, else alone, else -- in no order -- with whoever comes; or nil and why.
local function open_plan(cid, group, me, turret, near, off)
  local gathers = nest_clear.gathers(cid)
  local party = gathers and comers_of(group)
  local plan, members, why
  if party then
    plan, members, why = shared_plan(cid, group, party)
  end
  if not plan then
    -- (a fight's turrets standing anywhere count towards MAX_TURRETS: her kiting scatters none)
    local most = math.min(judge.MAX_TURRETS - off, #near + backline.free_turrets(me))
    local alone, lost = fewest(me.e, group, me.kit, me.nums, turret, near, most)
    plan, why = alone, why or lost
  end
  party = not (plan or gathers) and comers_of(group)
  if party then
    plan, members = shared_plan(cid, group, party)
  end
  if members then
    share_with(cid, members)
  end
  return plan, why
end

-- The stand of `me` against `group` that no judge lets her win, with all the turrets she carries beside the
-- `near` ones, each with a magazine at least, whoever comes in time called to it; nil: a flight saves her
-- (she escapes, or an armed turret of ours is in its reach), or they are no whole group
-- (first_group.GROUP): fewer hold nobody off, and draw those who come into her end one by one. None once
-- turrets of this fight stand farther off: her moving would scatter them all.
local function unsaved(cid, group, me, turret, near)
  if flight_way.escapes(me.e, group) or flight_way.turret_near(me.e, group) then
    return nil
  end
  for guns = #near + backline.free_turrets(me), math.max(first_group.GROUP, #near), -1 do
    local plan = judge.spread(group, me.kit, me.nums, turret, counted(near, guns, turret, me.kit.ammo))
    if plan then
      plan.new, plan.near, plan.why = guns - #near, near, "no flight saves her"
      share_with(cid, comers_of(group))
      return plan
    end
  end
  return nil
end

-- The plan of a stand against `group` now of `me` ({cid, e, kit, nums}) and those who share it, its
-- `near` turrets beside her and `off` ones counted; or nil and why.
local function planned(cid, group, me, turret, near, off, reach)
  local camp = nest_clear.camp_members(cid, group)
  local plan, why
  if camp then -- (one stand of all of them: the order's own judge)
    plan, why = camp_plan(cid, group, camp)
  else
    plan, why = open_plan(cid, group, me, turret, near, off)
  end
  plan = plan or last_ground.plan(cid, me.e, group, me.kit, me.nums)
  why = why or string.format("spent: %d turret(s) of this fight stand beyond %d tiles", off, reach)
  return plan or (not camp and off == 0 and unsaved(cid, group, me, turret, near)) or nil, why
end

function M.check(cid, e, group, kit, nums, reach)
  local st = record_of(cid)
  if nest_clear.lined(cid) and not nest_clear.gathers(cid) then
    return refuse(cid, e, st, group, "backline", "her turrets are her clearing's backline (P28)")
  end
  local carried = backline.free_turrets({ cid = cid, e = e })
  local near, off = camp_stand.standing(cid, e)
  if #near + carried == 0 then
    return refuse(cid, e, st, group, "none", "she carries no gun turret")
  end
  local turret = turret_for(e, kit)
  if not turret then
    return refuse(cid, e, st, group, "fires", "a gun turret does not fire " .. kit.ammo)
  end
  local nearest = group.nearest
  if nearest and not threat.sees(e, nearest) then -- (they do not come: a turret set is left behind)
    return refuse(cid, e, st, group, "far", string.format("its nearest unit %.0f tiles off does not "
      .. "see her (%.0f)", nearest.distance, threat.sight_of(e, nearest.entity) or 0))
  end
  local me = { cid = cid, e = e, kit = kit, nums = nums }
  local plan, why = planned(cid, group, me, turret, near, off, reach)
  if plan and not plan.why then
    return plan
  end
  local refused, kind = refuse(cid, e, st, group, why:match("^%a+"), why)
  return plan or refused, kind
end

function M.wins(cid, e, group, kit, nums)
  local turret = turret_for(e, kit)
  local most = math.min(judge.MAX_TURRETS, backline.free_turrets({ cid = cid, e = e }))
  return turret ~= nil and fewest(e, group, kit, nums, turret, {}, most) ~= nil
end

-- Each turret of her stand beside her that fires its last magazine given one more, while she has another for
-- her own gun.
local function keep_firing(cid, e, kit)
  local magazine = combat_arms.magazine_rounds(kit.ammo, kit.ammo)
  local left = kit.rounds - magazine
  for _, turret in ipairs(judge.fires(kit.ammo) and camp_stand.standing(cid, e) or {}) do
    if left >= magazine and turret.get_item_count(kit.ammo) <= 1 then
      turret_place.fill(e, turret, kit.ammo, 1)
      left = left - magazine
    end
  end
end

function M.ready(cid, e, group, kit, nums, reach)
  local plan, kind = M.check(cid, e, group, kit, nums, reach)
  if not plan then
    keep_firing(cid, e, kit)
    return false, kind
  end
  return set_down(cid, e, stands()[cid], group, kit, plan, plan.new, reach)
end

function M.set_beside(cid, e, group, kit, plan, count)
  local st = record_of(cid)
  st.refuge = true
  return set_down(cid, e, st, group, kit, plan, count, flight_way.STAND)
end

function M.at_refuge(cid)
  local st = stands()[cid]
  return st ~= nil and st.refuge == true
end

function M.beside(cid, e)
  local near = camp_stand.standing(cid, e)
  if #near == 0 then
    return nil
  end
  local middle = { x = 0, y = 0, spread = 0 }
  for _, one in ipairs(near) do
    middle.x, middle.y = middle.x + one.position.x / #near, middle.y + one.position.y / #near
  end
  for _, one in ipairs(near) do
    middle.spread = math.max(middle.spread, u.distance(middle, one.position))
  end
  return middle
end

-- Her move that takes the turret `turret` back, or nil: it does not come down, or stands in a danger.
local function taking(st, cid, e, turret)
  local p, reach = turret.position, command_args.reach(e) - 0.5
  if flight_way.in_danger(e, p) then
    return nil
  elseif u.distance(e.position, p) > reach then
    return { walk = u.toward(p, e.position, reach - u.ARRIVE) }
  end
  st.clock = st.clock or {}
  return felling.mine(cid, e, st.clock, turret) == "mining" and { still = true } or nil
end

function M.take_back(cid, e)
  local order = storage.nest_clear and storage.nest_clear[cid]
  local st = order and (order.camp or order.phase ~= "fight") and stands()[cid]
  while st and #st.turrets > 0 do
    local rec = st.turrets[1]
    local move = rec.turret.valid and taking(st, cid, e, rec.turret)
    if move then
      return move
    end
    turrets_left.book({ rec }, nil, cid)
    table.remove(st.turrets, 1)
  end
  return nil
end

function M.release(cid)
  local st = storage.combat_stand and storage.combat_stand[cid]
  if not st then
    return
  elseif order_before_fight(cid) and #st.turrets > 0 then
    st.told, st.refuge = {}, nil
    return
  end
  storage.combat_stand[cid] = nil
  if not nest_clear.keep_turrets(cid, st.turrets) then
    turrets_left.book(st.turrets, nil, cid)
  end
end

return M
