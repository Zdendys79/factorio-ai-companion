-- The stand beside her turrets (factorio-ai docs/combat.md 3.4; P28: she fights and flees from
-- large numbers; P6: her own pieces are picked up again).
--
-- Why: a group she cannot kill alone made her flee again and again while she carried gun turrets
-- and magazines -- a player in that spot sets a turret or two down, loads them and fights beside
-- them. Placing what she carries is no cheating.
-- What:
-- - check(cid, e, group, kit, nums, reach): the judge's plan for a stand against `group` now
--   (at a camp she clears -- nest_clear.camp_members -- the order's one reckoning of the camp's
--   fight, nest_safety.camp_fight, her share of its turrets and their loads: camp_stand)
--   ({seconds, rounds, magazines, new}: `new` turrets still to set down), or false -- nothing set
--   down (a flight's turn asks it: combat_engage_rule.turns); none in a clearing with a backline
--   (nest_clear.lined: its turrets, kept for it and set beforehand off the trigger distance, are
--   her refuge once armed); none against a group whose nearest unit does not see her
--   (combat_threat.sees: it does not come to the turrets, which she would leave behind as she
--   walks on, P6); second, for a refusal: its kind (below);
-- - ready(cid, e, group, kit, nums, reach): whether she fights `group` beside her turrets now --
--   check's plan carried out (commands/combat_loop.lua's decide, when she cannot kill the group
--   alone). Her turrets of this
--   fight within `reach` of her are counted; while the judge (commands/combat_stand_judge.lua)
--   refuses, one more she carries is counted, up to MAX_TURRETS less the fight's turrets standing
--   farther off; the first count it passes is set down -- every new turret's spot found first
--   (none set down unless all are): free ground within `reach` of her, on her side away from the
--   group's centre (off the units' way to her), off every seen nest's danger, SPOT_GAP apart --
--   and loaded from her magazines as real stacks (commands/turret_place.lua: her main inventory
--   first, then her ammo slot), a turret of hers beside her below its share of the fight topped
--   up the same way, the stand logged ("[combat] #cid stand"). Every refusal
--   is logged once a fight with its reason ("[combat] #cid stand-refused": no turret carried, her
--   ammo not a turret's, the judge's "gun", "ammo" or "strong", no ground, the fight's turrets
--   spent farther off); second, for a refusal: its kind (check's);
-- - beside(cid, e, reach): the middle {x, y, spread} of her stand's turrets within `reach` of her
--   (`spread`: tiles to the farthest of them), or nil with none: what she fights beside and circles
--   (commands/combat_engage_rule.lua);
-- - wins(cid, e, group, kit, nums): whether `group` falls to her beside gun turrets she carries
--   free, wherever it meets her -- the judge alone, no ground asked, nothing set down (a member
--   asks it before she goes to an attack: commands/combat_defend.lua);
-- - holds_at(cid, e, at, group, kit, nums): whether she and our gun turrets that fire on what
--   comes to the place `at` (she stands there) beat `group` -- the camp's reckoning
--   (nest_safety.camp_at) with those turrets as they are loaded (guard_need.loaded_at, not what she
--   carries: the weakest magazine where they differ), their rounds and hers enough for it, and
--   she left above her reserve, or alive when the units see her and outrun her (as the judge's stand: no
--   flight succeeds): whether a group that comes at her there is theirs, or she leaves (combat_aside,
--   combat_engage_rule.stays). She is reckoned alone: another companion at the same turrets may be
--   called off them any time, and a step aside too many costs less than a fight lost;
-- - saves_at(cid, e, at, group, kit, nums): whether she lives through `group` at the place `at` beside those
--   turrets as they are loaded, though one of them may fall (nest_units_judge.survives_beside), their
--   rounds and hers enough for it -- unarmed (no `kit`): whether they alone lose none to it, their rounds
--   enough (nest_units_judge.hold_alone) --: whether a flight goes there or ends there (P28; a lone
--   turret in a wave's way saves nobody);
-- - release(cid): her fight over -- its turrets still standing booked for her pick-up
--   (commands/nest_turret_left.lua: her own mining as a task of hers once their place is off every
--   seen nest's and wave's danger, at most its TRIES, then a fault); the record dropped.
-- storage.combat_stand[cid] = {turrets = {{turret}}, told = {[kind] = true}}
local u = require("commands.init")
local geometry = require("commands.geometry")
local tools = require("commands.combat_tools")
local flight_way = require("commands.combat_flight")
local combat_log = require("commands.combat_log")
local spots = require("commands.nest_turret_spots")
local turret_place = require("commands.turret_place")
local turrets_left = require("commands.nest_turret_left")
local judge = require("commands.combat_stand_judge")
local threat = require("commands.combat_threat")
local nest_clear = require("commands.nest_clear")
local safety = require("commands.nest_safety")
local camp_stand = require("commands.camp_stand")
local backline = require("commands.nest_backline")
local guard_need = require("commands.guard_need")
local units = require("commands.nest_units_judge")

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

-- Her turrets of this fight standing within `reach` of her, and how many stand farther off.
local function near_and_off(st, e, reach)
  local out, off = {}, 0
  for _, rec in ipairs(st.turrets) do
    if rec.turret.valid and u.distance(rec.turret.position, e.position) <= reach then
      out[#out + 1] = rec.turret
    elseif rec.turret.valid then
      off = off + 1
    end
  end
  return out, off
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
    and e.surface.can_place_entity({ name = tools.TURRET, position = at, force = e.force })
end

-- `count` spots for new turrets (module header), all found before any is set down, or nil. The
-- search starts SPOT_GAP behind her, then that far to either side in turn, each start a whole
-- tile (a gun turret's centre), at most TRIES x `count` starts (nest_turret_spots.collect).
local function spots_for(e, group, reach, count)
  local p, gap = e.position, spots.SPOT_GAP
  local dx, dy = geometry.heading(group, p)
  local function place_at(k)
    local side = k * gap
    local start = spots.whole({ x = p.x + dx * gap - dy * side, y = p.y + dy * gap + dx * side })
    return e.surface.find_non_colliding_position(tools.TURRET, start, reach - gap, 1)
  end
  return spots.collect(count, {}, gap, place_at, function(at)
    return suits(e, group, reach, at)
  end)
end

-- Her turrets beside her topped up to their share (plan.tops), then `new` turrets set down --
-- every spot found first -- and loaded with `magazines` each; true, or a refusal.
local function set_down(cid, e, st, group, kit, plan, new, reach)
  local sources = { e.get_main_inventory(), e.get_inventory(defines.inventory.character_ammo) }
  for i, turret in ipairs(plan.near) do
    if plan.tops[i] > 0 then
      turret_place.fill(sources, turret, kit.ammo, plan.tops[i])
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
    local turret, why = turret_place.place(e, at, kit.ammo, plan.magazines, sources)
    if not turret then
      return refuse(cid, e, st, group, "ground", why) -- (the spot was free a moment ago)
    end
    st.turrets[#st.turrets + 1] = { turret = turret }
    combat_log.change(
      cid,
      e,
      "stand",
      string.format("turret=(%.1f,%.1f) magazines=%d", at.x, at.y, plan.magazines),
      string.format("%d units fall in %.1f s to her and her turrets", #group.units, plan.seconds)
    )
  end
  return true
end

-- The valid turrets of companion `cid`'s stand.
local function standing_count(cid)
  local n = 0
  for _, rec in ipairs((stands()[cid] or { turrets = {} }).turrets) do
    n = n + (rec.turret.valid and 1 or 0)
  end
  return n
end

-- The gun turrets member `m` has for her stand at a camp: those she holds free of her other
-- tasks' reservations (nest_backline.free_turrets, as the order counts them) and those it set down.
local function camp_holds(m)
  return backline.free_turrets(m) + standing_count(m.cid)
end

-- The units of `group` counted by name.
local function names_of(group)
  local names = {}
  for _, one in ipairs(group.units) do
    names[one.entity.name] = (names[one.entity.name] or 0) + 1
  end
  return names
end

-- Her stand at a camp she clears with `members` (nest_clear.camp_members): the order's one
-- reckoning (nest_safety.camp_fight) of `group`'s units beside every member's stand, her share of
-- its turrets and their loads (camp_stand) -- the plan, or a refusal: the reckoning's why, the
-- stands short of its turrets, her share more than her turrets beside her and those she carries
-- free (`carried`), her rounds short of her gun's and her turrets' share.
local function camp_plan(cid, e, st, group, kit, nums, near, carried, members)
  local turrets, seconds, rounds, turret = safety.camp_fight(members, names_of(group))
  if not turrets then
    return refuse(cid, e, st, group, seconds:match("^%a+"), seconds)
  end
  local shares, held = camp_stand.shares(members, turrets, camp_holds)
  if held < turrets then
    local text = "turret: the camp's fight takes %d gun turrets, its members' stands hold %d"
    return refuse(cid, e, st, group, "turret", string.format(text, turrets, held))
  end
  local magazines = camp_stand.magazines(rounds, turrets, turret.magazine)
  local plan = { seconds = seconds, rounds = rounds, magazines = magazines, tops = {}, near = near }
  plan.new = math.max(0, (shares[cid] or 0) - #near)
  if plan.new > carried then -- (her share's turrets stand beyond her reach: not hers to count)
    local text = "turret: her share of the camp's fight is %d gun turrets, %d beside her, she carries %d"
    return refuse(cid, e, st, group, "turret", string.format(text, shares[cid], #near, carried))
  end
  local need = math.ceil(seconds * nums.rate) + plan.new * magazines * turret.magazine
  for i, one in ipairs(near) do
    plan.tops[i] = math.max(0, magazines - one.get_item_count(kit.ammo))
    need = need + plan.tops[i] * turret.magazine
  end
  if need > kit.rounds then
    local why = string.format("ammo: the camp's fight takes %d of her rounds, she holds %d", need, kit.rounds)
    return refuse(cid, e, st, group, "ammo", why)
  end
  return plan
end

-- The gun turret as it fires her ammo (combat_tools.turret), or nil when it does not fire it.
local function turret_for(e, kit)
  return judge.fires(kit.ammo) and tools.turret(e.force, kit.ammo) or nil
end

-- The judge's plan with the fewest turrets, those of `near` beside her counted, at most `most` in
-- all; or nil and the last refusal (nil: none asked).
local function fewest(e, group, kit, nums, turret, near, most)
  local why
  for guns = math.max(1, #near), most do
    local ok, plan = judge.judge(e, group, kit, nums, turret, counted(near, guns, turret, kit.ammo))
    if ok then
      plan.new, plan.near = guns - #near, near
      return plan
    end
    why = plan
  end
  return nil, why
end

function M.check(cid, e, group, kit, nums, reach)
  local st = stands()[cid] or { turrets = {}, told = {} }
  stands()[cid] = st
  if nest_clear.lined(cid) then
    return refuse(cid, e, st, group, "backline", "her turrets are her clearing's backline (P28)")
  end
  local carried = backline.free_turrets({ cid = cid, e = e })
  local near, off = near_and_off(st, e, reach)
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
  local members = nest_clear.camp_members(cid)
  if members then -- (a camp's stand: the order's own reckoning, camp_plan)
    return camp_plan(cid, e, st, group, kit, nums, near, carried, members)
  end
  -- (a fight's turrets standing anywhere count towards MAX_TURRETS: her kiting scatters none)
  local most = math.min(judge.MAX_TURRETS - off, #near + carried)
  local plan, why = fewest(e, group, kit, nums, turret, near, most)
  if plan then
    return plan
  end
  why = why or string.format("spent: %d turret(s) of this fight stand beyond %d tiles", off, reach)
  return refuse(cid, e, st, group, why:match("^%a+"), why)
end

function M.wins(cid, e, group, kit, nums)
  local turret = turret_for(e, kit)
  local most = math.min(judge.MAX_TURRETS, backline.free_turrets({ cid = cid, e = e }))
  return turret ~= nil and fewest(e, group, kit, nums, turret, {}, most) ~= nil
end

-- Her body as the camp's reckoning reads it, which keeps her reserve: from units that see her and outrun
-- her the reserve on top of her health, so that her whole health is its bar.
local function body_for(e, group)
  if not threat.sees(e, group.nearest) or flight_way.escapes(e, group) then
    return e
  end
  local reserve = threat.RESERVE_SHARE * e.max_health
  return { force = e.force, health = e.health + reserve, max_health = e.max_health }
end

function M.holds_at(cid, e, at, group, kit, nums)
  local count, loaded, ammo = guard_need.loaded_at(e.surface, at)
  if count == 0 then
    return false
  end
  local her = { cid = cid, e = body_for(e, group), kit = kit, nums = nums }
  local lost, seconds, rounds = safety.camp_at({ her }, names_of(group), count, false, ammo)
  -- (what her rounds do not last for is the turrets' to fire)
  return not lost and rounds + math.max(0, seconds * nums.rate - kit.rounds) <= loaded
end

function M.saves_at(cid, e, at, group, kit, nums)
  local count, loaded, ammo = guard_need.loaded_at(e.surface, at)
  if count == 0 then
    return false
  end
  local turret, names = tools.turret(e.force, ammo), names_of(group)
  if not (kit and nums) then
    local hold, needed = units.hold_alone(turret, names, count)
    return hold and needed <= loaded
  end
  local her = { cid = cid, e = e, kit = kit, nums = nums }
  local lives, rounds = units.survives_beside(her, names, { turret = turret, count = count })
  return lives and rounds <= loaded + kit.rounds
end

function M.ready(cid, e, group, kit, nums, reach)
  local plan, kind = M.check(cid, e, group, kit, nums, reach)
  if not plan then
    return false, kind
  end
  return set_down(cid, e, stands()[cid], group, kit, plan, plan.new, reach)
end

function M.beside(cid, e, reach)
  local st = stands()[cid]
  local near = st and near_and_off(st, e, reach) or {}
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

function M.release(cid)
  local st = storage.combat_stand and storage.combat_stand[cid]
  if not st then
    return
  end
  storage.combat_stand[cid] = nil
  turrets_left.book(st.turrets, nil, cid)
end

return M
