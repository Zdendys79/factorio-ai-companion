-- The base map (factorio-ai P1, docs/base_map.md, docs/mod_base_map.md): every building of the
-- players' forces -- whoever built or removed it -- kept up to date from the game's events, so
-- the upkeep, the chest roles and the gathering read the map instead of searching the surface,
-- and Python asks it (commands/base_map_query.lua) instead of reading inventories and chests
-- itself.
--
-- Kept in storage.base_map:
--   entries = {[unit_number] = {entity, name, type, surface, force, x, y, cell, player}}
--             (player: a human player placed it -- entity_at.player_built; nil in an older
--             save's entries: read as false)
--   cells   = {[surface index] = {[cell key] = {[unit_number] = true}}} (CELL-tile squares)
--   types   = {[type] = {[unit_number] = true}}
--   ring    = the last RING changes {seq, op ("+" / "-"), unit, name, x, y, surface, player},
--             seq kept
--             in `seq` (Python follows them: /fac_map_changes)
--   bounds  = {[surface index] = {x0, y0, x1, y1}} the cells ever held (the sweep's box)
--   sweep   = {surface, cx, cy} the rolling sweep's cursor; filled = true once the first
--             full read of every surface is done (fill_queue, fill_next: its chunks while it
--             lasts).
-- Changes come from the build and removal events (commands/events.lua), from the mod's own
-- placements (M.add: a create_entity raises no event) and from on_object_destroyed (every
-- entry registered). The rolling sweep reads SWEEP_CELLS cells every SWEEP_TICKS over the
-- box of the base, so a building no event told of (another mod's create_entity) is found.
-- Contents are not kept: the game raises no event when a chest's or a machine's inventory
-- changes, so a query reads them from the entity when it is asked.
local u = require("commands.init")
local entity_at = require("commands.entity_at")

local M = {}

M.CELL = 32
M.RING = 2000
M.SWEEP_TICKS = 60
M.SWEEP_CELLS = 4
M.FILL_CHUNKS = 16
-- entities of the players' forces that are no building of the base
local NOT_BUILDINGS = {
  character = true,
  ["entity-ghost"] = true,
  ["tile-ghost"] = true,
  ["item-request-proxy"] = true,
  ["construction-robot"] = true,
  ["logistic-robot"] = true,
  ["combat-robot"] = true,
  unit = true,
  corpse = true,
  -- vehicles move (no event tells of it): no building of the base
  car = true,
  ["spider-vehicle"] = true,
  locomotive = true,
  ["cargo-wagon"] = true,
  ["fluid-wagon"] = true,
  ["artillery-wagon"] = true,
}
local NOT_PLAYER_FORCES = { enemy = true, neutral = true }

-- The map's storage table, made (and its parts added) on first use: nil-safe for any older save.
function M.book()
  local b = storage.base_map or {}
  for _, k in ipairs({ "entries", "cells", "types", "ring", "bounds" }) do
    b[k] = b[k] or {}
  end
  b.seq = b.seq or 0
  storage.base_map = b
  return b
end

local function cell_key(cx, cy)
  return cx .. "," .. cy
end

local function cell_of(x, y)
  return math.floor(x / M.CELL), math.floor(y / M.CELL)
end

-- Whether `e` is a building the map keeps: valid, of a players' force, with a unit number.
function M.keeps(e)
  return e ~= nil
    and e.valid
    and e.unit_number ~= nil
    and not NOT_BUILDINGS[e.type]
    and not NOT_PLAYER_FORCES[e.force.name]
end

local function note(b, op, unit, entry)
  b.seq = b.seq + 1
  local ring = b.ring
  ring[#ring + 1] = { b.seq, op, unit, entry.name, entry.x, entry.y, entry.surface, entry.player == true }
  if #ring > M.RING then
    table.remove(ring, 1)
  end
end

local function grow_bounds(b, surface, cx, cy)
  local box = b.bounds[surface]
  if not box then
    b.bounds[surface] = { cx, cy, cx, cy }
    return
  end
  box[1], box[2] = math.min(box[1], cx), math.min(box[2], cy)
  box[3], box[4] = math.max(box[3], cx), math.max(box[4], cy)
end

-- Add the building `e` (a no-op for one the map holds or does not keep). Every placement of
-- the mod's own calls it: create_entity raises no build event.
-- `quiet`: no change noted (the first full read: Python lists the map once it is filled).
function M.add(e, quiet)
  if not M.keeps(e) then
    return
  end
  local b = M.book()
  local unit = e.unit_number
  if b.entries[unit] then
    return
  end
  local x, y = e.position.x, e.position.y
  local cx, cy = cell_of(x, y)
  local key, surface = cell_key(cx, cy), e.surface.index
  local entry = {
    entity = e,
    name = e.name,
    type = e.type,
    surface = surface,
    x = x,
    y = y,
    cell = key,
    player = entity_at.player_built(e),
  }
  b.entries[unit] = entry
  b.cells[surface] = b.cells[surface] or {}
  b.cells[surface][key] = b.cells[surface][key] or {}
  b.cells[surface][key][unit] = true
  b.types[e.type] = b.types[e.type] or {}
  b.types[e.type][unit] = true
  grow_bounds(b, surface, cx, cy)
  script.register_on_object_destroyed(e)
  if not quiet then
    note(b, "+", unit, entry)
  end
end

-- Remove the building with `unit` (a no-op for one the map does not hold).
function M.remove(unit)
  local b = M.book()
  local entry = unit and b.entries[unit]
  if not entry then
    return
  end
  b.entries[unit] = nil
  local cells = b.cells[entry.surface]
  local cell = cells and cells[entry.cell]
  if cell then
    cell[unit] = nil
    if next(cell) == nil then
      cells[entry.cell] = nil
    end
  end
  if b.types[entry.type] then
    b.types[entry.type][unit] = nil
  end
  note(b, "-", unit, entry)
end

-- A build event's entity (on_built_entity and its kin; on_entity_cloned's destination).
function M.on_built(ev)
  M.add(ev.entity or ev.destination)
end

-- A removal event's entity (mined, died, script_raised_destroy).
function M.on_removed(ev)
  local e = ev.entity
  if e and e.valid and e.unit_number then
    M.remove(e.unit_number)
  end
end

-- on_object_destroyed: an entity's useful_id is its unit number (control.lua dispatches).
function M.on_destroyed(ev)
  if ev.useful_id and ev.type == defines.target_type.entity and storage.base_map then
    M.remove(ev.useful_id)
  end
end

-- The entry of `unit` whose entity still stands, or nil (a stale one dropped).
local function live(b, unit)
  local entry = b.entries[unit]
  if entry and not entry.entity.valid then
    M.remove(unit)
    return nil
  end
  return entry
end

-- A set of `types` (a string, a list or nil: any).
local function type_set(types)
  if types == nil then
    return nil
  end
  if type(types) == "string" then
    return { [types] = true }
  end
  local set = {}
  for _, t in ipairs(types) do
    set[t] = true
  end
  return set
end

-- Whether `entry` passes the filters of a find.
local function matches(entry, q, types)
  -- (the force read live: a force merge moves buildings to another force with no event per
  -- building)
  if entry.surface ~= q.surface or (q.force and entry.entity.force.index ~= q.force) then
    return false
  end
  if types and not types[entry.type] then
    return false
  end
  if q.name and entry.name ~= q.name then
    return false
  end
  return not q.position or u.distance(q.position, entry) <= q.radius
end

-- The units within `radius` of `position` on a surface, by their cells.
local function units_near(b, surface, position, radius)
  local out = {}
  local cells = b.cells[surface] or {}
  local x0, y0 = cell_of(position.x - radius, position.y - radius)
  local x1, y1 = cell_of(position.x + radius, position.y + radius)
  for cx = x0, x1 do
    for cy = y0, y1 do
      for unit in pairs(cells[cell_key(cx, cy)] or {}) do
        out[#out + 1] = unit
      end
    end
  end
  return out
end

-- The units of `types` (all when nil) on the map.
local function units_of(b, types)
  local out = {}
  if not types then
    for unit in pairs(b.entries) do
      out[#out + 1] = unit
    end
    return out
  end
  for t in pairs(types) do
    for unit in pairs(b.types[t] or {}) do
      out[#out + 1] = unit
    end
  end
  return out
end

-- The buildings of the map matching `opts`, the map's answer to a find_entities_filtered of
-- a force's buildings: {surface (LuaSurface), force (LuaForce, optional), type (a string or
-- a list, optional), name (optional), position and radius (optional: the whole surface;
-- an entity's centre within radius)}. Returns a list of LuaEntity, in no order.
function M.find(opts)
  local b = M.book()
  local q = {
    surface = opts.surface.index,
    force = opts.force and opts.force.index,
    name = opts.name,
    position = opts.position,
    radius = opts.radius or 0,
  }
  if q.position and q.position.x == nil then
    q.position = { x = q.position[1], y = q.position[2] }
  end
  local types = type_set(opts.type)
  local units = q.position and units_near(b, q.surface, q.position, q.radius) or units_of(b, types)
  local out = {}
  for _, unit in ipairs(units) do
    local entry = live(b, unit)
    if entry and matches(entry, q, types) then
      out[#out + 1] = entry.entity
    end
  end
  return out
end

-- The building of `types` nearest `position` within `radius` on `surface`, or nil.
function M.nearest(surface, position, radius, types)
  local best, best_d = nil, math.huge
  for _, e in ipairs(M.find { surface = surface, position = position, radius = radius, type = types }) do
    local d = u.distance(position, e.position)
    if d < best_d then
      best, best_d = e, d
    end
  end
  return best
end

-- How far from a tile the centre of a building covering it may lie: a rocket silo's (9x9)
-- corner reaches a tile 4.5 x sqrt(2) + 0.5 tiles from its centre.
local COVER_REACH = 7

-- Whether a building of the map covers the tile at `position` (its box overlaps the tile's
-- square, not only its centre: a 3x3 drill whose centre lies 1.4 tiles off covers it).
function M.covers_tile(surface, position)
  local x, y = position.x, position.y
  for _, e in ipairs(M.find { surface = surface, position = position, radius = COVER_REACH }) do
    local box = e.bounding_box
    if
      box.left_top.x < x + 0.45
      and box.right_bottom.x > x - 0.45
      and box.left_top.y < y + 0.45
      and box.right_bottom.y > y - 0.45
    then
      return true
    end
  end
  return false
end

-- The players' forces (every force but the enemy and the neutral one).
local function player_forces()
  local out = {}
  for _, f in pairs(game.forces) do
    if not NOT_PLAYER_FORCES[f.name] then
      out[#out + 1] = f
    end
  end
  return out
end

-- Every building of the players' forces in `area` (nil: the whole surface) added (`quiet`:
-- the first full read's, no change noted).
local function read_area(surface, area, quiet)
  for _, e in ipairs(surface.find_entities_filtered { area = area, force = player_forces() }) do
    M.add(e, quiet)
  end
end

-- The first full read of every surface (a new game, or the map added to an old save) queued:
-- every generated chunk, read FILL_CHUNKS a tick (fill_step) so a large base never stalls one.
function M.start_fill()
  local b = M.book()
  if b.filled or b.fill_queue then
    return
  end
  local queue = {}
  for _, surface in pairs(game.surfaces) do
    for chunk in surface.get_chunks() do
      queue[#queue + 1] = { surface.index, chunk.x, chunk.y }
    end
  end
  b.fill_queue, b.fill_next = queue, 1
end

-- The next FILL_CHUNKS chunks of the first full read; the map is filled after the last.
local function fill_step(b)
  local queue = b.fill_queue
  for i = b.fill_next, math.min(#queue, b.fill_next + M.FILL_CHUNKS - 1) do
    local index, cx, cy = queue[i][1], queue[i][2], queue[i][3]
    local surface = game.surfaces[index]
    if surface then
      read_area(surface, { { cx * M.CELL, cy * M.CELL }, { (cx + 1) * M.CELL, (cy + 1) * M.CELL } }, true)
    end
  end
  b.fill_next = b.fill_next + M.FILL_CHUNKS
  if b.fill_next > #queue then
    b.filled, b.fill_queue, b.fill_next = true, nil, nil
    log(string.format("[ai-companion] base map: %d buildings read", table_size(b.entries)))
  end
end

-- The surface index after `after` that has a box (the lowest one past the last), or nil.
local function next_surface(b, after)
  local first, lowest
  for index in pairs(b.bounds) do
    if index > after and (not first or index < first) then
      first = index
    end
    if not lowest or index < lowest then
      lowest = index
    end
  end
  return first or lowest
end

-- The sweep's next cell: across the box of the surface's cells and one cell round it, row
-- by row, then the next surface that has a box. Returns surface index, cx, cy or nil.
local function next_cell(b)
  local s = b.sweep
  local box = s and b.bounds[s.surface]
  if box and s.cx < box[3] + 1 then
    s.cx = s.cx + 1
    return s.surface, s.cx, s.cy
  end
  if box and s.cy < box[4] + 1 then
    s.cx, s.cy = box[1] - 1, s.cy + 1
    return s.surface, s.cx, s.cy
  end
  local first = next_surface(b, s and s.surface or 0)
  if not first then
    return nil
  end
  local start = b.bounds[first]
  b.sweep = { surface = first, cx = start[1] - 1, cy = start[2] - 1 }
  return first, b.sweep.cx, b.sweep.cy
end

-- The map's tick (control.lua's, every 5 ticks): the first full read while it lasts, then
-- the rolling sweep, SWEEP_CELLS cells every SWEEP_TICKS.
function M.tick()
  local b = M.book()
  if not b.filled then
    M.start_fill()
    fill_step(b)
    return
  end
  if game.tick % M.SWEEP_TICKS ~= 0 then
    return
  end
  for _ = 1, M.SWEEP_CELLS do
    local index, cx, cy = next_cell(b)
    if not index then
      return
    end
    local surface = game.surfaces[index]
    if not surface then
      -- (a surface deleted: its part of the map goes with it)
      b.bounds[index], b.cells[index], b.sweep = nil, nil, nil
      log("[ai-companion] base map: surface " .. index .. " is gone -- its cells dropped")
      return
    end
    read_area(surface, { { cx * M.CELL, cy * M.CELL }, { (cx + 1) * M.CELL, (cy + 1) * M.CELL } })
  end
end

return M
