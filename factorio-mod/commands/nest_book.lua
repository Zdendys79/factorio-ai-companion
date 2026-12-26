-- The nest book (factorio-ai docs/combat.md 3.5; P28: what the program knows of the map is only
-- what was seen -- an enemy base on the unseen map is never read). Every spawner and worm in a
-- chunk the companions, the radars or a player saw (commands/seen_map.lua: each newly seen chunk
-- is looked into once), an expansion base built where it is in sight now (on_biter_base_built) or
-- built unseen on ground seen before and in sight again (what the companions and the radars see
-- now, looked into again and again: seen_map.sights), a structure dropped when it is destroyed
-- in any way (on_object_destroyed). Kept per surface and chunk, with an index by unit:
--   storage.nest_book[surface index]["cx,cy"][unit_number] = {unit, name, type, x, y, seen,
--     arms_judged = the arms its lost fight takes, on a nest's first structure (nest_arms.lua)}
--   storage.nest_units[unit_number] = {surface index, "cx,cy"}; storage.nest_entered (entered)
-- Read grouped into nests (structures within NEST_GAP tiles of one another), and by the keep-off
-- reads (combat_flight.in_danger: the one keep-off of combat_threat.structure_reach).
--
-- nests(si)                    -> the nests of surface si, {{x, y, x1, y1, x2, y2 (its structures' box), gap
--                                (its nearest structure's distance from the map's centre: cleared_tally.gap),
--                                spawners, worms, kinds = {[name] = count}, danger (largest
--                                combat_numbers.danger: the siting rule's), seen (first tick), pollution,
--                                units (its structures' unit numbers, ascending: the nest's identity while
--                                any stands)}}; how many structures are booked; each nest's -> their records
--                                (told by commands/nests_told.lua: /fac_nests)
-- dangers_near(si, box)        -> the seen structures whose danger (combat_numbers.danger: the siting
--                                rule's) may cover a point of the box {x1, y1, x2, y2}: its points are
--                                tested against these alone (danger_among)
-- danger_among(near, p)        -> the nearest of them whose danger point p of that box lies within, or
--                                nil
-- part_at(si, p)               -> the seen structure within NEST_GAP of p nearest to it, or nil: whether the
--                                nest there still stands
-- members(si, p)               -> the structure records of the nest at point p (nest_clear.lua)
-- to_clear(target)             -> whether a clearing's target is still booked: a nest by any of its
--                                structures ({units = {[unit] = true}}), a camp by its id ({camp = id})
-- closest(si, p, kind)         -> the booked structure of surface si nearest to p, however far, or nil;
--                                `kind`: of that type alone (M.SPAWNER: what sends a wave)
-- extent(parts)                -> the box {x1, y1, x2, y2} of a nest's structure records (at least
--                                one), its middle -- the nest's centre in a clearing -- and half its
--                                diagonal
-- spread(parts, centre)        -> the distance of the farthest of those records from `centre`
-- units_of(parts)              -> the unit numbers of those records, as a set ({[unit] = true})
-- worms_of(parts)              -> the worms among those records
-- entered()                    -> how many structures were ever booked: more than at the last look, a nest
--                                may have grown (nest_reckoning)
-- entity_of(unit)              -> the booked structure `unit` as it stands in the game now (a fresh
--                                read at its place: the run-time API finds no worm or spawner by
--                                its unit number), or nil -- one not found there leaves the book
local u = require("commands.init")
local geometry = require("commands.geometry")
local seen_map = require("commands.seen_map")
local cleared_tally = require("commands.cleared_tally")
local numbers = require("commands.combat_numbers")
local roam_book = require("commands.roam_book")
local chunk_key = require("commands.map_keys").chunk_key

local M = {}

M.NEST_GAP = 16 -- tiles between two structures of one nest
M.NEAR = 64 -- tiles round a point looked into when the caller gives no radius
M.SCAN_CHUNKS = 64 -- newly seen chunks looked into a look
M.EVERY = 15 -- ticks between two looks
M.SIGHT_EVERY = seen_map.EVERY -- ticks between two looks into the ground round the companions
M.SPAWNER = "unit-spawner"
local STRUCTURES = { M.SPAWNER, "turret" }
local IS_STRUCTURE = { [M.SPAWNER] = true, turret = true }
local ENEMY = "enemy"

-- The book of a new game made.
function M.ensure()
  storage.nest_units = storage.nest_units or {}
  storage.nest_book = storage.nest_book or {}
  storage.seen_new = storage.seen_new or {}
end

-- The book of surface `si`.
function M.book(si)
  M.ensure()
  storage.nest_book[si] = storage.nest_book[si] or {}
  return storage.nest_book[si]
end

-- Whether `e` is an enemy structure the book keeps.
local function is_nest_part(e)
  return e ~= nil and e.valid and e.unit_number ~= nil and IS_STRUCTURE[e.type] and e.force.name == ENEMY
end

function M.entered()
  return storage.nest_entered or 0
end

-- Structure `e` booked (seen first at `tick`; a structure booked already keeps its first sight),
-- registered so its destruction of any kind takes it out.
local function enter(e, tick)
  local book = M.book(e.surface.index)
  local key = chunk_key(e.position.x, e.position.y)
  book[key] = book[key] or {}
  if book[key][e.unit_number] then
    return
  end
  book[key][e.unit_number] = {
    unit = e.unit_number,
    name = e.name,
    type = e.type,
    x = e.position.x,
    y = e.position.y,
    seen = tick,
  }
  storage.nest_units[e.unit_number] = { e.surface.index, key }
  storage.nest_entered = M.entered() + 1
  script.register_on_object_destroyed(e)
end

-- The enemy structures in `area` of `surface` booked.
local function look_at(surface, area)
  for _, e in pairs(surface.find_entities_filtered({ area = area, force = ENEMY, type = STRUCTURES })) do
    enter(e, game.tick)
  end
end

-- The enemy structures in chunk `key` of surface `si` booked.
local function look_into(si, key)
  local surface = game.surfaces[si]
  local cx, cy = key:match("^(%-?%d+),(%-?%d+)$")
  if not (surface and cx) then
    return
  end
  local x, y = tonumber(cx) * 32, tonumber(cy) * 32
  look_at(surface, { { x, y }, { x + 32, y + 32 } })
end

-- The area of the square of chunks `s` in sight (seen_map.sights).
local function square(s)
  local x, y, side = (s.cx - s.r) * 32, (s.cy - s.r) * 32, (2 * s.r + 1) * 32
  return { { x, y }, { x + side, y + side } }
end

-- The enemy structures in the ground in sight now booked: one built unseen on ground seen before is
-- known from the first time it is seen, or every way and every order would be judged without it.
-- Round the companions every SIGHT_EVERY, of the radars' ground one square a look, each in its turn.
local function look_round()
  local radars = {}
  for _, s in ipairs(seen_map.sights()) do
    if s.radar then
      radars[#radars + 1] = s
    elseif game.tick % M.SIGHT_EVERY == 0 then
      look_at(s.surface, square(s))
    end
  end
  local turn = radars[math.floor(game.tick / M.EVERY) % math.max(1, #radars) + 1]
  if turn then
    look_at(turn.surface, square(turn))
  end
end

function M.tick()
  if game.tick % M.EVERY ~= 0 then
    return
  end
  M.ensure()
  look_round()
  local new = storage.seen_new
  for _ = 1, M.SCAN_CHUNKS do
    local item = new and table.remove(new)
    if not item then
      return
    end
    look_into(item[1], item[2])
  end
end

-- on_biter_base_built: a new structure booked only where it is in sight now (P28: no one
-- watching, it is found once its ground is in sight again: look_round).
function M.on_base_built(ev)
  local e = ev.entity
  if is_nest_part(e) and seen_map.in_sight(e.surface, e.position.x, e.position.y) then
    enter(e, game.tick)
  end
end

-- on_object_destroyed (control.lua dispatches): a booked structure gone, however, leaves the book, told to
-- the tally of what is gone: the last one of its nest (none booked within NEST_GAP of it) ends that nest.
function M.on_destroyed(ev)
  local where = ev.useful_id and storage.nest_units and storage.nest_units[ev.useful_id]
  if not where then
    return
  end
  storage.nest_units[ev.useful_id] = nil
  local book = M.book(where[1])
  local chunk = book[where[2]]
  local rec = chunk and chunk[ev.useful_id]
  if not rec then
    return
  end
  chunk[ev.useful_id] = nil
  if next(chunk) == nil then
    book[where[2]] = nil
  end
  cleared_tally.structure_destroyed(where[1], rec, M.part_at(where[1], rec) == nil)
end

function M.entity_of(unit)
  local where = storage.nest_units and storage.nest_units[unit]
  local chunk = where and M.book(where[1])[where[2]]
  local rec = chunk and chunk[unit]
  local surface = rec and game.surfaces[where[1]]
  if not surface then
    if where then
      M.on_destroyed({ useful_id = unit }) -- (an index entry with no record or surface: stale)
    end
    return nil
  end
  local at = { x = rec.x, y = rec.y }
  for _, e in pairs(surface.find_entities_filtered({ position = at, name = rec.name, force = ENEMY })) do
    if e.unit_number == unit then
      return e
    end
  end
  M.on_destroyed({ useful_id = unit })
  return nil
end

-- Every booked structure in the chunks within `radius` tiles of the box {x1, y1, x2, y2} on
-- surface `si`, given to `visit(rec, cx, cy)` (its chunk), chunk by chunk: cx, then cy.
local function each_in_box(si, box, radius, visit)
  local book = storage.nest_book and storage.nest_book[si]
  if not book then
    return
  end
  for cx = math.floor((box.x1 - radius) / 32), math.floor((box.x2 + radius) / 32) do
    for cy = math.floor((box.y1 - radius) / 32), math.floor((box.y2 + radius) / 32) do
      for _, rec in pairs(book[cx .. "," .. cy] or {}) do
        visit(rec, cx, cy)
      end
    end
  end
end

-- Every booked structure in the chunks within `radius` tiles of (x, y) on surface `si`, given to
-- `visit`.
local function each_near(si, x, y, radius, visit)
  each_in_box(si, { x1 = x, y1 = y, x2 = x, y2 = y }, radius, visit)
end

M.each_near = each_near

-- The first seen structure (up to `radius` tiles away, NEAR by default) that point `p` on
-- surface `si` lies within `reach(rec)` tiles of, or nil: the nearest, or the least
-- `rank(rec, distance)` when given.
function M.within(si, p, reach, radius, rank)
  local first, best = nil, math.huge
  each_near(si, p.x, p.y, radius or M.NEAR, function(rec)
    local distance = u.distance(p, rec)
    local key = rank and rank(rec, distance) or distance
    if distance <= reach(rec) and key < best then
      first, best = rec, key
    end
  end)
  return first
end

function M.dangers_near(si, box)
  local near = {}
  each_in_box(si, box, M.NEAR, function(rec, cx, cy)
    local reach = numbers.danger(rec.name)
    if geometry.box_gap(box, rec) <= reach then
      near[#near + 1] = { rec = rec, cx = cx, cy = cy, reach = reach }
    end
  end)
  return near
end

function M.danger_among(near, p)
  local x1, x2 = math.floor((p.x - M.NEAR) / 32), math.floor((p.x + M.NEAR) / 32)
  local y1, y2 = math.floor((p.y - M.NEAR) / 32), math.floor((p.y + M.NEAR) / 32)
  local first, best = nil, math.huge
  for _, d in ipairs(near) do
    if d.cx >= x1 and d.cx <= x2 and d.cy >= y1 and d.cy <= y2 then
      local distance = u.distance(p, d.rec)
      if distance <= d.reach and distance < best then
        first, best = d.rec, distance
      end
    end
  end
  return first
end

-- The nest of `first`: every structure linked to it by steps of at most NEST_GAP tiles.
local function gather(si, first, taken)
  local members, open = {}, { first }
  taken[first.unit] = true
  while #open > 0 do
    local rec = table.remove(open)
    members[#members + 1] = rec
    each_near(si, rec.x, rec.y, M.NEST_GAP, function(other)
      if not taken[other.unit] and u.distance(rec, other) <= M.NEST_GAP then
        taken[other.unit] = true
        open[#open + 1] = other
      end
    end)
  end
  return members
end

-- The structures a fight with the nest `members` on surface `si` meets: the members, every other seen
-- structure whose `reach(rec)` covers ground within `stand` tiles of one of them, where she stands to fight
-- it, and every worm that reaches one that joined, for that is attacked in its turn -- no more of what lies
-- round those: nests in a row would join one another without end, one fight nobody wins; `widest` bounds
-- every reach(rec) (combat_threat.widest_reach).
function M.fight_parts(si, members, reach, widest, stand)
  local out, taken = {}, {}
  local function add(rec)
    out[#out + 1], taken[rec.unit] = rec, true
  end
  local function join(part, off, kind)
    each_near(si, part.x, part.y, widest + off, function(rec)
      local asked = not taken[rec.unit] and (not kind or rec.type == kind)
      if asked and u.distance(rec, part) <= reach(rec) + off then
        add(rec)
      end
    end)
  end
  for _, rec in ipairs(members) do
    add(rec)
  end
  for _, rec in ipairs(members) do
    join(rec, stand)
  end
  for _, part in ipairs(out) do -- (`out` grows: a worm that joins is asked about too)
    join(part, 0, "turret")
  end
  return out
end

-- The seen structure within NEST_GAP of point `p` on surface `si`, the nearest such, or nil: whether the
-- nest at `p` still stands, without its other structures looked for.
function M.part_at(si, p)
  return M.within(si, p, function()
    return M.NEST_GAP
  end, M.NEST_GAP)
end

-- The structures of the nest one of whose structures lies within NEST_GAP of point `p` on
-- surface `si` (part_at, the first of them), or nil.
function M.members(si, p)
  local first = M.part_at(si, p)
  return first and gather(si, first, {}) or nil
end

function M.to_clear(target)
  if target.camp then
    return roam_book.camp_of(target.camp) ~= nil
  end
  for unit in pairs(target.units) do
    if (storage.nest_units or {})[unit] then
      return true
    end
  end
  return false
end

function M.closest(si, p, kind)
  local best, best_distance = nil, math.huge
  for _, chunk in pairs((storage.nest_book or {})[si] or {}) do
    for _, rec in pairs(chunk) do
      local distance = u.distance(p, rec)
      if distance < best_distance and (not kind or rec.type == kind) then
        best, best_distance = rec, distance
      end
    end
  end
  return best
end

function M.units_of(parts)
  local units = {}
  for _, rec in ipairs(parts) do
    units[rec.unit] = true
  end
  return units
end

function M.worms_of(parts)
  local worms = {}
  for _, rec in ipairs(parts) do
    worms[#worms + 1] = rec.type == "turret" and rec or nil
  end
  return worms
end

function M.extent(parts)
  local box = geometry.box_of(parts)
  local centre, half = geometry.box_middle(box)
  return box, centre, half
end

function M.spread(parts, centre)
  local spread = 0
  for _, rec in ipairs(parts) do
    spread = math.max(spread, u.distance(centre, rec))
  end
  return spread
end

-- One nest's summary: its place (x, y), by which Python names the nest, the mean of its structures.
local function summary(surface, members)
  local out = { x = 0, y = 0, gap = math.huge, spawners = 0, worms = 0, kinds = {}, danger = 0,
    seen = math.huge, units = {} }
  local box = M.extent(members)
  out.x1, out.y1, out.x2, out.y2 = box.x1, box.y1, box.x2, box.y2
  for _, rec in ipairs(members) do
    out.x, out.y = out.x + rec.x / #members, out.y + rec.y / #members
    out.gap = math.min(out.gap, cleared_tally.gap(rec))
    out.danger = math.max(out.danger, numbers.danger(rec.name))
    if rec.type == M.SPAWNER then
      out.spawners = out.spawners + 1
    else
      out.worms = out.worms + 1
    end
    out.kinds[rec.name] = (out.kinds[rec.name] or 0) + 1
    out.seen = math.min(out.seen, rec.seen)
    out.units[#out.units + 1] = rec.unit
  end
  table.sort(out.units)
  out.pollution = surface and surface.get_pollution({ out.x, out.y }) or 0
  return out
end

function M.nests(si)
  local nests, taken, count, parts = {}, {}, 0, {}
  local surface = game.surfaces[si]
  for _, chunk in pairs(M.book(si)) do
    for _, rec in pairs(chunk) do
      count = count + 1
      if not taken[rec.unit] then
        local members = gather(si, rec, taken)
        local nest = summary(surface, members)
        nests[#nests + 1], parts[nest] = nest, members
      end
    end
  end
  table.sort(nests, function(a, b)
    return a.x < b.x or (a.x == b.x and a.y < b.y)
  end)
  return nests, count, parts
end

return M
