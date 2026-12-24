-- The companions who fight a group together (factorio-ai docs/combat.md 3.4; P28, his words: the
-- helpers are the predators -- neither fights nor flees alone while the other can help in time).
--
-- Why: a group one companion cannot kill above her reserve may fall to two; her flight from units
-- that outrun her cannot succeed, while the other companion, armed and near, would have turned
-- the fight. The reckoning is the engage rule's (combat_engage_rule.killable: the group's rounds
-- at her gun's rate against the damage it does while they fall, nest_units_judge.group_damage),
-- with every helper's rate added.
-- What:
-- - wins(cid, e, group, kit, nums): the companions with whom she kills `group` and the seconds it
--   takes, or nil -- judged alone, nobody called (a guard asks it before she walks to a wave:
--   combat_errand);
-- - together(cid, e, group, kit, nums): whether she and the companions who reach the fight in time
--   kill `group` together (wins), and the seconds it takes -- a helper is another companion of the clearing
--   members' roles (nest_safety.members), armed (her rounds and rate: combat_arms.armed), in this
--   fight with her already or held by no fight, heal or clearing of her own (a call brings her from
--   any other work: combat_errand), whose run to her gun's range of the group's centre -- or of where it
--   fights the caller, its attack's reach beyond her: it comes to her, so the two side by side are both in
--   that fight from its first bite on -- ends before the caller alone falls to her reserve (the group's
--   damage a second against her health above it);
--   together: the helpers' rounds and hers cover the group's, the group's rounds at their rates
--   added, she alone takes its whole damage a second until the last helper arrives -- never more
--   than the fight's in all -- and a share (one of them all) of what is left after, each helper a
--   share of what is left at her own arrival, each staying above her reserve; when they
--   do, each helper is called to the fight (call) and true and the seconds are returned, else false;
-- - beside(e, group, kit, nums): the judge of a companion as the refuge of her flight from `group`: a
--   function of that companion's id, whether the two kill it once she is there -- from its first shot on,
--   each above her reserve; unarmed (no `kit`): whether the other kills it alone --, so a flight never
--   leads a crowd onto a companion who falls to it too. The look's group carries it (`group.beside`), as
--   its judge of a turret's place (combat_engage_rule.saves);
-- - meet(cid, e, group, other): the companion `other` she flees to (nil: none) called to that fight;
-- - call_of(cid): the fight companion `cid` is called to ({id, x, y, spread, deadline, help}: a
--   defend goal of combat_defend.goal), while its caller still fights it -- or flees from it to her -- and
--   its deadline (its seconds and her run, WALK_SLACK x, set at the first call) has not passed; else
--   nil, the call dropped; release(cid): her call dropped (she reached it with nothing left there).
-- storage.combat_help[cid] = {by, x, y, spread, deadline}
local u = require("commands.init")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local nest_clear = require("commands.nest_clear")
local rest = require("commands.combat_rest")

local M = {}

local function calls()
  storage.combat_help = storage.combat_help or {}
  return storage.combat_help
end

-- Whether the combat loop's record `rec` is a flight whose refuge is the companion `other`.
local function flees_to(rec, other)
  return rec ~= nil and rec.state == "flee" and rec.flight ~= nil and rec.flight.guard == other
end

-- Whether the combat loop's record `rec` is a fight with `group`: she shoots at a unit of it.
local function fights(rec, group)
  for _, one in ipairs(rec and rec.state == "engage" and rec.target and group.units or {}) do
    if one.entity == rec.target then
      return true
    end
  end
  return false
end

-- Whether member `cid` fights `group` beside `by` now or comes when called: shooting at it, in the fight
-- one of them called the other to (a standing call between the two), or fleeing to her, else held by
-- nothing of her own -- none of her loop's states but her steps aside (out of no rest:
-- combat_rest.under_way) or a walk to the base's defence (a call outranks it: combat_defend.goal) and no
-- nest clearing owning her (its order is the group's: combat_errand).
local function comes(cid, by, group)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  local mine, theirs = calls()[cid], calls()[by]
  local linked = (mine and mine.by == by) or (theirs and theirs.by == cid)
  if fights(rec, group) or (linked and rec and (rec.state == "engage" or flees_to(rec, by))) then
    return true
  end
  local free = rec == nil or rec.state == "defend" or rec.state == "aside"
  return free and not rest.under_way(rec) and not nest_clear.owns(cid)
end

-- The longest attack range of `group`'s units: how far from her they stand when they fight her.
local function attack_reach(group)
  local reach = 0
  for _, one in ipairs(group.units) do
    reach = math.max(reach, one.row and one.row.range or 0)
  end
  return reach
end

-- The seconds member `m` takes to bring her gun's range to the fight of `cid` (body `e`) with `group`
-- (module header: together), or nil when she cannot help her: unarmed, held by a fight, a heal or a
-- clearing of her own (comes), or on another surface.
local function arrival(cid, m, e, group)
  if not (m.kit and m.nums) or m.e.surface ~= e.surface or not comes(m.cid, cid, group) then
    return nil
  end
  local p = m.e.position
  local far = math.min(u.distance(p, group), u.distance(p, e.position) + attack_reach(group))
  return math.max(0, far - m.nums.range) / threat.run_speed(m.e) / 60
end

-- Each helper called to `group`'s fight by `cid` (module header); a standing call of the same
-- caller keeps its deadline.
local function call(cid, helpers, group, seconds)
  for _, h in ipairs(helpers) do
    local kept = calls()[h.m.cid]
    if not (kept and kept.by == cid and game.tick <= kept.deadline) then
      local ticks = math.ceil(threat.WALK_SLACK * (h.arrive + seconds) * 60)
      local deadline = game.tick + ticks
      calls()[h.m.cid] =
        { by = cid, x = group.x, y = group.y, spread = group.spread or 0, deadline = deadline }
    end
  end
end

-- The companions who reach `group`'s fight before she alone falls to her reserve ({m, arrive}),
-- in their order.
local function helpers_of(cid, e, group)
  local alone, helpers = safety.spare_health(e) / group.dps, {}
  for _, m in ipairs(safety.members()) do
    local arrive = m.cid ~= cid and arrival(cid, m, e, group)
    if arrive and arrive < alone then
      helpers[#helpers + 1] = { m = m, arrive = arrive }
    end
  end
  return helpers
end

-- The seconds she and `helpers` take to kill `group`, each staying above her reserve (module header:
-- together), or nil.
local function reckoned(e, group, kit, nums, helpers)
  local rate, rounds, last = nums.rate, kit.rounds, 0
  for _, h in ipairs(helpers) do
    rate, rounds, last = rate + h.m.nums.rate, rounds + h.m.kit.rounds, math.max(last, h.arrive)
  end
  if #helpers == 0 or group.rounds > rounds then
    return nil
  end
  local seconds, share = group.rounds / rate, 1 / (#helpers + 1)
  local total = safety.group_damage(group, seconds)
  local alone = math.min(group.dps * last, total)
  if alone + share * (total - alone) >= safety.spare_health(e) then
    return nil
  end
  for _, h in ipairs(helpers) do
    if share * math.max(0, total - group.dps * h.arrive) >= safety.spare_health(h.m.e) then
      return nil
    end
  end
  return seconds
end

-- Whether `group` can be reckoned against her arms: she is armed, it is somewhere, hurts and can be hurt.
local function weighed(group, kit, nums)
  return kit and nums and group.x and not group.immune and (group.dps or 0) > 0
end

function M.wins(cid, e, group, kit, nums)
  if not weighed(group, kit, nums) then
    return nil
  end
  local helpers = helpers_of(cid, e, group)
  local seconds = reckoned(e, group, kit, nums, helpers)
  return seconds and helpers, seconds
end

-- Whether member `m` alone kills the units of `group`, read by a companion with no gun, above her reserve.
local function kills_alone(m, group)
  local units = {}
  for i, one in ipairs(group.units) do
    units[i] = { entity = one.entity, row = m.nums.by_name[one.entity.name] or {}, distance = one.distance }
  end
  local foes = threat.group_of(units, 0)
  return not foes.immune and foes.rounds <= m.kit.rounds
    and safety.group_damage(foes, foes.rounds / m.nums.rate) < safety.spare_health(m.e)
end

-- The member `other` as her helper there from the first shot on, or nil: unarmed or gone.
local function there(other)
  for _, m in ipairs(safety.members()) do
    if m.cid == other and m.kit and m.nums then
      return { m = m, arrive = 0 }
    end
  end
  return nil
end

function M.beside(e, group, kit, nums)
  return function(other)
    local helper = there(other)
    if not helper then
      return false
    elseif not kit then
      return kills_alone(helper.m, group)
    end
    return weighed(group, kit, nums) and reckoned(e, group, kit, nums, { helper }) ~= nil
  end
end

function M.meet(cid, e, group, other)
  local kit, nums = arms.armed(e)
  local helper = kit and other and there(other)
  local seconds = helper and weighed(group, kit, nums) and reckoned(e, group, kit, nums, { helper })
  if seconds then
    helper.arrive = u.distance(e.position, helper.m.e.position) / threat.run_speed(e) / 60 -- (her run to her)
    call(cid, { helper }, group, seconds)
  end
end

function M.together(cid, e, group, kit, nums)
  local helpers, seconds = M.wins(cid, e, group, kit, nums)
  if not helpers then
    return false
  end
  call(cid, helpers, group, seconds)
  return true, seconds
end

function M.release(cid)
  calls()[cid] = nil
end

function M.call_of(cid)
  local help = calls()[cid]
  local by = help and storage.combat_loop and storage.combat_loop[help.by]
  if help and by and (by.state == "engage" or flees_to(by, cid)) and game.tick <= help.deadline then
    return { id = "help:" .. help.by, x = help.x, y = help.y, spread = help.spread, deadline = help.deadline,
      help = true }
  end
  calls()[cid] = nil
  return nil
end

return M
