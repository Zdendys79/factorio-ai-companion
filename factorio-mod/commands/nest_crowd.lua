-- The crowd standing round a nest as it was last seen (factorio-ai docs/combat.md 3.6; P28: only what was
-- seen counts, and ground out of sight is unknown, never empty).
--
-- Why: how many turrets a side of the base needs follows the crowd at the nest that faces it, and that
-- nest is in sight only while a companion passes it. Counted by the sight of the moment, the need fell to
-- none at every look away, and the turret group asked for left the queue. A clearing's judge at home sees no
-- unit there either: it would give the order again that more units than it reckoned have just ended.
-- What:
-- - last_seen(surface, area): how many of each kind (name -> count) stand in `area` ({x, y, radius}) as far
--   as the force knows: each unit where it was last seen there, and the units the booked camps out of
--   sight (unseen_camps) hold by their own book -- each unit once, by its number;
-- - near(surface, area, parts): the same crowd for the clearing's judge of the nest `parts` (its structures'
--   records; nest_units_judge.fought): `live` units of the nest, `booked` ones of those camps, which come on
--   top, `names`: name -> count of all. A camp's unit last seen at rest by a spawner of `parts` (RESTS and
--   STROLLS) is the nest's own, already among those the spawner keeps: `live`. Also called when an order
--   meets more units than it reckoned (nest_clear_reads.beyond), so the next one is judged against them;
-- - unseen_camps(surface, area): the booked camps in `area` whose place is out of sight now;
-- - on_died(ev): a unit our side killed (on_entity_died; events.lua's died_hooks) is none of the crowd any
--   more, wherever it was last seen -- one gone in any other way stays unknown until its ground is seen.
-- storage.nest_crowd = {[surface index] = {[unit number] = {entity, name, x, y}}}: a unit is looked at again
-- once its place is in sight, and dropped when that ground is seen without it or once our side killed it.
local u = require("commands.init")
local seen_map = require("commands.seen_map")
local roam_book = require("commands.roam_book")

local M = {}

-- How far from its spawner a unit of a nest rests (tiles; factorio-ai docs/combat.md 3.5: read in five games,
-- 2998 of 3012 units within it; the prototype's spawning_radius, 2, is less).
M.RESTS = 6
-- How much farther from its spawner one of them strolls (tiles: units were read up to 11 off theirs).
M.STROLLS = 5

local function book(si)
  storage.nest_crowd = storage.nest_crowd or {}
  storage.nest_crowd[si] = storage.nest_crowd[si] or {}
  return storage.nest_crowd[si]
end

local function note(known, unit)
  local place = unit.position
  known[unit.unit_number] = { entity = unit, name = unit.name, x = place.x, y = place.y }
end

-- The units of `known` whose place is in sight now noted where they are seen, or dropped.
local function look_again(surface, known)
  for number, rec in pairs(known) do
    if seen_map.in_sight(surface, rec.x, rec.y) then
      local unit = rec.entity
      if unit.valid and seen_map.in_sight(surface, unit.position.x, unit.position.y) then
        note(known, unit)
      else
        known[number] = nil
      end
    end
  end
end

function M.on_died(ev)
  local unit = ev.entity
  if unit and unit.valid and unit.type == "unit" and ev.force and ev.force.name == "player" then
    book(unit.surface.index)[unit.unit_number] = nil
  end
end

-- The camp of `camps` on whose ground `place` lies, or nil.
local function camp_of(camps, place)
  for _, camp in ipairs(camps) do
    if u.distance(place, camp) <= camp.radius then
      return camp
    end
  end
  return nil
end

local function add(names, name, count)
  if count > 0 then -- (a kind of which none is left is none of the crowd)
    names[name] = (names[name] or 0) + count
  end
end

function M.unseen_camps(surface, area)
  local camps = {}
  for _, camp in ipairs(roam_book.camps(surface.index)) do
    if u.distance(area, camp) <= area.radius and not seen_map.in_sight(surface, camp.x, camp.y) then
      camps[#camps + 1] = camp
    end
  end
  return camps
end

-- Whether `place` lies where the units of a spawner among the structures `parts` rest.
local function at_rest(parts, place)
  for _, part in ipairs(parts) do
    if part.type == "unit-spawner" and u.distance(part, place) <= M.RESTS + M.STROLLS then
      return true
    end
  end
  return false
end

-- The living units the unseen `camps` book, each once where it was last seen: added to `own` (name -> count)
-- when it rests at a spawner of `parts`, else to `camped`; which they are ({[unit number] = true}).
local function camps_units(camps, parts, own, camped)
  local counted = {}
  for _, camp in ipairs(camps) do
    for number, one in pairs(roam_book.members_of(camp.id)) do
      if not counted[number] then
        counted[number] = true
        add(not one.away and at_rest(parts, one) and own or camped, one.name, 1)
      end
    end
  end
  return counted
end

-- The units known in `area` (name -> count): those of the nest `parts`, and those of the unseen camps -- a
-- camp's by its own book, whatever an older sight of them says, any other by where it was last seen.
local function crowd_of(surface, area, parts)
  local known = book(surface.index)
  look_again(surface, known)
  for _, unit in ipairs(seen_map.seen_units(surface, { x = area.x, y = area.y }, area.radius)) do
    note(known, unit)
  end
  local camps, own, camped = M.unseen_camps(surface, area), {}, {}
  local counted = camps_units(camps, parts, own, camped)
  for number, rec in pairs(known) do
    if not counted[number] and u.distance(area, rec) <= area.radius then
      local on_camp = not at_rest(parts, rec) and camp_of(camps, rec)
      add(on_camp and camped or own, rec.name, 1)
    end
  end
  return own, camped
end

-- `more` (name -> count) added to `names`; how many it is.
local function join(names, more)
  local total = 0
  for name, count in pairs(more) do
    add(names, name, count)
    total = total + count
  end
  return total
end

function M.last_seen(surface, area)
  return M.near(surface, area, {}).names
end

function M.near(surface, area, parts)
  local own, camped = crowd_of(surface, area, parts)
  local names = {}
  local live = join(names, own)
  return { live = live, booked = join(names, camped), names = names }
end

return M
