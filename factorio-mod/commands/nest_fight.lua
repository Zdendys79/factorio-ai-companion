-- A clearing order's fight, a member's move in it (factorio-ai docs/combat.md 3.5; P28, his words:
-- every unit is killed first, then the worms, then the spawners one by one, every companion
-- shooting at the same one; the companions shoot the units from a safe distance, trigger them in
-- the nest and come back to the backline, whose turrets kill them) -- for commands/nest_clear.lua.
--
-- Why: the units are the backline's targets and the fixed structures the companions'; one shared
-- target at a time kills each structure soonest, and a worm or spawner shot while units live
-- brings them onto a member away from the turrets.
-- What:
-- - stage(order): "units" while a live unit stands in the nest's area (nest_gather.nest_area) and
--   the order has a backline; else "worms" while a worm stands, else "spawners"; nil once none;
-- - move(order, cid, e, nums): her next move in the fight phase of nest_clear's step --
--   with no structure standing she picks up her turrets (nest_backline_place.pickup), else stands;
--   below the reserve (or what leaving the standing worms' reach costs her) she flees;
--   "units": the lure -- healed first (HEAL_SHARE, at the backline's home; not healed within
--   combat_threat.heal_ticks, the order ends: the units keep her from healing); her walk to her
--   gun's range of the live unit nearest the backline, on its line towards the backline's home
--   and off every standing worm's keep-off; her combat loop then shoots and flees to the
--   backline's turrets (combat_loop decide: `luring`); a unit she cannot reach so is passed, none
--   reachable: the worms' stage meanwhile;
--   between the rounds -- no unit live -- her turrets inside the nest placed first
--   (nest_backline_place, forward: a spot that fails is dropped, never the order's end), then a
--   damaged backline turret off every danger repaired by a member holding a pack
--   (commands/nest_backline_repair.lua);
--   "worms" and "spawners": the target is the one nearest the backline's home (the gather point
--   with none) -- a worm circled: the next of the plan's kill order, the outermost first --, every
--   member at the same one; a worm by its technique (commands/nest_worm_fight
--   .lua: circling or grenades), false and why when it has none; a spawner from her stand at her
--   gun's range less her walk's arrival, healed before she walks into its reach;
--   a camp's order: to its centre, fled from below the reserve;
-- - units_of(order): the live units in the nest's area that stand in sight (seen_map.seen_units);
--   left(order): its structures standing;
-- - at_home(order, e, group): whether every unit of `group` (combat_threat.read) stands within a
--   spawner's keep-off of the order for her body `e` (combat_threat.structure_reach: its call for
--   help, its units' gathering radius plus sight) -- a camp order's: within the camp's radius of
--   its centre -- the nest's (the camp's) own units, not roused by her;
-- - target(order, e): the stage's shared target ({entity, distance} from her), or nil.
local u = require("commands.init")
local seen_map = require("commands.seen_map")
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local gathering = require("commands.nest_gather")
local worm_fight = require("commands.nest_worm_fight")
local place = require("commands.nest_backline_place")
local repair = require("commands.nest_backline_repair")

local M = {}

-- Where the members come back to: the backline's home, else the gather point.
local function home_of(order)
  return order.backline and order.backline.home or order.gather
end

-- The order's worms and spawners standing (the dead dropped from order.units), each list nearest
-- `from` first.
local function standing(order, from)
  local worms, spawners = {}, {}
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid then
      local list = part.type == "turret" and worms or spawners
      list[#list + 1] = { entity = part, distance = u.distance(from, part.position) }
    else
      order.units[unit] = nil
    end
  end
  local function nearest(a, b)
    if a.distance ~= b.distance then
      return a.distance < b.distance
    end
    return a.entity.unit_number < b.entity.unit_number
  end
  table.sort(worms, nearest)
  table.sort(spawners, nearest)
  return worms, spawners
end

function M.units_of(order)
  local area = gathering.nest_area(order.parts, order.x, order.y)
  return seen_map.seen_units(game.surfaces[order.si], { x = area.x, y = area.y }, area.radius)
end

function M.at_home(order, e, group)
  local camp = order.camp
  local spawners = camp and { { x = camp.x, y = camp.y, radius = camp.radius } } or {}
  for _, rec in ipairs(order.parts) do
    spawners[#spawners + 1] = rec.type == "unit-spawner" and rec or nil
  end
  for _, one in ipairs(group.units) do
    local p = one.entity.position
    local home = false
    for _, rec in ipairs(spawners) do
      home = home or u.distance(p, rec) <= (rec.radius or threat.structure_reach(rec.name, e))
    end
    if not home then
      return false
    end
  end
  return #group.units > 0
end

function M.left(order)
  local worms, spawners = standing(order, home_of(order))
  return #worms + #spawners
end

function M.stage(order)
  local worms, spawners = standing(order, home_of(order))
  if not (worms[1] or spawners[1]) then
    return nil
  end
  if order.backline and #M.units_of(order) > 0 then
    return "units"
  end
  return worms[1] and "worms" or "spawners"
end

-- The first of the standing `worms` in the circling plan's kill order (nest_technique: the
-- outermost first, each on its arc out of the others' reach), else the first of them (nearest
-- the home).
local function next_worm(order, worms)
  local technique = order.technique
  if not (technique and technique.kind == "circle") then
    return worms[1]
  end
  local by_unit = {}
  for _, rec in ipairs(worms) do
    by_unit[rec.entity.unit_number] = rec
  end
  for _, planned in ipairs(technique.worms) do
    if by_unit[planned.unit] then
      return by_unit[planned.unit]
    end
  end
  return worms[1]
end

function M.target(order, e)
  local worms, spawners = standing(order, home_of(order))
  local first = next_worm(order, worms) or spawners[1]
  if not first then
    return nil
  end
  return { entity = first.entity, distance = u.distance(e.position, first.entity.position) }
end

-- The lure (module header): her walk to her stand off the live unit nearest the backline, her
-- shot once there; nil when no unit is reachable off the worms.
local function lure(order, e, nums)
  local home = order.backline.home
  local worms = {}
  for _, rec in ipairs((standing(order, home))) do
    worms[#worms + 1] = rec.entity
  end
  local found = M.units_of(order)
  table.sort(found, function(a, b)
    return u.distance(a.position, home) < u.distance(b.position, home)
  end)
  for _, unit in ipairs(found) do
    local stand = u.toward(unit.position, home, nums.range - u.ARRIVE)
    if threat.off_worms(e, stand, worms) then
      if u.distance(e.position, unit.position) <= nums.range then
        return { target = unit }
      end
      return { walk = stand }
    end
  end
  return nil
end

-- Her move while the lure waits for her heal (module header): not healed (HEAL_SHARE, as before she
-- walks into a structure's reach), back at the backline's home to heal there; healed, nil (and her
-- heal's start forgotten). Not healed within her heal's time (combat_threat.heal_ticks: the units
-- keep her from it) over an unbroken run of her looks -- a look passed without this move (a flight,
-- another stage) starts it afresh --, false and why: the order cannot go on.
local function lure_heal(order, cid, e)
  order.unhealed = order.unhealed or {}
  if e.health >= threat.HEAL_SHARE * e.max_health then
    order.unhealed[cid] = nil
    return nil
  end
  local mark = order.unhealed[cid]
  if not (type(mark) == "table" and game.tick - mark.last <= threat.LOOK_TICKS) then
    mark = { since = game.tick }
  end
  mark.last = game.tick
  order.unhealed[cid] = mark
  local since = mark.since
  if game.tick - since > threat.heal_ticks(e) then
    return false, string.format("the units keep #%d from healing (%d %% of her health after %d ticks)",
      cid, math.floor(100 * e.health / e.max_health), game.tick - since)
  end
  local home = order.backline.home
  return u.distance(e.position, home) <= u.ARRIVE and { stand = true } or { walk = home }
end

-- The health she spends leaving the reach of the order's standing worms that hold her: their
-- damage a second to her (nums.by_name) over her run out of the farthest of those reaches.
local function exit_damage(order, e, nums)
  local fire, way = 0, 0
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid and part.type == "turret" then
      local out = numbers.reach(part.name) - u.distance(e.position, part.position)
      if out > 0 then
        local row = nums.by_name[part.name]
        fire, way = fire + (row and row.dps or 0), math.max(way, out)
      end
    end
  end
  return fire * way / (threat.run_speed(e) * 60)
end

-- Her move in a camp's fight: to its centre (the loop engages its units as the order's expected
-- fight), fled from below the reserve.
local function camp_move(order, e)
  local centre = { x = order.camp.x, y = order.camp.y }
  if e.health < threat.RESERVE_SHARE * e.max_health then
    return { flee = centre }
  end
  return u.distance(e.position, centre) <= u.ARRIVE and { stand = true } or { walk = centre }
end

-- Whether her worm technique keeps her on the move (its spit then the technique's own, the fire
-- its judge counted): this look's move a step, and her body moved at least half a look's run since
-- the last look's step (a step that leaves her standing -- blocked, or in place -- is no move).
local function moved(e, was, move)
  if move.step == nil then
    return false
  end
  return not (was and was.at) or u.distance(was.at, e.position) >= threat.look_run(e) / 2
end

-- Her move at a structure (a spawner, or a worm by its technique): false and why when the order
-- cannot go on.
local function at_structure(order, cid, e, target, nums)
  local move, why = worm_fight.move(order, cid, e, target, nums)
  if move == false then
    return move, why
  elseif move ~= nil then
    local q = target.entity.position
    local off = move.off or worm_fight.stand_off(order, e, nums)
    local was, at = order.technique_step[cid], { x = e.position.x, y = e.position.y }
    order.technique_step[cid] = { unit = target.entity.unit_number, x = q.x, y = q.y, off = off,
      at = at, moving = moved(e, was, move) and game.tick or nil }
    return move, why
  end
  local reach = threat.structure_reach(target.entity.name, e)
  if target.distance > reach and e.health < threat.HEAL_SHARE * e.max_health then
    return { stand = true } -- (healed before she goes in)
  end
  local range = nums.range - u.ARRIVE
  if target.distance <= range then
    return { target = target.entity }
  end
  return { walk = u.toward(target.entity.position, e.position, range) }
end

function M.move(order, cid, e, nums)
  if order.camp then
    return camp_move(order, e)
  end
  order.technique_step = order.technique_step or {}
  order.technique_step[cid] = nil
  local target = M.target(order, e)
  if not target then
    return place.pickup(order, cid, e) or { stand = true } -- (every structure killed)
  end
  local units = M.stage(order) == "units"
  local move, why
  if units then
    move, why = lure_heal(order, cid, e) -- (her heal first: the lure's own flight ends at home)
  end
  if move ~= nil then
    return move, why
  end
  local reserve = math.max(threat.RESERVE_SHARE * e.max_health, exit_damage(order, e, nums))
  if e.health < reserve then
    return { flee = target.entity.position }
  end
  move = units and lure(order, e, nums)
  if move then
    return move
  end
  if order.backline and not units then -- (between the rounds: no unit live)
    move = place.place_move(order, cid, e, true) or repair.move(order, cid, e, repair.damaged(order, e))
    if move then
      return move
    end
  end
  return at_structure(order, cid, e, target, nums)
end

return M
