-- The base map's query channel (factorio-ai P1, docs/mod_base_map.md): Python's picture of the
-- base -- the count, position and state of every building, and the contents of the ones it
-- asks for -- read from the map (commands/base_map.lua) instead of RCON scans and inline Lua.
-- Every answer is compact (rows as arrays) and paged, so an RCON reply stays bounded.
--
-- /fac_map_changes <since_seq>          the changes after since_seq, oldest first
-- /fac_map_list <after_unit> [types]    the buildings with a unit number above after_unit
-- /fac_map_counts [types]               the count of each building by name and state
-- /fac_map_contents <x> <y> <radius> <types|all> [after_unit]
--                                       what the buildings round (x, y) hold
-- /fac_map_entity <unit> | <x> <y> [types]
--                                       one building in full
-- /fac_map_room <item> <x> <y> [<x> <y> ...]
--                                       how many of item each chest at the spots takes now
-- /fac_map_served <x> <y> <types|all>   the inserters and drills that feed or empty a building
-- /fac_map_carries <item> <x> <y>       whether a belt or the belts upstream of it carry item
-- (types: a comma list of entity types; the reply shapes are in docs/mod_base_map.md)
local u = require("commands.init")
local base_map = require("commands.base_map")
local roles = require("commands.chest_roles")
local entity_at = require("commands.entity_at")

local M = {}

M.CHANGES_PAGE = 500
M.LIST_PAGE = 300
M.CONTENTS_PAGE = 100
M.ROOM_SPOTS = 50
M.SERVED_REACH = 3 -- tiles round a building's box an inserter or drill serving it stands within
M.CARRY_WALK = 40 -- belts a carries read looks at, the asked one and those upstream of it

-- defines.entity_status number -> its name
local STATUS_NAMES = {}
for name, value in pairs(defines.entity_status) do
  STATUS_NAMES[value] = name
end

-- The inventories a contents row reads, by building type: {short name, inventory index}.
local CRAFTER = {
  { "fuel", defines.inventory.fuel },
  { "in", defines.inventory.crafter_input },
  { "out", defines.inventory.crafter_output },
}
local CHEST = { { "chest", defines.inventory.chest } }
local CHEST_TYPES = { "container", "logistic-container" }
local BURNER = { { "fuel", defines.inventory.fuel } }
-- the buildings that feed or empty another one (/fac_map_served)
local LINK_TYPES = { "inserter", "mining-drill" }
-- the belt pieces a carries read starts on
local WALK_TYPES = { "transport-belt", "underground-belt" }
local INVENTORIES = {
  container = CHEST,
  ["logistic-container"] = CHEST,
  furnace = CRAFTER,
  ["assembling-machine"] = CRAFTER,
  ["mining-drill"] = BURNER,
  boiler = BURNER,
  inserter = BURNER,
  lab = { { "in", defines.inventory.lab_input } },
}

-- The entity's state's name, or nil for a building that has none (a belt, a pole).
function M.status_of(e)
  local s = e.status
  return s and STATUS_NAMES[s]
end

-- A comma list of types as a list, or nil for "" / "all".
local function types_of(text)
  if text == nil or text == "" or text == "all" then
    return nil
  end
  local out = {}
  for t in text:gmatch("[^,]+") do
    out[#out + 1] = t
  end
  return out
end

-- {item = count} of one inventory, or nil when it is empty.
local function counts(inv)
  if not inv or inv.is_empty() then
    return nil
  end
  local out = {}
  for _, it in pairs(inv.get_contents()) do
    out[it.name] = (out[it.name] or 0) + it.count
  end
  return out
end

-- the belt pieces: what both lanes carry is their content ("belt")
local BELTS = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true }

-- {item = count} on every lane of the belt piece `e`, or nil when it carries nothing.
local function belt_counts(e)
  local out
  for i = 1, e.get_max_transport_line_index() do
    for _, it in pairs(e.get_transport_line(i).get_contents()) do
      out = out or {}
      out[it.name] = (out[it.name] or 0) + it.count
    end
  end
  return out
end

-- the buildings whose module slots a contents row reads (factorio-ai P10: the drills' modules)
local MODULE_HOLDERS = { ["mining-drill"] = true, ["assembling-machine"] = true, furnace = true, lab = true }

-- {item = count} of a module inventory -- a module of a quality other than normal as
-- "name@quality" -- or nil when it is empty.
local function module_counts(inv)
  if inv.is_empty() then
    return nil
  end
  local out = {}
  for _, it in pairs(inv.get_contents()) do
    local key = (it.quality and it.quality ~= "normal") and (it.name .. "@" .. it.quality) or it.name
    out[key] = (out[key] or 0) + it.count
  end
  return out
end

-- The module inventory of a building that holds modules, or nil.
local function module_inventory(e)
  if not MODULE_HOLDERS[e.type] then
    return nil
  end
  local inv = e.get_module_inventory()
  return (inv and #inv > 0) and inv or nil
end

-- {short name = {item = count}} of the entity's non-empty inventories (a belt piece's lanes:
-- "belt"; its module slots: "modules"), or nil (an electric machine has no fuel inventory:
-- get_inventory gives nil).
local function contents_of(e)
  if BELTS[e.type] then
    local held = belt_counts(e)
    return held and { belt = held }
  end
  local out
  for _, pair in ipairs(INVENTORIES[e.type] or {}) do
    local held = counts(e.get_inventory(pair[2]))
    if held then
      out = out or {}
      out[pair[1]] = held
    end
  end
  local modules = module_inventory(e)
  local held = modules and module_counts(modules)
  if held then
    out = out or {}
    out.modules = held
  end
  return out
end

-- The empty module slots of a building that holds modules (nil: none, or no module slots).
local function module_slots_free(e)
  local modules = module_inventory(e)
  local free = modules and modules.count_empty_stacks() or 0
  return free > 0 and free or nil
end

-- The entities sorted by unit number, those at or under `after` left out, cut to `page`:
-- the page and the unit to ask after for the next one (nil: none left).
local function page_after(entities, after, page)
  local rows = {}
  for _, e in ipairs(entities) do
    if e.unit_number > after then
      rows[#rows + 1] = e
    end
  end
  table.sort(rows, function(a, b)
    return a.unit_number < b.unit_number
  end)
  local out = {}
  for i = 1, math.min(#rows, page) do
    out[i] = rows[i]
  end
  local next_unit = #rows > page and out[#out].unit_number or nil
  return out, next_unit
end

-- The surface Python's queries are about: the first companion's, else the first surface.
local function query_surface()
  for _, c in pairs(storage.companions or {}) do
    if c.entity and c.entity.valid then
      return c.entity.surface
    end
  end
  return game.surfaces[1]
end

-- {seq, changes = [[seq, op, unit, name, x, y, surface, player]], more, lost, filled}: lost when
-- changes after since_seq have left the ring already, or since_seq lies past seq (Python
-- lists the map again then); filled false while the first full read goes on (its buildings
-- come with no change: Python lists the map again once it is filled).
function M.changes(since)
  local b = base_map.book()
  local ring, out = b.ring, {}
  local oldest = ring[1] and ring[1][1] or (b.seq + 1)
  for _, ch in ipairs(ring) do
    if ch[1] > since and #out < M.CHANGES_PAGE then
      out[#out + 1] = ch
    end
  end
  local last = out[#out] and out[#out][1] or since
  -- (since past seq: a reader of another save or session -- it lists the map again)
  local lost = since > b.seq or (since + 1 < oldest and since < b.seq)
  return { seq = b.seq, changes = out, more = last < b.seq, lost = lost, filled = b.filled == true }
end

-- {seq, rows = [[unit, name, x, y, direction, status, player]], next, filled}: a page of the
-- map (player: a human player placed it -- entity_at.player_built, read now).
function M.list(after, types)
  local b = base_map.book()
  local entities = base_map.find { surface = query_surface(), type = types }
  local page, next_unit = page_after(entities, after, M.LIST_PAGE)
  local rows = {}
  for i, e in ipairs(page) do
    rows[i] = {
      e.unit_number,
      e.name,
      e.position.x,
      e.position.y,
      e.direction,
      M.status_of(e) or "",
      entity_at.player_built(e),
    }
  end
  return { seq = b.seq, rows = rows, next = next_unit, count = #rows, filled = b.filled == true }
end

-- {total, names = {name = {count, states = {state = n}}}}: the buildings by name and state.
function M.counts(types)
  local names, total = {}, 0
  for _, e in ipairs(base_map.find { surface = query_surface(), type = types }) do
    local row = names[e.name] or { count = 0, states = {} }
    names[e.name] = row
    row.count = row.count + 1
    local s = M.status_of(e)
    if s then
      row.states[s] = (row.states[s] or 0) + 1
    end
    total = total + 1
  end
  return { total = total, names = names }
end

-- {rows = [{u, n, x, y, inv, mf}], next}: what the buildings within radius of (x, y) hold, and
-- a module holder's empty module slots ("mf"; a building that holds nothing and has no empty
-- module slot has no row).
function M.contents(x, y, radius, types, after)
  local at = { x = x, y = y }
  local entities = base_map.find { surface = query_surface(), position = at, radius = radius, type = types }
  local held, inv_of, free_of = {}, {}, {}
  for _, e in ipairs(entities) do
    local inv, free = contents_of(e), module_slots_free(e)
    if inv or free then
      held[#held + 1] = e
      inv_of[e.unit_number], free_of[e.unit_number] = inv, free
    end
  end
  local page, next_unit = page_after(held, after, M.CONTENTS_PAGE)
  local rows = {}
  for i, e in ipairs(page) do
    local unit = e.unit_number
    local pos = e.position
    rows[i] = { u = unit, n = e.name, x = pos.x, y = pos.y, inv = inv_of[unit], mf = free_of[unit] }
  end
  return { rows = rows, next = next_unit, count = #rows }
end

-- {{item = count}, ...}: what each lane of the belt piece `e` carries (an empty lane: {}).
local function lane_counts(e)
  local lanes = {}
  for i = 1, e.get_max_transport_line_index() do
    local lane = {}
    for _, it in pairs(e.get_transport_line(i).get_contents()) do
      lane[it.name] = (lane[it.name] or 0) + it.count
    end
    lanes[i] = lane
  end
  return lanes
end

-- The resource a mining drill's mining target is, or nil (the target is filled only once the
-- drill has run).
local function target_of(e)
  local target = e.mining_target
  return target and target.valid and target.name or nil
end

-- The resource a mining drill mines: its mining target, else the resource in its mining area
-- nearest the drill's centre (ties by name; the area holds at most its own tiles, so the scan is
-- bounded), or nil.
local function ore_of(e)
  local target = target_of(e)
  if target then
    return target
  end
  local best, best_d
  local c = e.position
  for _, r in pairs(e.surface.find_entities_filtered { type = "resource", area = e.mining_area }) do
    local d = (r.position.x - c.x) ^ 2 + (r.position.y - c.y) ^ 2
    if not best_d or d < best_d or (d == best_d and r.name < best) then
      best, best_d = r.name, d
    end
  end
  return best
end

local function xy(position)
  return { x = position.x, y = position.y }
end

-- The links of a building to its neighbours, set on `out`: a belt piece's lanes, an
-- inserter's pickup and drop spots, a drill's drop spot and ore, and whether an electric
-- building has power.
local function add_links(e, out)
  if BELTS[e.type] then
    out.lanes = lane_counts(e)
  elseif e.type == "inserter" then
    out.pickup, out.drop = xy(e.pickup_position), xy(e.drop_position)
  elseif e.type == "mining-drill" then
    out.drop, out.ore, out.mining = xy(e.drop_position), ore_of(e), target_of(e)
  end
  if e.is_connected_to_electric_network() then
    out.powered = e.energy > 0
  end
end

-- One building in full: its place, state, recipe, contents, links and chest role, or nil.
function M.entity(e)
  local out = {
    unit = e.unit_number,
    name = e.name,
    type = e.type,
    x = e.position.x,
    y = e.position.y,
    direction = e.direction,
    status = M.status_of(e),
    inv = contents_of(e),
  }
  if e.type == "assembling-machine" or e.type == "furnace" then
    local recipe = e.get_recipe() or (e.type == "furnace" and e.previous_recipe)
    out.recipe = recipe and recipe.name
  end
  add_links(e, out)
  local r = roles.get(e)
  if r then
    out.role, out.kind, out.item, out.at = r.role, roles.kind_of(r), r.item, r.at
  end
  return out
end

-- {rooms = [n, ...]}: how many of `item` the chest nearest each spot (within half a tile)
-- takes now, in order; -1 where no chest stands.
function M.rooms(item, spots)
  local surface, rooms = query_surface(), {}
  for i, spot in ipairs(spots) do
    local chest = base_map.nearest(surface, spot, 0.5, CHEST_TYPES)
    local inv = chest and chest.get_inventory(defines.inventory.chest)
    rooms[i] = inv and inv.get_insertable_count(item) or -1
  end
  return { rooms = rooms }
end

-- Whether the position `p` lies in `box` (its edges included).
local function inside(box, p)
  local lt, rb = box.left_top, box.right_bottom
  return p.x >= lt.x and p.x <= rb.x and p.y >= lt.y and p.y <= rb.y
end

-- The chest nearest `spot` within half a tile as {u, n, x, y}, or nil.
local function chest_at(surface, spot)
  local chest = base_map.nearest(surface, spot, 0.5, CHEST_TYPES)
  return chest and { u = chest.unit_number, n = chest.name, x = chest.position.x, y = chest.position.y }
end

-- The link of the inserter or drill `e` to `box`, or nil: "in" when it drops into the box, "out"
-- when an inserter picks from it; an inserter's other end ("other") and the chest standing there.
local function link_of(surface, e, box)
  local side, other
  if inside(box, e.drop_position) then
    side = "in"
    other = e.type == "inserter" and e.pickup_position or nil
  elseif e.type == "inserter" and inside(box, e.pickup_position) then
    side, other = "out", e.drop_position
  else
    return nil
  end
  local p = e.position
  local row = { e = side, u = e.unit_number, n = e.name, t = e.type, x = p.x, y = p.y, dir = e.direction }
  if other then
    row.other = xy(other)
    row.chest = chest_at(surface, other)
  end
  return row
end

-- {unit, name, type, x, y, links = [{e, u, n, t, x, y, dir, other, chest}]}: the building and
-- every inserter or drill within SERVED_REACH of its box that drops into it or picks from it,
-- by unit number.
function M.served(building)
  local surface, box = building.surface, building.bounding_box
  local reach = {
    left_top = { x = box.left_top.x - M.SERVED_REACH, y = box.left_top.y - M.SERVED_REACH },
    right_bottom = { x = box.right_bottom.x + M.SERVED_REACH, y = box.right_bottom.y + M.SERVED_REACH },
  }
  local radius = u.distance(reach.left_top, reach.right_bottom) / 2 + 1
  local found = base_map.find { surface = surface, position = building.position, radius = radius,
    type = LINK_TYPES }
  table.sort(found, function(a, b)
    return a.unit_number < b.unit_number
  end)
  local links = {}
  for _, e in ipairs(found) do
    local near = e.unit_number ~= building.unit_number and inside(reach, e.position)
    local row = near and link_of(surface, e, box)
    if row then
      links[#links + 1] = row
    end
  end
  local p = building.position
  local unit, name, kind = building.unit_number, building.name, building.type
  return { unit = unit, name = name, type = kind, x = p.x, y = p.y, links = links }
end

-- Whether the belt piece `belt` or one of the belts upstream of it (its inputs -- at an
-- underground exit the belts side-loading into it too -- and an underground exit's entrance;
-- nearest first, each belt once, CARRY_WALK belts at most) carries `item` on a lane.
function M.carries(belt, item)
  local seen, queue, i = { [belt.unit_number] = true }, { belt }, 1
  while i <= #queue and i <= M.CARRY_WALK do
    local b = queue[i]
    i = i + 1
    for line = 1, b.get_max_transport_line_index() do
      if b.get_transport_line(line).get_item_count(item) > 0 then
        return true
      end
    end
    local exit = b.type == "underground-belt" and b.belt_to_ground_type == "output"
    local upstream = { exit and b.underground_belt_neighbour or nil }
    for _, up in pairs(b.belt_neighbours.inputs or {}) do
      upstream[#upstream + 1] = up
    end
    for _, up in pairs(upstream) do
      if up.valid and not seen[up.unit_number] then
        seen[up.unit_number] = true
        queue[#queue + 1] = up
      end
    end
  end
  return false
end

-- The map's building with `unit`, or the nearest within a tile of (x, y) of the types (all when
-- none are given), or nil.
local function building_of(args)
  if args[2] == "" then
    local entry = base_map.book().entries[tonumber(args[1])]
    return entry and entry.entity.valid and entry.entity or nil
  end
  local x, y = tonumber(args[1]), tonumber(args[2])
  return x and y and base_map.nearest(query_surface(), { x = x, y = y }, 1, types_of(args[3])) or nil
end

commands.add_command("fac_map_changes", nil, function(cmd)
  u.safe_command(function()
    u.json_response(M.changes(tonumber(cmd.parameter) or 0))
  end)
end)

commands.add_command("fac_map_list", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%d*)%s*(%S*)$", cmd.parameter or "")
    u.json_response(M.list(tonumber(args[1]) or 0, types_of(args[2])))
  end)
end)

commands.add_command("fac_map_counts", nil, function(cmd)
  u.safe_command(function()
    u.json_response(M.counts(types_of(cmd.parameter)))
  end)
end)

local CONTENTS_USAGE = "Usage: fac_map_contents <x> <y> <radius> <types|all> [after_unit]"
commands.add_command("fac_map_contents", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%-?[%d.]+)%s+(%-?[%d.]+)%s+([%d.]+)%s+(%S+)%s*(%d*)$", cmd.parameter or "")
    local x, y, radius = tonumber(args[1]), tonumber(args[2]), tonumber(args[3])
    if not (x and y and radius) then
      u.error_response(CONTENTS_USAGE)
      return
    end
    u.json_response(M.contents(x, y, radius, types_of(args[4]), tonumber(args[5]) or 0))
  end)
end)

local ROOM_USAGE = "Usage: fac_map_room <item> <x> <y> [<x> <y> ...] (at most 50 spots)"
commands.add_command("fac_map_room", nil, function(cmd)
  u.safe_command(function()
    local words = u.words(cmd.parameter)
    local item, spots = words[1], {}
    for i = 2, #words - 1, 2 do
      local x, y = tonumber(words[i]), tonumber(words[i + 1])
      if not (x and y) then
        break
      end
      spots[#spots + 1] = { x = x, y = y }
    end
    local valid = item and prototypes.item[item] and #spots > 0 and #spots <= M.ROOM_SPOTS
    if not valid or #words ~= 1 + 2 * #spots then
      u.error_response(ROOM_USAGE)
      return
    end
    u.json_response(M.rooms(item, spots))
  end)
end)

commands.add_command("fac_map_entity", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%-?[%d.]+)%s*(%-?[%d.]*)%s*(%S*)$", cmd.parameter or "")
    local e = args[1] and building_of(args)
    if not e then
      u.json_response({ error = "no building at " .. tostring(cmd.parameter) })
      return
    end
    u.json_response(M.entity(e))
  end)
end)

local SERVED_USAGE = "Usage: fac_map_served <x> <y> <types|all>"
commands.add_command("fac_map_served", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%-?[%d.]+)%s+(%-?[%d.]+)%s*(%S*)$", cmd.parameter or "")
    local x, y = tonumber(args[1]), tonumber(args[2])
    if not (x and y) then
      u.error_response(SERVED_USAGE)
      return
    end
    local e = base_map.nearest(query_surface(), { x = x, y = y }, 1, types_of(args[3]))
    if not e then
      u.json_response({ error = "no building at " .. tostring(cmd.parameter) })
      return
    end
    u.json_response(M.served(e))
  end)
end)

local CARRIES_USAGE = "Usage: fac_map_carries <item> <x> <y>"
commands.add_command("fac_map_carries", nil, function(cmd)
  u.safe_command(function()
    local words = u.words(cmd.parameter)
    local item, x, y = words[1], tonumber(words[2]), tonumber(words[3])
    if #words ~= 3 or not (item and prototypes.item[item] and x and y) then
      u.error_response(CARRIES_USAGE)
      return
    end
    local belt = base_map.nearest(query_surface(), { x = x, y = y }, 0.5, WALK_TYPES)
    if not belt then
      u.json_response({ error = "no belt at " .. tostring(cmd.parameter) })
      return
    end
    u.json_response({ carries = M.carries(belt, item) })
  end)
end)

return M
