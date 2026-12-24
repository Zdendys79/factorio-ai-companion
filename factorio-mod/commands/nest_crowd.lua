-- The crowd standing round a nest as it was last seen (factorio-ai docs/combat.md 3.6; P28: only what was
-- seen counts, and ground out of sight is unknown, never empty).
--
-- Why: how many turrets a side of the base needs follows the crowd at the nest that faces it, and that
-- nest is in sight only while a companion passes it. Counted by the sight of the moment, the need fell to
-- none at every look away, and the turret group asked for left the queue. A clearing's judge at home sees no
-- unit there either: it would give the order again that more units than it reckoned have just ended.
-- What:
-- - last_seen(surface, area): how many of each kind (name -> count) stand in `area` ({x, y, radius}) as far
--   as the force knows: each unit where it was last seen there, and the booked camps out of sight
--   (unseen_camps), whose units it knows by number alone -- of a kind the more of the two on
--   a camp's ground, never both;
-- - near(surface, area): the same crowd for the clearing's judge (nest_units_judge.fought): `live` units of
--   the nest, `booked` ones of those camps, `names`: name -> count of all. Also called when an order meets
--   more units than it reckoned (nest_clear_reads.beyond), so the next one is judged against them;
-- - unseen_camps(surface, area): the booked camps in `area` whose place is out of sight now;
-- - on_died(ev): a unit our side killed (on_entity_died; events.lua's died_hooks) is none of the crowd any
--   more, wherever it was last seen -- one gone in any other way stays unknown until its ground is seen.
-- storage.nest_crowd = {[surface index] = {[unit number] = {entity, name, x, y}}}: a unit is looked at again
-- once its place is in sight, and dropped when that ground is seen without it or once our side killed it.
local u = require("commands.init")
local seen_map = require("commands.seen_map")
local roam_book = require("commands.roam_book")

local M = {}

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

-- The units known in `area` on no booked camp's ground (name -> count), and those of the camps (the same).
local function crowd_of(surface, area)
  local known = book(surface.index)
  look_again(surface, known)
  for _, unit in ipairs(seen_map.seen_units(surface, { x = area.x, y = area.y }, area.radius)) do
    note(known, unit)
  end
  local camps, own, on_camp, camped = M.unseen_camps(surface, area), {}, {}, {}
  for _, rec in pairs(known) do
    if u.distance(area, rec) <= area.radius then
      local camp = camp_of(camps, rec)
      if camp then
        on_camp[camp.id] = on_camp[camp.id] or {}
      end
      add(camp and on_camp[camp.id] or own, rec.name, 1)
    end
  end
  for _, camp in ipairs(camps) do
    local seen = on_camp[camp.id] or {}
    for name, count in pairs(camp.names) do
      seen[name] = math.max(seen[name] or 0, count)
    end
    for name, count in pairs(seen) do
      add(camped, name, count)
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
  return M.near(surface, area).names
end

function M.near(surface, area)
  local own, camped = crowd_of(surface, area)
  local names = {}
  local live = join(names, own)
  return { live = live, booked = join(names, camped), names = names }
end

return M
