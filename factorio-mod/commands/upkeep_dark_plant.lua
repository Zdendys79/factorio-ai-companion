-- A base gone wholly dark, started again by hand (factorio-ai P4).
--
-- Why: a hungry boiler a belt has reached is never fed by hand -- its belt's cause is repaired
-- (P4, P15). The one exception is a base gone dark: no engine gives power and no coal comes, so
-- the electric coal drills and the inserters that would bring the coal back stand too, and nothing
-- repairs itself. Then its boilers are fed by hand, wood first (there is always too much of it),
-- coal only without wood, until coal comes again. Its burner coal drills likewise: a coal line of
-- burner drills fed from its own belt never starts again once that belt ran empty, and the
-- electric line replacing it needs plates the furnaces make only with coal -- what matters is
-- that no coal comes, not the missing steam (Zdendys: a base gone dark without coal may pass
-- the ban on hand feeding).
-- What: judge(c, cid, boilers, belt_fed) -- the one question, at one place: the plant a belt has
-- reached (belt_fed; before that its boilers are hand-fed by the ordinary rule) is dark once no
-- engine connected to an electric network holds steam (one on none counts not), for
-- DARK_TICKS -- what a boiler holds does not count: one without water or cut off from the engines
-- gives no power whatever it holds; no boiler with water at all is the pump's fault, told, no dark
-- base. Dark, it stays so until coal lies on a boiler's belt at the pickup of an inserter that can
-- move (not one without power or fuel, nor one switched off); then she stops -- the wood burns
-- down and the inserter puts the coal in (a boiler has one fuel slot, base entities.lua
-- fuel_inventory_size = 1, and a slot holding wood takes no coal) -- and the plant is dark again
-- only after DARK_TICKS without power. While dark, every boiler of it that has water and holds no
-- fuel gets a small portion (PORTION_J) of what is there now: wood in her bag, wood in a place she
-- may take from, coal in her bag, coal in such a place, else a seen tree near the boiler felled --
-- what the scan and her open tasks promised to the boilers before subtracted (need(c, cid, e,
-- promised): the boiler's need, its fuel and the step that gets it; a boiler whose task is open
-- keeps the need of that task). starved_drills(c, cid, boilers, belt_fed): the burner drills on
-- coal, fed so too after the boilers (ranked DRILL_P), nearest to the plant first, once no
-- burner coal drill has worked onto a belt, no electric one has run on a network with power and
-- no coal lay at a boiler's pickup for DARK_TICKS (the plant a belt has reached), until coal lies
-- there; none while an electric drill runs on coal. Either state on, none of her fuel is put away
-- (upkeep_dark_book.restarting, upkeep_fuel_keep). A boiler lost or added counts at the next
-- scan; one held off after a failure or in a danger is the scan's (upkeep_scan_burners.is_off,
-- add) and a fight holds the task as any upkeep task's.
-- status(cid): {began} for /fac_upkeep.
local R = require("commands.reservations")
local base_map = require("commands.base_map")
local Fetch = require("commands.task_pool_fetch")
local seen_map = require("commands.seen_map")
local Logs = require("commands.upkeep_logs")
local pos_key = require("commands.map_keys").pos_key
local u = require("commands.init")
local N = require("commands.upkeep_need")
local Book = require("commands.upkeep_dark_book")
local attack_book = require("commands.attack_book")
local priority = require("commands.priority")

local M = {}

-- the ticks without power before the plant counts as dark
M.DARK_TICKS = 1800
-- one portion's energy: about 11 s of a boiler at its 1.8 MW (10 wood, 5 coal)
M.PORTION_J = 2e7
-- how near a boiler a tree counts as wood to be had
M.TREE_NEAR = 32
-- a starved coal drill's rank: below a dark boiler's (upkeep_need.PLANT_P), above every other need
M.DRILL_P = N.PLANT_P - 1
-- its rank in an attack on her surface: below the arms (upkeep_carry.ARMS_PRIORITY, the turrets'
-- ammo: the defence in an attack first, P28), above every build
M.DRILL_ATTACK_P = priority.BASE.dismantle - 1
local WATER_LOG_TICKS = 3600
local WOOD, COAL, WATER, STEAM = "wood", "coal", "water", "steam"
local BELT_TYPES = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true }

-- Whether the burner `e` holds fuel or burns.
local function fuelled(e)
  local burner = e.burner
  return burner ~= nil and (burner.currently_burning ~= nil or not burner.inventory.is_empty())
end

-- Whether an engine connected to an electric network holds steam (gives power).
local function powered(c)
  local engines = base_map.find { surface = c.entity.surface, force = c.entity.force, type = "generator" }
  for _, g in ipairs(engines) do
    if g.valid and g.electric_network_id ~= nil and g.get_fluid_count(STEAM) > 0 then
      return true
    end
  end
  return false
end

-- Whether an inserter cannot move: without power or fuel, or switched off.
local function stands(ins)
  local status, all = ins.status, defines.entity_status
  return status ~= nil
    and (status == all.no_power or status == all.no_fuel or status == all.disabled
      or status == all.disabled_by_script)
end

-- Whether coal lies on the belt an inserter that can move picks from.
local function coal_on_pickup(ins)
  local belt = ins.pickup_target
  if stands(ins) or not (belt and belt.valid and BELT_TYPES[belt.type]) then
    return false
  end
  for line = 1, belt.get_max_transport_line_index() do
    if belt.get_transport_line(line).get_item_count(COAL) > 0 then
      return true
    end
  end
  return false
end

-- Whether coal lies at the pickup of an inserter into one of `boilers`.
local function coal_comes(boilers)
  for _, e in ipairs(boilers) do
    local near = base_map.find {
      surface = e.surface, force = e.force, type = "inserter", position = e.position, radius = 3 }
    for _, ins in ipairs(near) do
      if ins.valid and ins.drop_target == e and coal_on_pickup(ins) then
        return true
      end
    end
  end
  return false
end

-- Whether a belt has reached a boiler of surface `si` (the scan's belt_fed book).
local function belt_reached(belt_fed, si)
  for _, place in pairs(belt_fed) do
    if place.si == si then
      return true
    end
  end
  return false
end

-- Whether no connected engine gives power while a boiler has water. No boiler with
-- water: the pump's fault (told), no dark base.
local function cold(c, cid, boilers)
  if powered(c) then
    return false
  end
  for _, e in ipairs(boilers) do
    if e.get_fluid_count(WATER) > 0 then
      return true
    end
  end
  Logs.log_once("dark", cid, "water", WATER_LOG_TICKS, "[ai-companion] [PLANT FAULT] no engine "
    .. "gives power and no boiler holds water: the pump's repair, no dark base")
  return false
end

-- The dark state of companion `c`'s plant (`boilers`: its surface's boilers), nil while it is
-- not dark (module header); its begin and end logged.
function M.judge(c, cid, boilers, belt_fed)
  local si = c.entity.surface.index
  local st = Book.of("dark", si)
  if st.on then
    if #boilers > 0 and not coal_comes(boilers) then
      return st
    end
    log(string.format("[ai-companion] [PLANT] %s, dark for %d ticks", #boilers > 0
      and "coal comes again: the dark base's boilers are fed by their belt alone"
      or "no boiler of the plant stands: the dark base's restart ends", game.tick - st.began))
    Book.clear("dark", si)
    return nil
  end
  if #boilers == 0 or not belt_reached(belt_fed, si) or not cold(c, cid, boilers) then
    st.since = nil
    return nil
  end
  st.since = st.since or game.tick
  if game.tick - st.since < M.DARK_TICKS then
    return nil
  end
  st.on, st.began = true, game.tick
  log("[ai-companion] [PLANT FAULT] the base is dark: no engine gives power -- its boilers fed "
    .. "by hand, wood first, until coal comes on their belts")
  return st
end

-- Whether a seen tree stands within TREE_NEAR of `pos`.
local function tree_near(surface, pos)
  local trees = surface.find_entities_filtered { type = "tree", position = pos, radius = M.TREE_NEAR }
  for _, tree in pairs(trees) do
    if tree.valid and seen_map.is_seen(surface.index, tree.position.x, tree.position.y) then
      return true
    end
  end
  return false
end

-- A portion of `item`: its count.
local function portion(item)
  return math.ceil(M.PORTION_J / prototypes.item[item].fuel_value)
end

-- The fuel her open tasks `mine` still fetch from places for boilers (a first step that gets it
-- without mining), booked in `promised` once a scan: what her bag holds of it is reserved already.
local function book_open(mine, promised)
  promised.open_booked = true
  for _, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" and #t.steps > 1 and t.steps[1].no_mine == "never" then
      local fuel = t.steps[#t.steps]
      local key = fuel.item .. "@place"
      promised[key] = (promised[key] or 0) + fuel.count - R.own_unused(t, fuel.item)
    end
  end
end

-- What a portion for the boiler `e` is now: item, count and the ensure_item step that gets it
-- (nil: she holds it), or nil (nothing to be had); `promised` (item -> count, from her bag, and
-- "item@place" -> count, from the places): what this scan gave the boilers before, booked (the
-- places' promises against all they hold together).
local function fuel_now(c, cid, e, promised)
  local bag = c.entity.get_main_inventory()
  for _, item in ipairs({ WOOD, COAL }) do
    local free = bag.get_item_count(item) - R.get(cid, item) - (promised[item] or 0)
    if free > 0 then
      local count = math.min(free, portion(item))
      promised[item] = (promised[item] or 0) + count
      return item, count, nil
    end
    local from_places = (promised[item .. "@place"] or 0) + portion(item)
    if from_places <= Fetch.held_in_places(c, item) then
      promised[item .. "@place"] = from_places
      local step = { type = "ensure_item", item = item, count = portion(item), no_mine = "never" }
      return item, portion(item), step
    end
  end
  if tree_near(e.surface, e.position) then
    return WOOD, portion(WOOD), { type = "ensure_item", item = WOOD, count = portion(WOOD) }
  end
  return nil
end

-- The need of a dark plant's boiler `e` that has water and holds no fuel, or of a coal drill of
-- starved_drills holding none: its fuel (dark_fuel, portion) and the step that gets it (get; a
-- boiler's ranked first by upkeep_need.plant_first); nil when it holds fuel, a boiler has no water
-- or no fuel is to be had (fuel_now's `promised`); the need of its open task kept as it is.
function M.need(c, cid, e, promised)
  if fuelled(e) or (e.type == "boiler" and e.get_fluid_count(WATER) <= 0) then
    return nil
  end
  local mine = (storage.upkeep.tasks or {})[cid] or {}
  if not promised.open_booked then
    book_open(mine, promised)
  end
  local p = 0 -- (a boiler's: upkeep_need.plant_first)
  if e.type ~= "boiler" then
    p = attack_book.hot(e.surface.index) and M.DRILL_ATTACK_P or M.DRILL_P
  end
  local open = storage.tasks[mine[pos_key(e.position)] or 0]
  if open and open.status == "active" then -- (its fuel promised already: its need stays)
    local fuel = open.steps[#open.steps]
    return { p = p, t = 0, fill = 0, dark_fuel = fuel.item, portion = fuel.count }
  end
  local item, count, get = fuel_now(c, cid, e, promised)
  if not item then
    Logs.log_once("dark", cid, "none", WATER_LOG_TICKS, "[ai-companion] [PLANT FAULT] the base is "
      .. "dark and no wood or coal is to be had for a boiler or coal drill more: it is not started "
      .. "by hand")
    return nil
  end
  return { p = p, t = 0, fill = 0, dark_fuel = item, portion = count, get = get }
end

-- Whether the electric drill `d` stands on a network that has power (one on none, or without
-- power, brings no coal back).
local function electric_runs(d)
  local status, all = d.status, defines.entity_status
  return d.electric_network_id ~= nil and status ~= all.no_power and status ~= all.low_power
end

-- Whether the burner drill `d` works onto a belt (a pair working into its own chest brings the
-- plant no coal).
local function works_onto_belt(d)
  local drop = d.drop_target
  return d.status == defines.entity_status.working and drop ~= nil and drop.valid
    and BELT_TYPES[drop.type] == true
end

-- The coal drills of the plant `boilers`' surface: the burner ones nearest to a boiler first,
-- whether an electric one runs (electric_runs), whether a burner one works onto a belt.
local function coal_drills(c, boilers)
  local near, electric, working = {}, false, false
  local where = { surface = c.entity.surface, force = c.entity.force, type = "mining-drill" }
  for _, d in pairs(base_map.find(where)) do
    local target = d.valid and d.mining_target
    if target and target.valid and target.name == COAL then
      electric = electric or (d.burner == nil and electric_runs(d))
      working = working or (d.burner ~= nil and works_onto_belt(d))
      local dist = math.huge
      for _, b in ipairs(boilers) do
        dist = math.min(dist, u.distance(d.position, b.position))
      end
      if d.burner then
        near[#near + 1] = { e = d, dist = dist }
      end
    end
  end
  table.sort(near, function(a, b)
    return a.dist < b.dist
  end)
  local drills = {}
  for i, d in ipairs(near) do
    drills[i] = d.e
  end
  return drills, electric, working
end

-- The burner coal drills to be fed by hand (starved_drills in the module's head), nearest to the
-- plant first; {} at every other time.
function M.starved_drills(c, cid, boilers, belt_fed)
  local si = c.entity.surface.index
  local st = Book.of("coal_gone", si)
  local drills, electric, working = coal_drills(c, boilers)
  if st.on then
    if #boilers > 0 and not (electric or coal_comes(boilers)) then
      return drills
    end
    log(string.format("[ai-companion] [PLANT] %s, without coal for %d ticks", #boilers > 0
      and "coal comes again: the burner coal drills are fed by their belts alone"
      or "no boiler of the plant stands: the coal drills' restart ends", game.tick - st.began))
    Book.clear("coal_gone", si)
    return {}
  end
  if #drills == 0 or electric or working or #boilers == 0 or not belt_reached(belt_fed, si)
    or coal_comes(boilers) then
    st.since = nil
    return {}
  end
  st.since = st.since or game.tick
  if game.tick - st.since < M.DARK_TICKS then
    return {}
  end
  st.on, st.began = true, game.tick
  Logs.log_once("dark", cid, "drills", WATER_LOG_TICKS, "[ai-companion] [PLANT FAULT] no coal "
    .. "drill works and no coal comes: the burner coal drills fed by hand, wood first, until coal "
    .. "comes on the boilers' belts")
  return drills
end

-- The dark state of companion `cid`'s surface for /fac_upkeep: {began}, or nil.
function M.status(cid)
  local c = (storage.companions or {})[cid]
  local si = c and c.entity and c.entity.valid and c.entity.surface.index
  local st = si and storage.upkeep and (storage.upkeep.dark or {})[si]
  return st and st.on and { began = st.began } or nil
end

return M
