-- A nest clearing (factorio-ai docs/combat.md 3.5; P28: the second helper destroys the enemies'
-- bases): the controller picks the nest and when (src/rl/clearing.py), the mod judges whether it
-- is safe and carries the clearing out as one step of her combat loop (commands/combat_loop.lua).
--
-- Why: a nest the base's pollution reaches sends waves; she clears it before, but only one her
-- gun kills -- every number from the prototypes (commands/combat_numbers.lua).
-- What:
-- - order(cid, c, x, y): the nest at (x, y) ordered when it is safe (`safe`), else why not --
--   "gun: ..." (its worms or a unit the nest spawns now kill her first, her ammo cannot hurt
--   one, or its spawners spawn faster than she kills: a better gun, armour or ammo is wanted),
--   "ammo: ..." (her magazines do not hold the nest's rounds: her keep is raised to that --
--   arms_keep.for_clearing -- and the order waits for her rearm), "unarmed", "peaceful", "no nest";
-- - safe: at each worm, standing her stand off it (her gun's range less her walk's arrival,
--   u.ARRIVE), every worm whose range covers that stand fires on her together, and that worm is
--   killed before they take her below RESERVE_SHARE; every unit kind its spawners spawn at the
--   enemy's evolution now the same one at a time; her rounds hold the nest's -- each structure's
--   at its live max health, each spawner's owned and owned defensive units of its dearest kind
--   spawned now, and the units its spawn cooldown at that evolution adds while she fights;
-- - step(cid, e, nums): the order's next move while no unit is on her -- the units that come are
--   the loop's (engage, or flee: a flight ends the order, `interrupt`): healed to HEAL_SHARE
--   first, then the worms one by one, the nearest first, then the spawners: she walks to her
--   stand off it and shoots it; below RESERVE she flees from it; the order's deadline
--   (WALK_SLACK x her run and ENGAGE_SLACK x its time to kill; the shares and slacks
--   combat_threat's) renewed at every structure killed and while her health rises as she heals,
--   past it with neither it ends "stalemate";
-- - deadline(cid): the order's deadline; owns(cid): the order's structures by unit number (the
--   loop reads them as the step's, not as threats to keep off);
-- - storage.nest_clear[cid] = {x, y, units, left, health, span, deadline};
--   storage.nest_cleared[cid] = {outcome = done|interrupted, why, x, y, tick} (the last order's end).
--
-- /fac_clear <cid> <x> <y> | stop | status -> {ok, why} | {stopped} | {order, last}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local ArmsKeep = require("commands.arms_keep")
local combat_log = require("commands.combat_log")

local M = {}

local function orders()
  storage.nest_clear = storage.nest_clear or {}
  return storage.nest_clear
end

-- An order's end booked (`outcome`, `why`), her clearing keep dropped.
local function finish(cid, c, outcome, why)
  local order = orders()[cid]
  if not order then
    return
  end
  orders()[cid] = nil
  storage.nest_cleared = storage.nest_cleared or {}
  storage.nest_cleared[cid] = { outcome = outcome, why = why, x = order.x, y = order.y, tick = game.tick }
  if c and c.entity and c.entity.valid then
    ArmsKeep.for_clearing(c, nil)
    combat_log.change(
      cid,
      c.entity,
      "clear-" .. outcome,
      string.format("nest=(%.0f,%.0f)", order.x, order.y),
      why
    )
  end
end

-- The weight of a spawn point list at evolution `evo` (linear between points, the end ones held).
local function weight_at(points, evo)
  local before
  for _, point in ipairs(points or {}) do
    if evo <= point.evolution_factor then
      if not before then
        return point.weight
      end
      local span = point.evolution_factor - before.evolution_factor
      local t = span > 0 and (evo - before.evolution_factor) / span or 1
      return before.weight + t * (point.weight - before.weight)
    end
    before = point
  end
  return before and before.weight or 0
end

-- The unit kinds spawner `name` spawns at evolution `evo`.
local function spawned(name, evo)
  local out = {}
  local proto = prototypes.entity[name]
  for _, def in ipairs(proto and proto.result_units or {}) do
    if weight_at(def.spawn_points, evo) > 0 then
      out[#out + 1] = def.unit
    end
  end
  return out
end

-- Why one enemy kind `name` kills her first (her `nums`, healed `health`), or nil: the engage
-- rule (combat_loop's killable) for one of it.
function M.too_strong(name, nums, health)
  local row = nums.by_name[name]
  if not (row and row.rounds) then
    return "gun: her ammo cannot hurt " .. name
  end
  local seconds = row.rounds / nums.rate
  if seconds * (row.dps or 0) >= health * (1 - threat.RESERVE_SHARE) then
    return string.format("gun: %s kills her first (%.1f s x %.1f/s)", name, seconds, row.dps or 0)
  end
  return nil
end

-- Her rounds to kill the standing structure `rec` at its live max health (evolution raises it).
local function rounds_of(rec, nums)
  local row = nums.by_name[rec.name] or {}
  local entity = game.get_entity_by_unit_number(rec.unit)
  local hp = entity and entity.valid and entity.max_health or row.hp
  local per_round = row.per_round or 0
  return per_round > 0 and hp and math.ceil(hp / per_round - 1e-9) or row.rounds or 0
end

-- Her stand off a structure: her gun's range less her walk's arrival (u.ARRIVE).
local function stand_off(nums)
  return nums.range - u.ARRIVE
end

-- Why the nest's worms kill her first, or nil: at each worm, standing her stand off it, every worm
-- whose range covers some point of that stand fires on her together while she kills it.
local function worms_too_strong(parts, nums, health)
  for _, worm in ipairs(parts) do
    if worm.type == "turret" and not (nums.by_name[worm.name] or {}).rounds then
      return "gun: her ammo cannot hurt " .. worm.name
    end
    if worm.type == "turret" then
      local fire = 0
      for _, other in ipairs(parts) do
        local row = nums.by_name[other.name]
        local covers = row and u.distance(worm, other) <= numbers.reach(other.name) + stand_off(nums)
        if other.type == "turret" and covers then
          fire = fire + (row.dps or 0)
        end
      end
      local seconds = rounds_of(worm, nums) / nums.rate
      if seconds * fire >= health * (1 - threat.RESERVE_SHARE) then
        local text = "gun: the worms at %s kill her first (%.1f s x %.1f/s)"
        return string.format(text, worm.name, seconds, fire)
      end
    end
  end
  return nil
end

-- A spawner's spawn cooldown (ticks) at evolution `evo`: its prototype's, linear from min at 0 to
-- max at 1 (lua-api EnemySpawnerPrototype spawning_cooldown).
local function cooldown(proto, evo)
  local span = proto.spawn_cooldown
  return span and span.min + (span.max - span.min) * evo or nil
end

-- The nest's rounds (module header), or nil when its spawners spawn faster than she kills.
local function nest_rounds(parts, nums, evo)
  local rounds, respawn = 0, 0
  for _, rec in ipairs(parts) do
    rounds = rounds + rounds_of(rec, nums)
    if rec.type == "unit-spawner" then
      local dearest = 0
      for _, unit in ipairs(spawned(rec.name, evo)) do
        dearest = math.max(dearest, (nums.by_name[unit] or {}).rounds or 0)
      end
      local proto = prototypes.entity[rec.name]
      local owned = (proto.max_count_of_owned_units or 0) + (proto.max_count_of_owned_defensive_units or 0)
      rounds = rounds + dearest * owned
      local ticks = cooldown(proto, evo)
      respawn = respawn + (ticks and ticks > 0 and dearest * 60 / ticks or 0)
    end
  end
  -- (her rounds a second against the rounds the respawns add a second: the fight's own length)
  local share = respawn / nums.rate
  return share < 1 and math.ceil(rounds / (1 - share)) or nil
end

-- Why the nest `parts` is not safe for her now (module header), or nil and its rounds.
function M.safe(c, parts)
  local e = c.entity
  local kit = threat.loadout(e)
  if not kit then
    return "unarmed"
  end
  local nums = numbers.for_her(kit.gun, kit.ammo, kit.armor, e.force)
  local evo = game.forces.enemy.get_evolution_factor(e.surface)
  local why = worms_too_strong(parts, nums, e.max_health)
  if why then
    return why
  end
  for _, rec in ipairs(parts) do
    for _, name in ipairs(rec.type == "unit-spawner" and spawned(rec.name, evo) or {}) do
      why = M.too_strong(name, nums, e.max_health)
      if why then
        return why
      end
    end
  end
  local need = nest_rounds(parts, nums, evo)
  if not need then
    return "gun: the nest spawns faster than she kills"
  end
  if kit.rounds < need then
    local magazines = math.ceil(need / nums.magazine)
    ArmsKeep.for_clearing(c, magazines)
    return string.format(
      "ammo: the nest takes %d magazines (%d rounds), she holds %d (%d rounds)",
      magazines,
      need,
      math.floor(kit.rounds / nums.magazine),
      kit.rounds
    )
  end
  return nil, need, nums
end

function M.order(cid, c, x, y)
  local e = c.entity
  if e.surface.peaceful_mode then
    return nil, "peaceful"
  end
  local parts = nest_book.members(e.surface.index, { x = x, y = y })
  if not parts then
    return nil, "no nest"
  end
  local why, rounds, nums = M.safe(c, parts)
  if why then
    return nil, why
  end
  local units = {}
  for _, rec in ipairs(parts) do
    units[rec.unit] = true
  end
  local run = u.distance(e.position, { x = x, y = y }) / prototypes.entity[e.name].running_speed
  local span = math.ceil(threat.ENGAGE_SLACK * rounds / nums.rate * 60 + threat.WALK_SLACK * run)
  orders()[cid] = { x = x, y = y, units = units, left = #parts, span = span, deadline = game.tick + span }
  ArmsKeep.for_clearing(c, nil)
  combat_log.change(cid, e, "clear", string.format("nest=(%.0f,%.0f) parts=%d", x, y, #parts), "ordered")
  return true
end

function M.owns(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.units or nil
end

-- The order's deadline (nil: none).
function M.deadline(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.deadline
end

function M.interrupt(cid, c, why)
  finish(cid, c, "interrupted", why)
end

-- The order's structures standing: worms first, then spawners, each list nearest her first.
local function standing(order, e)
  local worms, spawners = {}, {}
  for unit in pairs(order.units) do
    local part = game.get_entity_by_unit_number(unit)
    if part and part.valid then
      local list = part.type == "turret" and worms or spawners
      list[#list + 1] = { entity = part, distance = u.distance(e.position, part.position) }
    else
      order.units[unit] = nil
    end
  end
  local function nearest(a, b)
    return a.distance < b.distance
  end
  table.sort(worms, nearest)
  table.sort(spawners, nearest)
  return worms[1] or spawners[1], #worms + #spawners
end

-- The order's next move (module header): nil when she has none, else {target, walk, flee, stand}.
function M.step(cid, c, nums)
  local order = orders()[cid]
  if not order then
    return nil
  end
  local e = c.entity
  local target, left = standing(order, e)
  if left < order.left or e.health > (order.health or math.huge) then
    order.deadline = game.tick + order.span -- (a structure killed, or her health rising as she heals)
  end
  order.left, order.health = left, e.health
  if not target then
    finish(cid, c, "done", "every structure killed")
    return nil
  end
  if not nums or game.tick > order.deadline then
    finish(cid, c, "interrupted", nums and "stalemate" or "unarmed")
    return nil
  end
  local range = stand_off(nums)
  if e.health < threat.RESERVE_SHARE * e.max_health then
    return { flee = target.entity.position }
  end
  local reach = numbers.reach(target.entity.name) + threat.WORM_MARGIN
  if target.distance > reach and e.health < threat.HEAL_SHARE * e.max_health then
    return { stand = true } -- (healed before she goes in)
  end
  if target.distance <= range then
    return { target = target.entity }
  end
  local p, q = e.position, target.entity.position
  local t = range / target.distance
  return { walk = { x = q.x + (p.x - q.x) * t, y = q.y + (p.y - q.y) * t } }
end

commands.add_command("fac_clear", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    local cid, c = u.find_companion(w[1] or "")
    if not cid then
      u.not_found()
      return
    end
    if w[2] == "stop" then
      finish(cid, c, "interrupted", "stopped")
      u.json_response({ stopped = true })
      return
    end
    if w[2] == "status" then
      local order = orders()[cid]
      local open = order and { x = order.x, y = order.y, left = order.left, deadline = order.deadline }
      u.json_response({ order = open, last = (storage.nest_cleared or {})[cid] })
      return
    end
    local x, y = tonumber(w[2]), tonumber(w[3])
    if not (x and y) then
      u.json_response({ error = "usage: /fac_clear <cid> <x> <y> | stop | status" })
      return
    end
    local ok, why = M.order(cid, c, x, y)
    u.json_response({ ok = ok == true, why = why })
  end)
end)

return M
