-- What delivers an input item into a machine (the feed upkeep, commands/upkeep_feed.lua;
-- factorio-ai docs/mod_upkeep_supply.md A): a drill dropping into it the ore it mines,
-- or an inserter picking that item from a belt, a chest or another machine's output; and what the
-- belts into it do for the item (BRINGS, LEADS), by which its hand feeding ends for good (P4).
local F = require("commands.upkeep_feeds")
local links = require("commands.machine_links")
local roles = require("commands.chest_roles")

local M = {}

-- the machines an inserter takes from by their output (the rest: by their chest)
local MACHINE_TYPES = { furnace = true, ["assembling-machine"] = true }
-- a source that stands for want of energy delivers nothing, however stocked it is (the
-- fuel upkeep fuels a burner inserter; meanwhile the machine is hers when it runs low)
local STOPPED = { [defines.entity_status.no_fuel] = true, [defines.entity_status.no_power] = true }

-- an empty pickup's last contents are remembered this long (memory below)
M.MEMORY_TICKS = 36000
-- what the belts an inserter picks from for a machine do for the item: one brings it -- its pickup was
-- seen carrying the item and its inserter has energy --, or belts only lead there
M.BRINGS = "brings"
M.LEADS = "leads"

-- The item names a list of contents ({name, count} entries) holds, added to `set`.
local function add_names(set, contents)
  for _, it in pairs(contents or {}) do
    if (it.count or 0) > 0 then
      set[it.name] = true
    end
  end
end

-- The item names the entity an inserter picks from holds now ({} when it is empty, or
-- holds nothing an inserter takes).
local function source_items(from)
  local set = {}
  if F.BELT_TYPES[from.type] then
    for i = 1, from.get_max_transport_line_index() do
      add_names(set, from.get_transport_line(i).get_contents())
    end
    return set
  end
  -- (by its type: inventory index 1 is a container's chest but a furnace's FUEL --
  -- independent review: an iron furnace feeding a steel furnace read as coal, no line)
  local which = MACHINE_TYPES[from.type] and defines.inventory.crafter_output or defines.inventory.chest
  local inv = from.get_inventory(which)
  if inv then
    add_names(set, inv.get_contents())
  end
  return set
end

-- What the pickup `from` holds of `item`: true, false (only other items), "empty" (it
-- held the item when last seen holding something) or "unknown" (never seen holding
-- anything within MEMORY_TICKS: a source for any item -- but no proof of one, review: an
-- old empty coal belt beside a mined-out drill read as a dry ore line).
-- An empty one is judged by what it held when last seen holding something (memory:
-- {[unit number] = {tick, items}}, kept MEMORY_TICKS): a fuel inserter's empty coal
-- belt is no ore line that ran dry (review: it made a furnace without any ore line
-- "underfed", served only once its input lasted under LINE_DRY_S).
local function source_holds(from, item, memory)
  local set = source_items(from)
  local unit = from.unit_number
  if next(set) then
    if memory and unit then
      memory[unit] = { tick = game.tick, items = set }
    end
    return set[item] == true
  end
  local last = memory and unit and memory[unit]
  if last and game.tick - last.tick < M.MEMORY_TICKS then
    return last.items[item] and "empty" or false
  end
  return "unknown"
end

-- How a source dropping into the machine relates to `item`: its (a source for `item`),
-- stocked (it has the item at hand -- in its hand or at its pickup), unknown (its pickup
-- never seen holding anything), gone (a drill of another item with its resource gone).
local function read_source(src, item, memory)
  if src.type == "mining-drill" then
    local its = F.mines_item(src, item)
    return its, false, false, not its and F.drill_mined_out(src)
  end
  local held = src.held_stack
  if held and held.valid_for_read then
    local its = held.name == item
    return its, its, false, false
  end
  local from = links.source_of(src)
  local h = from and source_holds(from, item, memory)
  return h == true or h == "empty" or h == "unknown", h == true, h == "unknown", false
end

-- A dropping source that is no source for `item` (see judge_source): "mined_out" (a
-- drill of another item with its resource gone), "foreign" or nil; its reason added
-- to `why`.
local function other_source(src, item, gone, why)
  if gone then
    why[#why + 1] = src.name .. ":mined-out"
    return "mined_out"
  end
  -- (foreign: a drill with a resource it mines whose product is no fuel -- a coal
  -- drill dropping into a burner feeds its fuel slot, not its input; a drill with no
  -- target read is no proof of another ore)
  local foreign = false
  if
    src.type == "mining-drill"
    and src.mining_target
    and src.mining_target.valid
    and not F.mines_fuel(src)
  then
    foreign = true
  end
  why[#why + 1] = src.name .. ":not-for-" .. item
  return foreign and "foreign" or nil
end

-- Whether the inserter `src` takes `item` from a surplus chest of it (factorio-ai P9: an
-- ore's surplus chest with a furnace of its own -- the furnace smelts what is put away there).
local function from_surplus(src, item)
  if src.type ~= "inserter" then
    return false
  end
  local r = roles.get(links.source_of(src))
  return r ~= nil and r.role == "surplus" and r.item == item
end

-- What the belt the source `src` picks from does for the item (BRINGS, LEADS), nil when it picks from
-- none. `seen`: its pickup, or its hand, was seen holding the item.
local function belt_of(src, seen)
  local from = src.type ~= "mining-drill" and links.source_of(src)
  if not (from and F.BELT_TYPES[from.type]) then
    return nil
  end
  return seen and not STOPPED[src.status] and M.BRINGS or M.LEADS
end

-- One source of the machine judged for `item` (see M.input_line), its reason added to
-- `why`: "line", "drill_dry" (a drill of the item standing), "dry" (an inserter proven to bring it),
-- "dry_unknown" (only "unknown"), "mined_out", "foreign", "surplus" (it takes from a surplus chest of
-- the item) or nil (it drops elsewhere or is no source for `item`); and what its belt does (belt_of).
local function judge_source(src, item, memory, machine, why)
  local into = src.valid and links.drops_into(src, machine)
  if src.valid and not into then
    why[#why + 1] = src.name .. ":drops-elsewhere"
  end
  if not into then
    return nil
  end
  if from_surplus(src, item) then
    why[#why + 1] = src.name .. ":surplus-chest"
    return "surplus"
  end
  -- its: a source for `item`; stocked: it has the item at hand (in its hand or at
  -- its pickup) -- a line whatever its status says (live: an inserter from a chest
  -- of 788 ore reported waiting_for_source_items at one scan)
  local its, stocked, unknown, gone = read_source(src, item, memory)
  local belt = belt_of(src, its and not unknown)
  if not its then
    return other_source(src, item, gone, why), belt
  end
  if (stocked and not STOPPED[src.status]) or F.supplying(src) then
    return "line", belt
  end
  why[#why + 1] = src.name .. ":" .. F.status_name(src)
  if src.type == "mining-drill" then
    return "drill_dry", belt
  end
  return unknown and "dry_unknown" or "dry", belt
end

-- The verdict of the kinds `found` among a machine's sources (judge_source): a source proven dry -- a
-- drill of the item, a pickup or a hand seen holding it -- outweighs another drill mined out or of
-- another ore, one only "unknown" does not.
local function verdict(found)
  if found.line or found.surplus then
    return found.line and "line" or "surplus"
  elseif found.drill_dry or found.dry then
    return found.drill_dry and "drill_dry" or "dry"
  elseif found.mined_out or found.foreign then
    return found.mined_out and "mined_out" or "foreign"
  end
  return found.dry_unknown and "dry" or nil
end

-- What delivers `item` into `machine`: "line" (a source that has the item at hand and
-- is not stopped for want of energy, or supplies it now -- working, or waiting for room
-- in the machine), "surplus" (no line, but an inserter feeds it from a surplus chest of the
-- item: the chest's own furnace, P9 -- it smelts only what is put away, never fed by hand),
-- "drill_dry" (a drill of the item dropping into it stands: without fuel, without power), "dry"
-- (an inserter for it delivers nothing: its pickup empty, itself without fuel or power), "mined_out"
-- (a drill dropping into it whose resource is gone and no other source but pickups never seen holding
-- anything: the controller's to replace -- no hand supply once drills exist), "foreign" (no source
-- proven for it, but a drill of another resource, still mining and no fuel, drops into it: a line of
-- that other ore -- `item` fed by hand there smelts onto the line's belt as the wrong plate) or nil
-- (none: hers to feed); what stands between its sources and it, by their names (for the log); and
-- what the belts into it do for the item: BRINGS, LEADS or nil (no inserter into it picks from a belt).
-- An inserter whose pickup holds only other items is no line for `item` (the fuel
-- inserter from a coal belt -- an empty pickup by what it last held, `memory`: see
-- source_holds); one holding `item` in its hand is a line.
function M.input_line(machine, item, memory)
  local found, why, belt = {}, {}, nil
  for _, src in ipairs(links.around(machine)) do
    local kind, its_belt = judge_source(src, item, memory, machine, why)
    if kind then
      found[kind] = true
    end
    if its_belt and belt ~= M.BRINGS then
      belt = its_belt
    end
  end
  return verdict(found), why, belt
end

return M
