-- What feeds a burner its fuel (the mod's fuel upkeep, commands/upkeep.lua): whether it
-- has a supply line of its own, or a fuel chest that is hers to fill (Zdendys: she
-- supplies a production or a chest no belt with that material reaches yet).
local u = require("commands.init")
local faults = require("commands.faults")
local roles = require("commands.chest_roles")
local belt_contents = require("commands.belt_contents")
local links = require("commands.machine_links")
local kinds = require("commands.entity_kinds")
local Fuel = require("commands.fuel_items")

local M = {}

-- the chests beside the plain ones (entity_kinds.PLAIN_CHESTS: hers to fill) an inserter may pick
-- from: judged by what they hold, never hers
-- (review: a logistic plate buffer counted as a fuel line)
local OTHER_STORES = {
  ["logistic-container"] = true,
  ["infinity-container"] = true,
  ["linked-container"] = true,
}
-- the vehicles an inserter may unload, with their inventory
local VEHICLE_STORES = { ["cargo-wagon"] = defines.inventory.cargo_wagon, car = defines.inventory.car_trunk }
-- the belts whose lanes tell what an inserter picking from them carries
local BELT_TYPES = {
  ["transport-belt"] = true,
  ["underground-belt"] = true,
  splitter = true,
  ["lane-splitter"] = true,
  ["linked-belt"] = true,
  loader = true,
  ["loader-1x1"] = true,
}
-- a supply line keeps a burner at 5 fuel items (live); under this many it falls behind
M.LINE_MIN_ITEMS = 4

-- Whether a mining drill mines a fuel (its resource's product is one): a coal
-- drill dropping into a burner feeds its fuel, an iron drill dropping into a furnace
-- only its ore.
function M.mines_fuel(drill)
  local res = drill.mining_target
  local mineable = res and res.valid and res.prototype.mineable_properties
  for _, product in pairs((mineable and mineable.products) or {}) do
    if product.type == "item" and Fuel.is_chemical(product.name) then
      return true
    end
  end
  return false
end

-- Whether a crafting machine's recipe makes a fuel (a furnace / assembler an inserter
-- takes from feeds fuel only then -- review: plates from a furnace are no fuel). A
-- failed recipe read is told (commands/faults.lua).
local function makes_fuel(machine)
  local what = "reading the recipe of a " .. machine.name .. ", counted as making no fuel,"
  local ok, recipe = faults.try("upkeep", what, machine.get_recipe)
  if not (ok and recipe) then
    return false
  end
  for _, product in pairs(recipe.products or {}) do
    if product.type == "item" and Fuel.is_chemical(product.name) then
      return true
    end
  end
  return false
end

-- What fills the chest: "fuel" (an inserter or a fuel-mining drill drops into it -- a
-- supply of its own: a belt line, a coal pair v2's drill; live: an emptied fuel chest
-- had coal back before any task), "ore" (only drills mining no fuel -- an ore buffer,
-- review: no fuel chest, coal is not to go into it), or nil (nothing: hers to fill).
local function chest_filled_by(chest)
  local ore = false
  for _, src in ipairs(links.into(chest)) do
    if src.type == "inserter" or M.mines_fuel(src) then
      return "fuel"
    end
    ore = true
  end
  return ore and "ore" or nil
end

-- What the items `held` ({name = count}) are: "fuel" (a fuel among them), "other" (only items
-- that are no fuel) or "empty".
local function contents_kind(held)
  local kind = "empty"
  for name in pairs(held) do
    if Fuel.is_chemical(name) then
      return "fuel"
    end
    kind = "other"
  end
  return kind
end

-- What the belt an inserter picks from carries, all its lanes: contents_kind.
local function belt_kind(belt)
  return contents_kind(belt_contents.counts(belt))
end

-- What the inventory `inv` holds (nil: none, "empty"): contents_kind.
local function inventory_kind(inv)
  local held = {}
  for _, item in pairs((inv and inv.get_contents()) or {}) do
    held[item.name] = item.count
  end
  return contents_kind(held)
end

-- What a chest holds: contents_kind.
local function chest_kind(chest)
  return inventory_kind(chest.get_inventory(defines.inventory.chest))
end

-- Whether a chest is a fuel chest: empty, or holding only fuels (review: an ore chest
-- feeding a furnace by an inserter is no fuel feed -- coal is not to go into it, and a
-- full mixed one left a starving burner to nobody; an empty one that once held ore
-- gets coal, which its inserter then hands the burner as fuel -- harmless).
local function fuel_chest(chest)
  local inv = chest.get_inventory(defines.inventory.chest)
  if not inv then
    return false
  end
  for _, item in pairs(inv.get_contents()) do
    if not Fuel.is_chemical(item.name) then
      return false
    end
  end
  return true
end

-- Whether an inserter holds an item that is no fuel (an ore inserter from a belt with
-- a gap at its pickup -- review: an "empty" belt then counted as a coal line).
local function holds_no_fuel(ins)
  local held = ins.held_stack
  return held ~= nil and held.valid_for_read and not Fuel.is_chemical(held.name)
end

-- A source's status name ("?" when unknown) -- for the logs.
local status_names
local function status_name(s)
  if not status_names then
    status_names = {}
    for k, v in pairs(defines.entity_status) do
      status_names[v] = k
    end
  end
  return status_names[s.status] or "?"
end

-- Whether a source feeding a burner supplies it: working (low power too -- slower, it
-- still delivers; review), or waiting for room in the burner (live: an inserter keeps
-- a burner at 5 fuel items -- a boiler's ~12 s, a drill's ~140 s -- and waits for
-- space; one from an emptied belt waits for source items, a coal pair's partner drill
-- mined out or without fuel stands).
local function supplying(src)
  local s = src.status
  return s == defines.entity_status.working
    or s == defines.entity_status.low_power
    or s == defines.entity_status.waiting_for_space_in_destination
end

-- Whether the filters of the inserter `ins` let it move `name`.
local function moves(ins, name)
  if not ins.use_filters then
    return true
  end
  local listed = false
  for i = 1, ins.filter_slot_count do
    local f = ins.get_filter(i)
    if f and f.name == name then
      listed = true
    end
  end
  if ins.inserter_filter_mode == "blacklist" then
    return not listed
  end
  return listed
end

-- Whether an inserter from a fuel chest waits only for the burner's slot to empty: it
-- waits for source items, the burner's slot holds a fuel, and none of the chest's
-- fuels fits it (live: a chest of wood for a slot of coal -- the inserter takes the
-- wood the moment the slot runs empty, the burner never stops; served by hand as a
-- feed down, its slot was topped up with coal again and again, the wood never used).
-- Only a fuel the burner burns and the inserter may move counts as waiting (review: a
-- coal-filtered inserter or a fuel of another category would never deliver it).
local function waits_for_slot(ins, chest, e)
  if ins.status ~= defines.entity_status.waiting_for_source_items then
    return false
  end
  local slot = e.burner.inventory
  if slot.is_empty() then
    return false
  end
  local inv = chest.get_inventory(defines.inventory.chest)
  local any = false
  for _, item in pairs(inv.get_contents()) do
    if Fuel.burns(e, item.name) and moves(ins, item.name) then
      any = true
      if slot.get_insertable_count({ name = item.name, quality = item.quality }) > 0 then
        return false
      end
    end
  end
  return any
end

-- `src` is a supply line of the burner's own: noted, supplying or why not.
local function note_line(f, src)
  f.other = true
  if supplying(src) then
    f.other_ok = true
  else
    f.why = src.name .. " " .. status_name(src)
  end
end

-- The inserter `src` takes from the fuel chest `from` into the burner `e`: whether it
-- supplies, the chest listed once.
local function note_chest(f, seen, src, from, e)
  if supplying(src) then
    f.chest_ok = true
  elseif waits_for_slot(src, from, e) then
    f.chest_ok, f.chest_waits = true, true
  else
    f.chest_why = src.name .. " " .. status_name(src)
  end
  if not seen[from.unit_number or from] then
    seen[from.unit_number or from] = true
    f.chests[#f.chests + 1] = from
  end
end

-- a belt, a chest a line fills, or a logistic chest: a fuel line unless it
-- carries only what is no fuel; an empty one is a coal line run dry (its
-- inserter's status tells) -- unless its inserter holds what is no fuel (a
-- gap on an ore belt)
local function line_carries_fuel(src, from, store)
  local kind = store and chest_kind(from) or belt_kind(from)
  return kind == "fuel" or (kind == "empty" and not holds_no_fuel(src))
end

-- Whether `from` is a machine (furnace, assembler) making a fuel; nil when no machine.
local function machine_makes_fuel(from)
  if kinds.IS_MAKER[from.type] then
    return makes_fuel(from) == true
  end
  return nil
end

-- An inserter (or other non-drill source) dropping into the burner `e`, judged by what it
-- picks up from.
local function judge_inserter(f, seen, src, e)
  local from = links.source_of(src)
  local chest = from and kinds.IS_PLAIN_CHEST[from.type]
  -- (a chest a drill mining no fuel fills is an ore buffer: no fuel feed)
  local filled = chest and chest_filled_by(from)
  local store = filled == "fuel" or (from and OTHER_STORES[from.type])
  if store or (from and BELT_TYPES[from.type]) then
    if line_carries_fuel(src, from, store) then
      note_line(f, src)
    end
    return
  end
  if chest then
    if not filled and fuel_chest(from) then
      note_chest(f, seen, src, from, e)
    end
    return
  end
  local machine = from and machine_makes_fuel(from)
  if machine == nil or machine then
    note_line(f, src) -- a machine making a fuel; the ground, anything else
  end
end

-- Whether the coal drill `drill` feeds `burner`: it drops into it, or into a chest an inserter hands
-- it from (the chest-fed pair).
local function drill_feeds(drill, burner)
  if links.drops_into(drill, burner) then
    return true
  end
  local chest = links.target_of(drill)
  for _, ins in ipairs(chest and kinds.IS_PLAIN_CHEST[chest.type] and links.out_of(chest) or {}) do
    if links.target_of(ins) == burner then
      return true
    end
  end
  return false
end

-- The drills behind the fuel source `src` of a burner: itself, or those that fill the chest it takes from.
local function drills_behind(src)
  if src.type == "mining-drill" then
    return { src }
  end
  local from = links.source_of(src)
  return from and kinds.IS_PLAIN_CHEST[from.type] and links.into(from) or {}
end

-- The partner of the coal drill `e` in a pair, or nil: the coal drill among its fuel's `sources` that
-- lives on e's coal in turn (factorio-ai P4: a pair needs no refuelling).
local function pair_partner(e, sources)
  if e.type ~= "mining-drill" or not M.mines_fuel(e) then
    return nil
  end
  for _, src in ipairs(sources) do
    for _, drill in ipairs(drills_behind(src)) do
      if drill ~= e and drill.type == "mining-drill" and M.mines_fuel(drill) and drill_feeds(e, drill) then
        return drill
      end
    end
  end
  return nil
end

-- What feeds the burner its fuel: {other, other_ok, why, chests, chest_ok, chest_waits,
-- chest_why, partner} (chest_waits: chest_ok only because its inserter waits for the slot to
-- empty -- waits_for_slot -- the LINE_MIN_ITEMS rule not applied).
-- - other: a supply line of its own -- an inserter from a belt or a chest an inserter
--   / a fuel-mining drill fills (unless it carries only items that are no fuel: an ore
--   belt, a plate buffer -- review: an idle ore inserter's status looked like a fuel
--   supply), from the ground, or from a machine making a fuel; a drill mining a fuel (a
--   coal pair's drills feed each other);
-- - other_ok: one of those sources supplies it (supplying) and its fuel slot holds at
--   least LINE_MIN_ITEMS (review: an inserter at the insertion limit keeps 5 items in
--   it, so fewer means the fuel does not keep up -- whatever the line's status); why:
--   what does not supply, for the log;
-- - chests: the fuel chests (plain containers, empty or holding only fuels, filled by
--   nothing) inserters feed it from -- hers to fill -- nearest first;
-- - chest_ok: one of the inserters from them supplies it and its fuel slot holds at
--   least LINE_MIN_ITEMS (beside a supply line: one), or one waits only for its slot to empty
--   (waits_for_slot -- chest_waits, the slot's count not judged); chest_why: what does not supply;
-- - partner: the drill of its pair (pair_partner), nil for any other burner.
-- An iron drill's ore, an inserter from an ore belt, an ore chest, an ore buffer or a
-- furnace making plates is no fuel feed: such a burner counts as having none.
function M.feeds(e)
  local f = { other = false, other_ok = false, why = nil, chests = {}, chest_ok = false }
  local seen, sources = {}, links.into(e)
  f.partner = pair_partner(e, sources)
  for _, src in ipairs(sources) do
    if src.type ~= "mining-drill" then
      judge_inserter(f, seen, src, e)
    elseif M.mines_fuel(src) then
      note_line(f, src)
    end
  end
  local n = e.burner.inventory.get_item_count()
  if f.other_ok and n < M.LINE_MIN_ITEMS then
    f.other_ok, f.why = false, "only " .. n .. " fuel items in it"
  end
  -- (beside a line the chest's fuel follows the line's: the slot changes over from one kind to the other and
  -- fills anew piece by piece while the burner runs on -- only an empty one lacks)
  local least = f.other and 1 or M.LINE_MIN_ITEMS
  if f.chest_ok and not f.chest_waits and n < least then
    f.chest_ok, f.chest_why = false, "only " .. n .. " fuel items in it"
  end
  table.sort(f.chests, function(a, b)
    return u.distance(a.position, e.position) < u.distance(b.position, e.position)
  end)
  return f
end

-- the burners a chest feeds through its inserters
local FED_TYPES = { furnace = true, ["mining-drill"] = true, boiler = true }

-- The burners (furnace, mining drill, boiler) the inserters picking up from the chest
-- drop into -- all that the chest feeds (review: a group of only the burners under the
-- scan's cheap check overrated its time left), each once.
function M.chest_burners(chest)
  local out, seen = {}, {}
  for _, ins in ipairs(links.out_of(chest)) do
    local into = links.target_of(ins)
    if into and FED_TYPES[into.type] and into.burner and not seen[into.unit_number or into] then
      seen[into.unit_number or into] = true
      out[#out + 1] = into
    end
  end
  return out
end

-- Whether a burner inserter feeds itself: what it picks up from carries a fuel (a belt
-- or a chest holding one, a machine making one) -- live: such an inserter refuels from
-- what it carries and keeps ~1 fuel item; a fully drained one never restarts by itself,
-- even with coal at its pickup (only a hand delivery revives it).
-- An empty pickup (a gap on a coal belt, a chest emptied a moment) counts as fuel unless
-- the inserter holds what is no fuel -- the rule of feeds() (review: a sparse coal
-- belt's gap made it look unfed and hand-fed at once, the task cancelled next scan).
function M.inserter_self_fed(ins)
  local held = ins.held_stack
  if held and held.valid_for_read and Fuel.is_chemical(held.name) then
    return true
  end
  local from = links.source_of(ins)
  if not from then
    return false
  end
  local kind
  if BELT_TYPES[from.type] then
    kind = belt_kind(from)
  elseif kinds.IS_PLAIN_CHEST[from.type] or OTHER_STORES[from.type] then
    kind = chest_kind(from)
  elseif VEHICLE_STORES[from.type] then
    -- (unloading a wagon / a car -- review: one carrying coal feeds itself too)
    kind = inventory_kind(from.get_inventory(VEHICLE_STORES[from.type]))
  elseif kinds.IS_MAKER[from.type] then
    return makes_fuel(from) == true
  else
    return false
  end
  return kind == "fuel" or (kind == "empty" and not holds_no_fuel(ins))
end

-- Whether a mining drill mines `item` (its resource's products hold it).
function M.mines_item(drill, item)
  local res = drill.mining_target
  local mineable = res and res.valid and res.prototype.mineable_properties
  for _, product in pairs((mineable and mineable.products) or {}) do
    if product.type == "item" and product.name == item then
      return true
    end
  end
  return false
end

-- Whether a drill mining `item` drops into the chest (its output chest).
local function drill_fills(chest, item)
  for _, src in ipairs(links.into(chest)) do
    if src.type == "mining-drill" and M.mines_item(src, item) then
      return true
    end
  end
  return false
end

-- a drill's output chest an inserter also picks from (a coal pair v2's, a coal-row
-- unit's -- it feeds the partner drill) keeps this many of the item for it
M.DRILL_CHEST_KEEP = 10

-- How many of `item` she may take from the chest as a store (Zdendys 2026-11-09: her
-- material comes from the drills' supply chests, not from hand mining): a chest no
-- inserter picks from -- all of it; a fuel drill's output chest an inserter also picks
-- from (a coal pair's, a coal-row unit's: it fuels the partner) -- all of it less
-- DRILL_CHEST_KEEP; any other chest an inserter picks from (it feeds a machine or a
-- line -- an ore chest feeding a furnace: review) -- none.
function M.store_share(chest, item)
  local n = chest.get_item_count(item)
  if n <= 0 then
    return 0
  end
  -- (a chest with a role is judged by it: a store -- even feeding a belt -- and a central
  -- surplus chest give everything, a consumer's or a belt's surplus chest nothing --
  -- commands/chest_roles.lua)
  local by_role = roles.share(chest, item, n)
  -- (a fuel drill's output chest keeps its partner's DRILL_CHEST_KEEP even as a store --
  -- Zdendys: a coal pair's chest is the coal's store, its partner fed from it first)
  if by_role and by_role > 0 and Fuel.is_chemical(item) and drill_fills(chest, item) then
    return math.max(0, by_role - M.DRILL_CHEST_KEEP)
  end
  if by_role then
    return by_role
  end
  if not links.picked_from(chest) then
    return n
  end
  if Fuel.is_chemical(item) and drill_fills(chest, item) then
    return math.max(0, n - M.DRILL_CHEST_KEEP)
  end
  return 0
end

-- Whether the chest is a store of `item` at all (store_share's rule, whatever it holds
-- now): no inserter picks from it, or it is a fuel drill's output chest.
function M.is_store(chest, item)
  local by_role = roles.store(chest, item)
  if by_role ~= nil then
    return by_role
  end
  if not links.picked_from(chest) then
    return true
  end
  return Fuel.is_chemical(item) and drill_fills(chest, item)
end

-- (shared with the feed upkeep's input lines, commands/upkeep_lines.lua)
M.supplying = supplying
M.status_name = status_name
M.BELT_TYPES = BELT_TYPES
remote.add_interface("fac_feeds", { takes_from = links.takes_from })

-- Whether a drill's resource is gone: its status says so, or no resource lies in its
-- mining area (0.16.188: a burner drill mined out while it had no fuel -- her hand
-- mining its last ore -- reports no_fuel, not no_minable_resources: live probe; its
-- furnace was read as having no ore line and fed by hand, and the drill itself was
-- fuelled -- factorio-ai STATUS item 5).
function M.drill_mined_out(drill)
  if drill.status == defines.entity_status.no_minable_resources then
    return true
  end
  return drill.surface.count_entities_filtered { area = drill.mining_area, type = "resource" } == 0
end

return M
