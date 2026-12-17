-- The old saves' transition for a head chest in her fuel book (a "tap": a fuel chest at a
-- belt's start, factorio-ai docs/game_principles.md P4, P9).
--
-- Why: before 0.16.335 a mining line's coal head and a plate row's head chest put coal onto the
-- belt that feeds their burners, and her fuel book kept that chest filled. Plate rows and mining
-- lines now get their coal only by a coal join, so no chest is booked as a tap any more; but a
-- save made earlier still holds such chests, and their burners would run dry before their coal
-- join stands. The join takes the old chest down when it is built.
-- What: for a book entry that already carries the tap mark (none is ever given anew):
-- - burners(chest): the burners its belt feeds -- the belt an inserter from the chest drops onto,
--   followed downstream MAX_BELTS pieces at most, each burner an inserter from one of those belts
--   drops into -- and whether its belt is fed otherwise: a drill mining a fuel drops onto one of
--   those belts, or another belt leads into one and brings fuel (it or a belt before it carries
--   a fuel or is mined onto by a fuel drill; an empty stub brings none). Fed otherwise, the
--   entry ends for good (upkeep_chests.judge);
-- - own(burners, claimed): the burners no tap judged before it books, so two taps on one belt
--   never both count a burner.
local base_map = require("commands.base_map")
local F = require("commands.upkeep_feeds")

local M = {}

M.MAX_BELTS = 200 -- the belt pieces a tap's belt is followed at most
local INSERTER_REACH = 2.5 -- an inserter picking from a belt stands this near its centre
local DRILL_REACH = 3 -- a drill dropping onto a belt stands this near its centre
local BURNER_TYPES = { furnace = true, ["mining-drill"] = true, boiler = true }

-- The belt an inserter taking from `chest` drops onto, or nil.
local function tap_belt(chest)
  for _, ins in pairs(F.sources_around(chest)) do
    local into = ins.type == "inserter" and ins.drop_target
    if into and into.valid and F.BELT_TYPES[into.type] and F.pickup_source(ins) == chest then
      return into
    end
  end
  return nil
end

-- The belts after `belt` in its flow (the next pieces, an underground entrance's exit).
local function next_belts(belt)
  local out = {}
  for _, b in pairs(belt.belt_neighbours.outputs or {}) do
    out[#out + 1] = b
  end
  local exit = belt.type == "underground-belt"
    and belt.belt_to_ground_type == "input"
    and belt.underground_belt_neighbour
  if exit then
    out[#out + 1] = exit
  end
  return out
end

-- The belts before `belt` in its flow (the pieces leading into it, an underground exit's
-- entrance).
local function prev_belts(belt)
  local out = {}
  for _, b in pairs(belt.belt_neighbours.inputs or {}) do
    out[#out + 1] = b
  end
  local entrance = belt.type == "underground-belt"
    and belt.belt_to_ground_type == "output"
    and belt.underground_belt_neighbour
  if entrance then
    out[#out + 1] = entrance
  end
  return out
end

-- The belts from `first` on, each next one by `step` (next_belts: downstream, prev_belts:
-- upstream), MAX_BELTS at most and none of `stop` (nil: none): {[unit_number] = belt}.
local function walk(first, step, stop)
  stop = stop or {}
  local seen, queue, n = { [first.unit_number] = first }, { first }, 1
  local i = 1
  while i <= #queue and n < M.MAX_BELTS do
    for _, b in ipairs(step(queue[i])) do
      if b.valid and not seen[b.unit_number] and not stop[b.unit_number] and n < M.MAX_BELTS then
        seen[b.unit_number], n = b, n + 1
        queue[#queue + 1] = b
      end
    end
    i = i + 1
  end
  return seen
end

-- The burners an inserter from one of `belts` drops into, each once.
local function fed_burners(belts)
  local out, seen = {}, {}
  for _, belt in pairs(belts) do
    local near = base_map.find {
      surface = belt.surface,
      position = belt.position,
      radius = INSERTER_REACH,
      type = "inserter",
    }
    for _, ins in ipairs(near) do
      local into = ins.drop_target
      local from = ins.pickup_target
      if
        from
        and from.valid
        and belts[from.unit_number] == from
        and into
        and into.valid
        and BURNER_TYPES[into.type]
        and into.burner
        and not seen[into.unit_number]
      then
        seen[into.unit_number] = true
        out[#out + 1] = into
      end
    end
  end
  return out
end

-- Whether a drill mining a fuel drops onto `belt`, one of `belts` (a coal line's own belt).
local function fuel_mined_onto(belt, belts)
  local drills = base_map.find {
    surface = belt.surface,
    position = belt.position,
    radius = DRILL_REACH,
    type = "mining-drill",
  }
  for _, drill in ipairs(drills) do
    local into = drill.drop_target
    if into and into.valid and belts[into.unit_number] == into and F.mines_fuel(drill) then
      return true
    end
  end
  return false
end

-- Whether `belt` carries a fuel now (on any of its lanes).
local function carries_fuel(belt)
  for i = 1, belt.get_max_transport_line_index() do
    for _, it in pairs(belt.get_transport_line(i).get_contents()) do
      local proto = prototypes.item[it.name]
      if proto and (proto.fuel_value or 0) > 0 then
        return true
      end
    end
  end
  return false
end

-- Whether the belts `upstream` bring fuel: one carries a fuel now, or a drill mining a fuel
-- drops onto one (a coal line's belt, empty for a moment).
local function brings_fuel(upstream)
  for _, belt in pairs(upstream) do
    if carries_fuel(belt) or fuel_mined_onto(belt, upstream) then
      return true
    end
  end
  return false
end

-- Whether another source brings fuel to `belts` (module header).
local function fed_otherwise(belts)
  for _, belt in pairs(belts) do
    if fuel_mined_onto(belt, belts) then
      return true
    end
    for _, b in ipairs(prev_belts(belt)) do
      if b.valid and belts[b.unit_number] ~= b and brings_fuel(walk(b, prev_belts, belts)) then
        return true
      end
    end
  end
  return false
end

-- The burners the tap chest's belt feeds and whether that belt is fed otherwise (module
-- header): (burners, fed); no belt from the chest: ({}, false).
function M.burners(chest)
  local first = tap_belt(chest)
  if not first then
    return {}, false
  end
  local belts = walk(first, next_belts)
  if fed_otherwise(belts) then
    return {}, true
  end
  return fed_burners(belts), false
end

-- The burners of `burners` no tap judged before claimed (`claimed`: unit number -> true); those
-- returned are claimed for this tap.
function M.own(burners, claimed)
  local out = {}
  for _, b in ipairs(burners) do
    local unit = b.valid and b.unit_number
    if unit and not claimed[unit] then
      claimed[unit] = true
      out[#out + 1] = b
    end
  end
  return out
end

return M
