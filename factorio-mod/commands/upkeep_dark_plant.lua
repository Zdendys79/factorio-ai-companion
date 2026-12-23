-- A base gone wholly dark, started again by hand (factorio-ai P4).
--
-- Why: a hungry boiler a belt has reached is never fed by hand -- its belt's cause is repaired
-- (P4, P15). The one exception is a base gone dark: no engine gives power and no coal comes, so
-- the electric coal drills and the inserters that would bring the coal back stand too, and nothing
-- repairs itself. Then its boilers are fed by hand, wood first (there is always too much of it),
-- coal only without wood, until coal comes again (Zdendys).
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
-- keeps the need of that task). A boiler lost or added counts at the next
-- scan; one held off after a failure or in a danger is the scan's (upkeep_scan_burners.is_off,
-- add) and a fight holds the task as any upkeep task's.
-- status(cid): {began} for /fac_upkeep.
local R = require("commands.reservations")
local base_map = require("commands.base_map")
local Fetch = require("commands.task_pool_fetch")
local seen_map = require("commands.seen_map")
local Logs = require("commands.upkeep_logs")
local pos_key = require("commands.map_keys").pos_key

local M = {}

-- the ticks without power before the plant counts as dark
M.DARK_TICKS = 1800
-- one portion's energy: about 11 s of a boiler at its 1.8 MW (10 wood, 5 coal)
M.PORTION_J = 2e7
-- how near a boiler a tree counts as wood to be had
M.TREE_NEAR = 32
local WATER_LOG_TICKS = 3600
local WOOD, COAL, WATER, STEAM = "wood", "coal", "water", "steam"
local BELT_TYPES = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true }

-- The dark state of surface `si`: {since = the first tick without power, on, began}.
local function book(si)
  storage.upkeep.dark = storage.upkeep.dark or {}
  storage.upkeep.dark[si] = storage.upkeep.dark[si] or {}
  return storage.upkeep.dark[si]
end

-- Whether the boiler `e` holds fuel or burns.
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
  local st = book(si)
  if st.on then
    if not coal_comes(boilers) then
      return st
    end
    log(string.format("[ai-companion] [PLANT] coal comes again: the dark base's boilers are fed "
      .. "by their belt alone, dark for %d ticks", game.tick - st.began))
    storage.upkeep.dark[si] = nil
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

-- The need of a dark plant's boiler `e` that has water and holds no fuel: a plant need
-- (upkeep_need.plant_first ranks it) with its fuel (dark_fuel, portion) and the step that gets it
-- (get); nil when it holds fuel, has no water or no fuel is to be had (fuel_now's `promised`); the
-- need of its open task kept as it is.
function M.need(c, cid, e, promised)
  if fuelled(e) or e.get_fluid_count(WATER) <= 0 then
    return nil
  end
  local mine = (storage.upkeep.tasks or {})[cid] or {}
  if not promised.open_booked then
    book_open(mine, promised)
  end
  local open = storage.tasks[mine[pos_key(e.position)] or 0]
  if open and open.status == "active" then -- (its fuel promised already: its need stays)
    local fuel = open.steps[#open.steps]
    return { p = 0, t = 0, fill = 0, dark_fuel = fuel.item, portion = fuel.count }
  end
  local item, count, get = fuel_now(c, cid, e, promised)
  if not item then
    Logs.log_once("dark", cid, "none", WATER_LOG_TICKS, "[ai-companion] [PLANT FAULT] the base is "
      .. "dark and no wood or coal is to be had for a boiler more: it is not started by hand")
    return nil
  end
  return { p = 0, t = 0, fill = 0, dark_fuel = item, portion = count, get = get }
end

-- The dark state of companion `cid`'s surface for /fac_upkeep: {began}, or nil.
function M.status(cid)
  local c = (storage.companions or {})[cid]
  local si = c and c.entity and c.entity.valid and c.entity.surface.index
  local st = si and storage.upkeep and (storage.upkeep.dark or {})[si]
  return st and st.on and { began = st.began } or nil
end

return M
