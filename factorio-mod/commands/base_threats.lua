-- What stands in the base and what comes at it, as the companions see it (factorio-ai docs/combat.md 3.6;
-- P28: the defence of the base first) -- for commands/base_defence.lua, which judges and leads the fight, and
-- commands/combat_defend.lua, whose home calls it causes.
--
-- Why: the order given, the order looked at again and the call home must count one crowd the same way: a
-- horde a member watched on its way was in no count until it bit the base, and she was led into it alone.
-- What:
-- - camps(surface): the camps in the base: those whose danger holds a building of ours (base_map.ours_at);
-- - danger(surface): what stands in the base now: {x, y, radius, id}, or nil: a camp -- "camp:N", the nearest
--   to the spawn --, else the attack hitting the base, nearest to the spawn, that is a danger there still
--   (attack_book.stands; `unseen`: its place out of sight) -- "wave:N";
-- - targets(surface, group): what of the units in the base `group` may fight by itself: the knots of the
--   attacks hitting it that stand in it and in no camp, then the camps in it, each the nearest to the spawn
--   first: {x, y, spread, names and units (all to be met there), id, camp | group and attack};
-- - met(surface, group, place): the units `group` meets in a fight at `place` ({x, y, spread}) by name, and
--   how many.
-- Units met are every living one the roam book holds near the place or a member's way there (a horde out of
-- sight for a look is no smaller: roam_book.met_by) and those seen now, each once: knots (roam_knots)
-- counted whole, never their front only, round the camps and the attacks, and those a member watches on
-- their way (comes_on), though they have hit nothing yet.
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local attack_hot = require("commands.attack_hot")
local base_map = require("commands.base_map")
local course = require("commands.threat_course")
local knots_of = require("commands.roam_knots")
local motion = require("commands.roam_motion")
local roam_book = require("commands.roam_book")
local seen_map = require("commands.seen_map")
local threat = require("commands.combat_threat")

local M = {}

function M.camps(surface)
  local inside = {}
  for _, camp in ipairs(roam_book.camps(surface.index)) do
    if base_map.ours_at(surface, camp, camp.radius) then
      inside[#inside + 1] = camp
    end
  end
  return inside
end

-- `places` ({x, y}), the nearest to the base's spawn on `surface` first.
local function homeward(surface, places)
  local spawn = game.forces.player.get_spawn_position(surface)
  table.sort(places, function(a, b)
    return u.distance(a, spawn) < u.distance(b, spawn)
  end)
  return places
end

-- The attacks that hit the base on `surface` now, as dangers (module header).
local function waves(surface)
  local out, book = {}, storage.attack_book or {}
  for _, id in pairs(book.open or {}) do
    local rec = book.attacks[id]
    if attack_hot.on(rec, surface.index) then
      local area, stands, unseen = attack_book.area(rec), attack_book.stands(surface, id)
      if stands then
        out[#out + 1] = { x = area.x, y = area.y, radius = area.spread + threat.WATCH, id = "wave:" .. id,
          attack = id, unseen = unseen }
      end
    end
  end
  return homeward(surface, out)
end

local asked = { tick = -1 } -- (this tick's dangers by surface: every companion's look and step asks)

function M.danger(surface)
  if asked.tick ~= game.tick then
    asked = { tick = game.tick }
  end
  local si = surface.index
  if asked[si] == nil then
    local camp = homeward(surface, M.camps(surface))[1]
    local found = camp or waves(surface)[1]
    asked[si] = found and { x = found.x, y = found.y, radius = found.radius, unseen = found.unseen,
      id = camp and "camp:" .. camp.id or found.id } or false
  end
  return asked[si] or nil
end

-- The knot of the threat entries `part` as knots_at tells it.
local function knot_of(part)
  local group = threat.group_of(part, 0)
  return { x = group.x, y = group.y, spread = group.spread, group = group }
end

-- Whether the units of the knot `part` are on their way, or come at her, as one of `group` watched them at
-- her last look.
local function comes_on(group, part)
  for _, m in ipairs(group) do
    if motion.heading(m.cid, part) or course.comes(m.cid, m.e, part) then
      return true
    end
  end
  return false
end

-- The knots the units seen at the dangers `areas` ({x, y, radius, attack}) stand in, and those `group`
-- watches on their way (module header), each {x, y, spread, group, camp (the id of the camp a unit of
-- it belongs to), attack (that of the first area with one: nil: none)}.
local function knots_at(surface, group, areas)
  local seen, in_area, attack_of, out = {}, {}, {}, {}
  local function add(place, radius, attack, watched)
    for _, unit in ipairs(seen_map.seen_units(surface, place, radius)) do
      local id = unit.unit_number
      if in_area[id] == nil then
        in_area[id], attack_of[id], seen[#seen + 1] = not watched, attack, unit
      end
    end
  end
  for _, area in ipairs(areas) do
    add(area, area.radius, area.attack, false)
  end
  for _, m in ipairs(group) do
    add(m.e.position, threat.WATCH, nil, true)
  end
  for _, part in ipairs(knots_of.knots(threat.group_from(group[1].e, seen))) do
    local knot, stands = knot_of(part), false
    for _, one in ipairs(part) do
      local id = one.entity.unit_number
      stands, knot.attack = stands or in_area[id], knot.attack or attack_of[id]
      knot.camp = knot.camp or roam_book.camp_with(one.entity)
    end
    out[#out + 1] = (stands or comes_on(group, part)) and knot or nil
  end
  return out
end

-- Whom `group` meets in a fight at `place` ({x, y, spread}), the units of `knots` those seen now (module
-- header: met).
local function met_at(surface, group, place, knots)
  local froms, seen = {}, {}
  for i, m in ipairs(group) do
    froms[i] = m.e.position
  end
  for _, knot in ipairs(knots) do
    for _, one in ipairs(roam_book.on_ways(knot, froms, place) and knot.group.units or {}) do
      seen[#seen + 1] = one.entity
    end
  end
  return roam_book.met_by(surface.index, froms, place, seen)
end

-- The dangers in the base now, `camps` the camps among them.
local function areas_of(surface, camps)
  local areas = waves(surface)
  for _, camp in ipairs(camps) do
    areas[#areas + 1] = camp
  end
  return areas
end

function M.targets(surface, group)
  local camps = homeward(surface, M.camps(surface))
  local areas, out = areas_of(surface, camps), {}
  local knots = #areas > 0 and knots_at(surface, group, areas) or {}
  for _, knot in ipairs(knots) do
    if knot.attack and not knot.camp and base_map.ours_at(surface, knot, knot.spread + threat.WATCH) then
      out[#out + 1] = { x = knot.x, y = knot.y, spread = knot.spread, group = knot.group,
        attack = knot.attack, id = "wave:" .. knot.attack }
    end
  end
  homeward(surface, out)
  for _, camp in ipairs(camps) do
    local place = { x = camp.x, y = camp.y, spread = math.max(0, camp.radius - threat.WATCH) }
    place.camp, place.id = camp, "camp:" .. camp.id
    out[#out + 1] = place
  end
  for _, place in ipairs(out) do
    place.names, place.units = met_at(surface, group, place, knots)
  end
  return out
end

function M.met(surface, group, place)
  local areas = areas_of(surface, M.camps(surface))
  areas[#areas + 1] = { x = place.x, y = place.y, radius = place.spread + threat.WATCH }
  return met_at(surface, group, place, knots_at(surface, group, areas))
end

return M
