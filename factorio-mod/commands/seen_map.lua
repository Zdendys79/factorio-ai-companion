-- The seen map (factorio-ai game rule 82, Zdendys: what Python knows of the map is what the
-- companions walking on it and the radars discovered; every companion reveals the map in a circle
-- round her).
--
-- The game charts only for a force with a connected player, and a headless run has none: the
-- force's own chart stays empty. So the mod keeps the record a player's game would make
-- (storage.seen_chunks[surface index]["cx,cy"] = tick last seen by a companion or a radar -- what stands
-- there is looked into then: nest_book), by the game's own rules:
--   * a companion sees the 5x5 chunks centred on her chunk (as a player's character), and the
--     chunks within GENERATE_RADIUS round her are generated (as round a player) so she can walk on;
--   * a working radar sees its 7x7 chunks (max_distance_of_nearby_sector_revealed 3) and scans one
--     further chunk out to 14 (max_distance_of_sector_revealed) every SECTOR_TICKS (10 MJ a sector
--     at 300 kW), nearest first, once all were seen the one seen longest ago; at low power at half that rate.
-- The map is shared (Zdendys: what the companions and the radars have found is shown to every
-- player, and what a player has found counts as seen for them): a chunk newly seen by a
-- companion or a radar is also charted for the force "player" (a player's map shows it) -- the
-- game keeps a chart only while a player is connected, so the record is charted in batches
-- whenever someone is, and a player who joins later gets the whole of it -- and a chunk charted
-- round a connected player is booked seen.
-- Each chunk newly booked is also queued in storage.seen_new ({surface index, "cx,cy"}) for the
-- readers that look into a chunk once, when it is first seen (commands/nest_book.lua).
-- Read by Python's map reads through the remote interface "fac_seen" (is_seen(surface, x, y)),
-- and by a flight's walk, cut at the edge of the seen map (seen_end, seen_goal: combat_loop).
local u = require("commands.init")
local geometry = require("commands.geometry")
local chunk_key = require("commands.map_keys").chunk_key

local M = {}

M.CHARACTER_R = 2 -- chunks round a companion's chunk (5x5)
M.GENERATE_RADIUS = 5 -- chunks round a companion generated (a player: 20, slowly)
M.RADAR_NEAR_R = 3 -- chunks round a radar's chunk (7x7)
M.RADAR_FAR_R = 14 -- chunks a radar's sector scan reaches
M.SECTOR_TICKS = 2000 -- ticks a sector scan takes (10 MJ / 300 kW)
M.PLAYER_R = 6 -- chunks round a connected player looked at for charted ones (13x13)
M.CHART_BATCH = 150 -- seen chunks charted for the players' map per update
M.EVERY = 60 -- ticks between two updates
M.RADAR_LIST_TICKS = 600 -- the radars looked up again this often

local function book(si)
  storage.seen_chunks = storage.seen_chunks or {}
  storage.seen_chunks[si] = storage.seen_chunks[si] or {}
  return storage.seen_chunks[si]
end

-- chunk `k` of surface `si` booked seen now and queued for the readers of new chunks
local function note_seen(seen, si, k)
  seen[k] = game.tick
  storage.seen_new = storage.seen_new or {}
  storage.seen_new[#storage.seen_new + 1] = { si, k }
end

-- the chunks round (cx, cy) booked seen now -- only those generated (an empty chunk not yet made is
-- no "nothing here"); returns whether all of them were
local function mark(surf, seen, cx, cy, r)
  local all = true
  for x = cx - r, cx + r do
    for y = cy - r, cy + r do
      local k = x .. "," .. y
      if seen[k] then
        seen[k] = game.tick
      elseif surf.is_chunk_generated({ x, y }) then
        note_seen(seen, surf.index, k)
        storage.seen_chart_dirty = true
      else
        all = false
      end
    end
  end
  return all
end

-- the far sector chunks of a radar, nearest first (relative chunk offsets)
local far_offsets = nil
local function offsets()
  if far_offsets then
    return far_offsets
  end
  far_offsets = {}
  for dx = -M.RADAR_FAR_R, M.RADAR_FAR_R do
    for dy = -M.RADAR_FAR_R, M.RADAR_FAR_R do
      if math.max(math.abs(dx), math.abs(dy)) > M.RADAR_NEAR_R then
        far_offsets[#far_offsets + 1] = { dx, dy, dx * dx + dy * dy }
      end
    end
  end
  table.sort(far_offsets, function(a, b)
    return a[3] < b[3]
  end)
  return far_offsets
end

local function radars()
  if storage.seen_radars and game.tick < (storage.seen_radars_next or 0) then
    return storage.seen_radars
  end
  local list = {}
  for _, s in pairs(game.surfaces) do
    for _, e in pairs(s.find_entities_filtered { type = "radar" }) do
      list[#list + 1] = e
    end
  end
  storage.seen_radars, storage.seen_radars_next = list, game.tick + M.RADAR_LIST_TICKS
  -- (the scan state of a radar gone is dropped)
  local keep = {}
  for _, e in pairs(list) do
    if e.valid and storage.radar_scan and storage.radar_scan[e.unit_number] then
      keep[e.unit_number] = storage.radar_scan[e.unit_number]
    end
  end
  storage.radar_scan = keep
  return list
end

-- the chunks of the record not yet charted for the players' map, up to a batch (a chunk charted
-- is remembered in storage.seen_charted, so each is charted once)
function M.chart_seen()
  if not storage.seen_chart_dirty then
    return
  end -- (everything seen is charted)
  storage.seen_charted = storage.seen_charted or {}
  local left = M.CHART_BATCH
  for si, seen in pairs(storage.seen_chunks or {}) do
    local surf = game.surfaces[si]
    local done = storage.seen_charted[si] or {}
    storage.seen_charted[si] = done
    if surf then
      for k in pairs(seen) do
        if not done[k] then
          local cx, cy = k:match("^(%-?%d+),(%-?%d+)$")
          if cx then
            local x, y = tonumber(cx) * 32, tonumber(cy) * 32
            game.forces.player.chart(surf, { { x, y }, { x + 31.99, y + 31.99 } }) -- (this chunk only)
          end
          done[k] = true
          left = left - 1
          if left <= 0 then
            return
          end
        end
      end
    end
  end
  storage.seen_chart_dirty = false -- (a whole pass found nothing more; a new seen chunk sets it)
end

-- every companion sees the chunks round her; those farther round her are generated
local function see_round_companions()
  for _, c in pairs(storage.companions or {}) do
    local e = c.entity
    if e and e.valid then
      local p = e.position
      local cx, cy = math.floor(p.x / 32), math.floor(p.y / 32)
      mark(e.surface, book(e.surface.index), cx, cy, M.CHARACTER_R)
      e.surface.request_to_generate_chunks(p, M.GENERATE_RADIUS)
    end
  end
end

-- what a player's own game charted round him: seen, as for any companion
local function see_round_player(pl)
  local seen = book(pl.surface.index)
  local cx, cy = math.floor(pl.position.x / 32), math.floor(pl.position.y / 32)
  for x = cx - M.PLAYER_R, cx + M.PLAYER_R do
    for y = cy - M.PLAYER_R, cy + M.PLAYER_R do
      local k = x .. "," .. y
      if not seen[k] and pl.force.is_chunk_charted(pl.surface, { x, y }) then
        note_seen(seen, pl.surface.index, k)
        -- (already on the map: not charted again)
        storage.seen_charted = storage.seen_charted or {}
        storage.seen_charted[pl.surface.index] = storage.seen_charted[pl.surface.index] or {}
        storage.seen_charted[pl.surface.index][k] = true
      end
    end
  end
end

-- whether the chunk (cx, cy) holds ground of `surface` (a map may have an edge: its width and height)
function M.on_map(surface, cx, cy)
  local size = surface.map_gen_settings
  local function inside(c, extent)
    return extent == 0 or c * 32 < extent / 2 and (c + 1) * 32 > -extent / 2
  end
  return inside(cx, size.width or 0) and inside(cy, size.height or 0)
end

-- whether radar `r` scans now: its near chunks are in sight then
local function scans(r)
  return r.status == defines.entity_status.working or r.status == defines.entity_status.low_power
end

-- the ticks radar `r` takes for one sector now
local function sector_ticks(r)
  return M.SECTOR_TICKS * (r.status == defines.entity_status.low_power and 2 or 1)
end

-- the far sector of a radar at the chunk (cx, cy) seen longest ago seen again, and queued for the readers:
-- what stands there may be new
local function scan_again(r, seen, cx, cy)
  local oldest
  for _, o in ipairs(offsets()) do
    local k = (cx + o[1]) .. "," .. (cy + o[2])
    if seen[k] and seen[k] < (oldest and seen[oldest] or math.huge) then
      oldest = k
    end
  end
  if oldest then
    note_seen(seen, r.surface.index, oldest)
  end
end

-- a radar's sector scan: the next far chunk not yet seen (the next one is generated first, then booked:
-- the scan moves on when it is), with none left the one seen longest ago
local function scan_sector(r, seen, cx, cy, st)
  local offs = offsets()
  st.next = game.tick + sector_ticks(r)
  for _ = 1, #offs do
    local o = offs[(st.i % #offs) + 1]
    local k = (cx + o[1]) .. "," .. (cy + o[2])
    if not seen[k] and M.on_map(r.surface, cx + o[1], cy + o[2]) then
      if mark(r.surface, seen, cx + o[1], cy + o[2], 0) then
        st.i = (st.i % #offs) + 1
      else
        r.surface.request_to_generate_chunks({ (cx + o[1]) * 32 + 16, (cy + o[2]) * 32 + 16 }, 0)
        st.next = game.tick -- (booked once it is generated: the same sector, no second scan)
      end
      return
    end
    st.i = (st.i % #offs) + 1
  end
  scan_again(r, seen, cx, cy)
end

-- a scanning radar sees its near chunks and, every SECTOR_TICKS, one far sector
local function see_by_radar(r)
  local seen = book(r.surface.index)
  local cx, cy = math.floor(r.position.x / 32), math.floor(r.position.y / 32)
  mark(r.surface, seen, cx, cy, M.RADAR_NEAR_R)
  local id = r.unit_number
  local st = storage.radar_scan[id] or { i = 0, next = game.tick + M.SECTOR_TICKS }
  storage.radar_scan[id] = st
  if game.tick >= st.next then
    scan_sector(r, seen, cx, cy, st)
  end
end

function M.tick()
  if game.tick % M.EVERY ~= 0 then
    return
  end
  if storage.seen_chart_dirty == nil then
    storage.seen_chart_dirty = true -- (the game's first look: nothing is charted yet)
  end
  see_round_companions()
  for _, pl in pairs(game.connected_players) do
    if pl.valid and pl.surface then
      see_round_player(pl)
    end
  end
  if #game.connected_players > 0 then
    M.chart_seen()
  end
  storage.radar_scan = storage.radar_scan or {}
  for _, r in pairs(radars()) do
    if r.valid and scans(r) then
      see_by_radar(r)
    end
  end
end

-- the squares of chunks in sight now, {surface, cx, cy, r (chunks round it), radar (a radar's,
-- standing; else a companion's)}: round every companion and near every working radar
function M.sights()
  local out = {}
  local function add(e, r, radar)
    local p = e.position
    local cx, cy = math.floor(p.x / 32), math.floor(p.y / 32)
    out[#out + 1] = { surface = e.surface, cx = cx, cy = cy, r = r, radar = radar }
  end
  for _, c in pairs(storage.companions or {}) do
    if c.entity and c.entity.valid then
      add(c.entity, M.CHARACTER_R, false)
    end
  end
  for _, r in pairs(radars()) do
    if r.valid and scans(r) then
      add(r, M.RADAR_NEAR_R, true)
    end
  end
  return out
end

-- whether the chunk of tile (x, y) on `surface` is in sight now: in one of sights, or visible to the
-- players' force (a connected player's own sight)
function M.in_sight(surface, x, y)
  local cx, cy = math.floor(x / 32), math.floor(y / 32)
  for _, s in ipairs(M.sights()) do
    if s.surface == surface and math.abs(s.cx - cx) <= s.r and math.abs(s.cy - cy) <= s.r then
      return true
    end
  end
  return game.forces.player.is_chunk_visible(surface, { cx, cy })
end

-- the enemy units within `radius` of `p` on `surface` that stand in sight now (in_sight: a
-- companion's, a radar's or a player's) -- never what no one sees (P28: no cheating)
function M.seen_units(surface, p, radius)
  local out = {}
  local near = { position = p, radius = radius, force = "enemy", type = "unit" }
  for _, unit in ipairs(surface.find_entities_filtered(near)) do
    if M.in_sight(surface, unit.position.x, unit.position.y) then
      out[#out + 1] = unit
    end
  end
  return out
end

-- whether the chunk of tile (x, y) on surface `si` was seen
function M.is_seen(si, x, y)
  local s = storage.seen_chunks and storage.seen_chunks[si]
  return s ~= nil and s[chunk_key(x, y)] ~= nil
end

-- The chunks of surface `si` seen but not looked into yet (storage.seen_new: whether a nest stands there
-- is not known), {["cx,cy"] = true}.
local function unread(si)
  local out = {}
  for _, item in ipairs(storage.seen_new or {}) do
    if item[1] == si then
      out[item[2]] = true
    end
  end
  return out
end

-- The chunks of surface `si` last seen before `tick`: {cx, cy, tick (of that sight)}.
function M.seen_before(si, tick)
  local out = {}
  for k, last in pairs((storage.seen_chunks or {})[si] or {}) do
    if last < tick then
      local cx, cy = k:match("^(%-?%d+),(%-?%d+)$")
      out[#out + 1] = { cx = tonumber(cx), cy = tonumber(cy), tick = last }
    end
  end
  return out
end

-- Whether of two chunks with their `gap` the first is listed before the second: the nearer one.
function M.nearer(a, b)
  if a.gap ~= b.gap then
    return a.gap < b.gap
  end
  return a.cx < b.cx or a.cx == b.cx and a.cy < b.cy
end

-- The chunk (cx, cy) as {cx, cy, gap (its distance from the point `p`), unread (`waiting`: seen, but not
-- looked into yet)}, or nil once it was `seen` and looked into.
local function unseen_chunk(seen, waiting, p, cx, cy)
  local k = cx .. "," .. cy
  if seen[k] and not waiting[k] then
    return nil
  end
  local box = { x1 = cx * 32, y1 = cy * 32, x2 = cx * 32 + 32, y2 = cy * 32 + 32 }
  return { cx = cx, cy = cy, gap = geometry.box_gap(box, p), unread = waiting[k] }
end

-- The chunks of surface `si` nobody saw (unseen_chunk) round the chunk `chunk` ({cx, cy}).
function M.unseen_beside(si, chunk, p)
  local seen, waiting, found = (storage.seen_chunks or {})[si] or {}, unread(si), {}
  for cx = chunk.cx - 1, chunk.cx + 1 do
    for cy = chunk.cy - 1, chunk.cy + 1 do
      found[#found + 1] = unseen_chunk(seen, waiting, p, cx, cy)
    end
  end
  return found
end

-- The chunks of surface `si` nobody saw (unseen_chunk) nearer to the point `p` than `most` tiles (nil: no
-- bound), the nearest first, at most `count` of them. The chunks are asked ring by ring from p's own
-- outwards, none past the last one listed.
function M.unseen_near(si, p, most, count)
  local seen, waiting = (storage.seen_chunks or {})[si] or {}, unread(si)
  local px, py, found = math.floor(p.x / 32), math.floor(p.y / 32), {}
  local function ask(cx, cy)
    local chunk = unseen_chunk(seen, waiting, p, cx, cy)
    if chunk and (not most or chunk.gap < most) then
      found[#found + 1] = chunk
    end
  end
  local function bound() -- (how far away a chunk may be to be listed still)
    return found[count] and found[count].gap or most or math.huge
  end
  ask(px, py)
  local ring = 1
  while (ring - 1) * 32 < bound() do -- (no chunk of a ring lies nearer than that)
    for i = -ring, ring - 1 do
      ask(px + i, py - ring)
      ask(px + ring, py + i)
      ask(px - i, py + ring)
      ask(px - ring, py - i)
    end
    table.sort(found, M.nearer)
    for last = #found, count + 1, -1 do
      found[last] = nil
    end
    ring = ring + 1
  end
  return found
end

-- The end of the straight way from `from` to `to` on surface `si` cut at the edge of the seen map:
-- `to` when every chunk on it was seen, else the last point before the first chunk never seen
-- (points one tile apart; `from` itself when the first of them was never seen). A flight's walk
-- stops there (combat_loop: what was never seen may hold a nest).
function M.seen_end(si, from, to)
  local length = u.distance(from, to)
  local last = { x = from.x, y = from.y }
  for step = 1, math.ceil(length) do
    local q = geometry.point_on(from, to, math.min(1, step / length))
    if not M.is_seen(si, q.x, q.y) then
      return last
    end
    last = q
  end
  return to
end

-- A walk's goal `goal` from `from` cut at the edge of the seen map (seen_end), or nil -- no goal,
-- or the cut end within u.ARRIVE of `from`: no way on.
function M.seen_goal(si, from, goal)
  local cut = goal and M.seen_end(si, from, goal)
  local far = cut and u.distance(from, cut) > u.ARRIVE
  return far and cut or nil
end

-- What the radar at (x, y) on surface `si` has left to find: "status,sectors in its range never seen",
-- or "gone" when none stands there. A sector counts until it is seen, generated or not: what was never
-- shown may hold what it is run for (none off the map: on_map).
function M.radar_left(si, x, y)
  local r = game.surfaces[si].find_entity("radar", { x, y })
  if not r then
    return "gone"
  end
  local seen, left = book(si), 0
  local cx, cy = math.floor(r.position.x / 32), math.floor(r.position.y / 32)
  for i = cx - M.RADAR_FAR_R, cx + M.RADAR_FAR_R do
    for j = cy - M.RADAR_FAR_R, cy + M.RADAR_FAR_R do
      left = left + ((seen[i .. "," .. j] or not M.on_map(r.surface, i, j)) and 0 or 1)
    end
  end
  local names = {}
  for name, id in pairs(defines.entity_status) do
    names[id] = name
  end
  return (names[r.status] or "?") .. "," .. left
end

remote.add_interface("fac_seen", {
  radar_left = function(si, x, y)
    return M.radar_left(si, x, y)
  end,
  is_seen = function(si, x, y)
    return M.is_seen(si, x, y)
  end,
  -- the pieces (squares of `size` tiles from (x0, y0)) holding a seen chunk, as "i,j"
  -- (column, row) joined by ';' -- the dashboard reads only those
  pieces = function(si, x0, y0, size)
    local out, got = {}, {}
    for k in pairs((storage.seen_chunks or {})[si] or {}) do
      local cx, cy = k:match("^(%-?%d+),(%-?%d+)$")
      if cx then
        -- (a chunk across a piece's edge: both pieces)
        for _, dx in ipairs({ 0, 31 }) do
          for _, dy in ipairs({ 0, 31 }) do
            local i = math.floor((tonumber(cx) * 32 + dx - x0) / size)
            local j = math.floor((tonumber(cy) * 32 + dy - y0) / size)
            local key = i .. "," .. j
            if not got[key] then
              got[key] = true
              out[#out + 1] = key
            end
          end
        end
      end
    end
    return table.concat(out, ";")
  end,
  count = function(si)
    local n = 0
    for _ in pairs((storage.seen_chunks or {})[si] or {}) do
      n = n + 1
    end
    return n
  end,
})

return M
