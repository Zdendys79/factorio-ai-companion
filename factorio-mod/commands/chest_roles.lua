-- Chest roles (factorio-ai docs/stores_and_buffers.md, P9): two roles are set, three kinds
-- are told of them (kind_of).
--   store   -- a giving chest, everyone may take from it. Its kind is read from what fills it:
--                buffer -- the "vyrovnavaci bedna" at a production: its machine outputs into
--                          it until the product goes straight onto a belt;
--                supply -- a store the helpers take from, filled from a belt: one per material
--                          at the end of the main belt;
--   surplus -- the "prebytkova bedna": the helpers put their surplus into it; several,
--              placed where its consumption is assured -- `at`:
--                "consumer" -- joined by an inserter into a consumer (a fuel chest, the
--                              plastic plant's coal chest): the consumer's;
--                "belt"     -- at a belt's start, its inserter putting onto the belt
--                              first (a plate row's head coal chest): the belt's;
--                "central"  -- in the central store near the map centre, for an item
--                              with no consumer: nobody's, so it may be taken from.
--              (a store has no `at`)
--
-- storage.chest_roles[unit_number] = {entity, role, item, at, fed, most}. A chest with a role is
-- judged by it for its item (another item by the old rule), not by the inserters round
-- it: a store and a central surplus chest give everything (even with an inserter taking
-- from them -- the old rule read such a chest as giving nothing) and are stores; a
-- consumer's or a belt's surplus chest gives nothing (review: her coal fetches drained
-- the fuel chests) and is no store. An entry goes with its chest
-- (script.register_on_object_destroyed -> M.on_destroyed); a read of an entry whose
-- entity is gone drops it too.
-- `fed` (true or nil) marks a mall cell's side chest she keeps topped up (upkeep_side_feed.lua,
-- factorio-ai P27). It is given on purpose (feed: /fac_side_feed), never by the plan of a new
-- mall: before the mall's circuit chain holds, a fed side chest fills its loop without limits.
-- Once given it is the chest's, as its role is: a chest replaced in place, put back or built
-- again after an attack takes it over (words_of, apply).
-- `most` (a count or nil) is what a bulk material's store may hold while its belt leads on past it
-- to a machine that takes the item (set_passing); nil at a belt's end: no limit.
--
-- /fac_chest_role <x> <y> <store|surplus|none> [item] [at] -- set (or clear) the role
--   of the chest at (x, y) -> {role, kind, item, at, unit} or {error}
-- /fac_store_target <item> <count> -- every store of `item` sized to hold `count` pieces (the
--   next growth's need, factorio-ai store_size_ops; game rule 74, P9: "every building the next
--   growth needs gets a store sized to that growth"), 0 back to BUFFER_SLOTS
--   -> {item, count, slots, stores} or {error}
-- /fac_passing_stores <json [{x, y, count}, ...]> -- the stores the belt leads on past to a machine
--   that takes their item, the whole list each time: a bulk material's holds `count` pieces there
--   (never under BUFFER_SLOTS), and one no longer named has no limit again (factorio-ai
--   passing_stores.py; P9: a store takes only what the consumers leave)
--   -> {stores, changed, missing} or {error}
local u = require("commands.init")
local base_map = require("commands.base_map")
local links = require("commands.machine_links")
local kinds = require("commands.entity_kinds")

local M = {}

local ROLES = { store = true, surplus = true }
-- the roles whose chest gives what it holds and is barred to its slots (store_slots)
local GIVING = { store = true }
M.BUFFER_SLOTS = 2 -- the slots of a store (buffer) chest: 2 stacks (game rule 74)
-- The materials building takes in quantity, and coal: their stores are not limited (game
-- rule 74, Zdendys: plates, gears, cables -- "all materials needed in quantity when
-- building"; coal added by him; landfill too, game rule 83: "3 bedny (ocelove) bez
-- nastaveneho limitu objemu"; transport belts: every line and route takes hundreds).
M.BULK = {
  ["iron-plate"] = true,
  ["copper-plate"] = true,
  ["steel-plate"] = true,
  ["stone-brick"] = true,
  ["iron-gear-wheel"] = true,
  ["copper-cable"] = true,
  ["electronic-circuit"] = true,
  ["coal"] = true,
  ["landfill"] = true,
  ["transport-belt"] = true,
}
-- where a surplus chest stands
local SURPLUS_AT = { consumer = true, belt = true, central = true }

local function book()
  storage.chest_roles = storage.chest_roles or {} -- (made on first use)
  return storage.chest_roles
end

-- item -> the pieces its stores are to hold (the next growth's need; /fac_store_target)
local function targets()
  storage.store_targets = storage.store_targets or {} -- (made on first use)
  return storage.store_targets
end

-- The stores of `item` that stand (their entries in the role book).
local function store_count(item)
  local n = 0
  for _, r in pairs(book()) do
    if GIVING[r.role] and r.item == item and r.entity and r.entity.valid then
      n = n + 1
    end
  end
  return n
end

-- The slots `count` pieces of `item` take in a store, never fewer than BUFFER_SLOTS.
local function slots_for(item, count)
  local proto = prototypes.item[item]
  return math.max(M.BUFFER_SLOTS, math.ceil(count / (proto and proto.stack_size or 1)))
end

-- The slots a store of `item` may fill: its share of the target (the target split across the
-- item's stores) at the item's stack size, never fewer than BUFFER_SLOTS; nil for a bulk material
-- (no bar, whatever fills the store: P9).
function M.store_slots(item)
  if M.BULK[item] then
    return nil
  end
  return slots_for(item, (targets()[item] or 0) / math.max(store_count(item), 1))
end

-- The role entry of the chest with the unit number `unit`, or nil: none, or the chest is gone.
function M.of_unit(unit)
  local roles = book()
  local r = roles[unit]
  if r and not (r.entity and r.entity.valid) then
    roles[unit] = nil
    return nil
  end
  return r
end

-- The role entry of `chest`, or nil.
function M.get(chest)
  if not (chest and chest.valid and chest.unit_number) then
    return nil
  end
  return M.of_unit(chest.unit_number)
end

-- The chests of `force` on `surface` with a role for `item`, from the role book itself (no
-- area search: only a chest with a role is a target of her put-away).
function M.chests_of(surface, force, item)
  local out = {}
  for _, r in pairs(book()) do
    local chest = r.entity
    if r.item == item and chest and chest.valid and chest.surface == surface and chest.force == force then
      out[#out + 1] = chest
    end
  end
  return out
end

-- The role entries of `force`'s chests on `surface` ({entity, role, item, at, fed}, the role book's
-- own tables -- read only), whatever their item: her relief's search for full output buffers, her
-- fuel book's for the belts' fuel chests and the side feeds' (upkeep_relief_chests.lua,
-- upkeep_chests.lua, upkeep_side_feed.lua).
function M.entries(surface, force)
  local out = {}
  for _, r in pairs(book()) do
    local chest = r.entity
    if chest and chest.valid and chest.surface == surface and chest.force == force then
      out[#out + 1] = r
    end
  end
  return out
end

-- Whether an inserter drops into `chest` what it picks from a belt.
local function filled_from_belt(chest)
  for _, source in ipairs(links.into(chest)) do
    local from = source.type == "inserter" and links.source_of(source)
    if from and kinds.IS_BELT[from.type] then
      return true
    end
  end
  return false
end

-- Whether an inserter takes from `chest` into a boiler: the plant's side fuel chest (P15).
function M.feeds_boiler(chest)
  for _, inserter in ipairs(links.out_of(chest)) do
    local into = links.target_of(inserter)
    if into and into.type == "boiler" then
      return true
    end
  end
  return false
end

-- The kind of chest of a role entry (P9's three kinds): surplus, or a store's by what fills it --
-- supply (from a belt) or buffer.
function M.kind_of(r)
  if r.role ~= "store" then
    return r.role
  end
  return (r.entity and r.entity.valid and filled_from_belt(r.entity)) and "supply" or "buffer"
end

-- Whether a role entry gives what it holds (a store, a central surplus chest).
local function giving(r)
  return GIVING[r.role] or (r.role == "surplus" and r.at == "central")
end

-- The bar of the store of the role entry `r`: a store is a BUFFER between a production and its
-- consumption (Zdendys: furnace > chest > belt, where she takes what her production needs),
-- not a warehouse -- its slots limited (store_slots: BUFFER_SLOTS, or what the next growth
-- takes), so a surplus nobody consumes backs the production up (a signal) instead of piling up
-- tons; a bulk material's store (BULK) has no limit (a bar an earlier rule left is lifted) but
-- while a machine further along its belt takes the item (`most`): unlimited there, it takes for good
-- what that machine lacks. Nor has a store whose limit is the whole chest or more.
local function store_bar(r)
  local inv = r.entity.get_inventory(defines.inventory.chest)
  if not inv then
    return
  end
  local slots = M.store_slots(r.item) or (r.most and slots_for(r.item, r.most))
  if slots and #inv > slots then
    inv.set_bar(slots + 1)
  else
    inv.set_bar()
  end
end

-- Set the target of `item`'s stores to `count` pieces (0 clears it) and bar every store of it
-- again. Returns the reply table or nil, error.
function M.set_target(item, count)
  if not (item and prototypes.item[item]) then
    return nil, "unknown item: " .. tostring(item)
  end
  if not count or count < 0 or count ~= math.floor(count) then
    return nil, "a target is a whole count >= 0, not " .. tostring(count)
  end
  targets()[item] = count > 0 and count or nil
  M.rebar(item)
  return { item = item, count = count, slots = M.store_slots(item) or "unbarred", stores = store_count(item) }
end

-- Every store of `item` barred again (its target's share changes with its target and with the
-- number of its stores).
function M.rebar(item)
  for _, r in pairs(book()) do
    if GIVING[r.role] and r.item == item and r.entity and r.entity.valid then
      store_bar(r)
    end
  end
end

-- The stores `list` ([{x, y, count}]) names hold `count` pieces of their item while a machine further
-- along their belt takes it, every other store has no such limit (module header): the whole list
-- each time, so nothing is left over from a belt that ends at its store again. Returns the reply
-- table; `missing`: the places with no store.
function M.set_passing(surface, list)
  local most, missing = {}, 0
  for _, row in ipairs(list) do
    local chest = base_map.chest_at(surface, { x = row.x, y = row.y })
    local r = chest and M.get(chest)
    if r and GIVING[r.role] then
      most[chest.unit_number] = row.count
    else
      missing = missing + 1
    end
  end
  local changed = 0
  for unit, r in pairs(book()) do
    if GIVING[r.role] and r.entity and r.entity.valid and r.most ~= most[unit] then
      r.most = most[unit]
      store_bar(r)
      changed = changed + 1
    end
  end
  return { stores = #list - missing, changed = changed, missing = missing }
end

-- on_configuration_changed: every store's bar set again by the rule of the version loaded (its slots
-- or the materials without a limit may differ from those the save's bars were set by), and the
-- entries of chests gone dropped.
function M.reapply_store_bars()
  for unit, r in pairs(storage.chest_roles or {}) do
    if r.entity and r.entity.valid then
      if GIVING[r.role] then
        store_bar(r)
      end
    else
      storage.chest_roles[unit] = nil
    end
  end
end

-- Why no chest can have `role` for `item` standing `at`, or nil: the one test of a role, for a
-- chest that stands and for a plan's piece (build_plan_check.lua).
function M.role_error(role, item, at)
  if not ROLES[role] then
    return "unknown chest role: " .. tostring(role)
  end
  if type(item) ~= "string" or not prototypes.item[item] then
    return "a chest role needs a known item, not " .. tostring(item)
  end
  if role == "surplus" and not SURPLUS_AT[at] then
    return "a surplus chest needs at = consumer | belt | central, not " .. tostring(at)
  end
  if role == "store" and at ~= nil then
    return "a store chest takes no at, not " .. tostring(at)
  end
  return nil
end

-- Set `chest`'s role (`role` nil clears it); `at` for a surplus chest. The same role set again keeps
-- its feed mark and its limit, another one starts without. Returns the entry or nil, error.
function M.set(chest, role, item, at)
  if not (chest and chest.valid and chest.unit_number) then
    return nil, "no chest"
  end
  if not kinds.IS_CHEST[chest.type] then
    return nil, "not a chest: " .. chest.name
  end
  local roles = book()
  if role == nil then
    roles[chest.unit_number] = nil
    return nil
  end
  local err = M.role_error(role, item, at)
  if err then
    return nil, err
  end
  local before = roles[chest.unit_number]
  local same = before and before.role == role and before.item == item and before.at == at
  roles[chest.unit_number] = {
    entity = chest,
    role = role,
    item = item,
    at = at,
    fed = same and before.fed or nil,
    most = same and before.most or nil,
  }
  if GIVING[role] then
    M.rebar(item)
  end
  script.register_on_object_destroyed(chest)
  return roles[chest.unit_number]
end

-- Mark `chest` as the side feed of `item`: a consumer's surplus chest of it she keeps topped up.
-- Returns the entry or nil, error.
function M.feed(chest, item)
  local r, err = M.set(chest, "surplus", item, "consumer")
  if r then
    r.fed = true
  end
  return r, err
end

-- Take the side feed's mark off `chest`; its role stays.
function M.unfeed(chest)
  local r = M.get(chest)
  if r then
    r.fed = nil
  end
end

-- What `chest` is for in words that outlive it, {role, item, at, fed}, or nil: kept before its
-- entity goes, for the chest that takes its place (apply).
function M.words_of(chest)
  local r = M.get(chest)
  return r and { role = r.role, item = r.item, at = r.at, fed = r.fed } or nil
end

-- What `words` (words_of, a plan's piece) say set on `chest`. Returns the entry or nil, error.
function M.apply(chest, words)
  local r, err = M.set(chest, words.role, words.item, words.at)
  if r and words.fed then
    r.fed = true
  end
  return r, err
end

-- on_object_destroyed: a registered chest gone -- its role goes with it.
function M.on_destroyed(ev)
  -- (registrations are global across mods and useful_id is per object type: only an
  -- entity's is a unit number -- review)
  if storage.chest_roles and ev.useful_id and ev.type == defines.target_type.entity then
    local r = storage.chest_roles[ev.useful_id]
    storage.chest_roles[ev.useful_id] = nil
    -- (a store gone: the others of its item take its share of the target)
    if r and GIVING[r.role] and storage.store_targets and storage.store_targets[r.item] then
      M.rebar(r.item)
    end
  end
end

-- What `chest` gives of `item` by its role, or nil when it has no role for that item
-- (the caller's own rule then -- a store of iron plates holding coal is judged for the
-- coal by the old rule).
function M.share(chest, item, n)
  local r = M.get(chest)
  if not r or r.item ~= item then
    return nil
  end
  return giving(r) and n or 0
end

-- Whether `chest` is a store of `item` by its role (true / false), or nil when it has
-- no role for that item.
function M.store(chest, item)
  local r = M.get(chest)
  if not r or r.item ~= item then
    return nil
  end
  return giving(r)
end

-- The rank of `chest` as a target for her surplus of `item` (0 the plant's side fuel chest,
-- 1 its store, 2 a consumer's or a belt's surplus chest of it, 3 a central one), or nil: no
-- role for it.
function M.target_rank(chest, item)
  local r = M.get(chest)
  if not r or r.item ~= item then
    return nil
  end
  if GIVING[r.role] then
    return 1
  end
  -- (the plant's side fuel chest first: the boilers have no hand rescue, P4, P15)
  if r.at == "consumer" and M.feeds_boiler(chest) then
    return 0
  end
  return r.at == "central" and 3 or 2
end

-- What `chest` takes of `item` beside its own: {item, rank, room}, or nil when the put-away brings
-- none there now.
local function also_takes(chest, inv, item, rank_of)
  local rank = inv and rank_of(chest, item)
  return rank and { item = item, rank = rank, room = inv.get_insertable_count(item) } or nil
end

-- The register as Python reads it (/fac_chests, surplus_target.lua): a row a chest with a role, its
-- `rank` as `rank_of(chest, item)` tells it -- the put-away's order, which stands on this register and
-- so is handed in --, `slots` what it may hold under its bar, `room` how many of its item still go in.
-- `guest`: the item the put-away brings into chests of another's too; a row of such a chest tells its
-- place there as `also` (also_takes). A role whose chest is gone is dropped.
function M.rows(rank_of, guest)
  local out = {}
  for unit, r in pairs(book()) do
    local chest = r.entity
    if chest and chest.valid then
      local inv = chest.get_inventory(defines.inventory.chest)
      out[#out + 1] = {
        x = chest.position.x,
        y = chest.position.y,
        role = r.role,
        kind = M.kind_of(r),
        item = r.item,
        at = r.at,
        name = chest.name,
        count = chest.get_item_count(r.item),
        slots = inv and inv.get_bar() - 1,
        stack = prototypes.item[r.item] and prototypes.item[r.item].stack_size,
        room = inv and inv.get_insertable_count(r.item),
        rank = rank_of(chest, r.item),
        also = r.item ~= guest and also_takes(chest, inv, guest, rank_of) or nil,
      }
    else
      storage.chest_roles[unit] = nil
    end
  end
  return out
end

commands.add_command("fac_chest_role", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)%s+(%S+)%s*(%S*)%s*(%S*)$", cmd.parameter)
    local x, y, role = tonumber(args[1]), tonumber(args[2]), args[3]
    local item = args[4] ~= "" and args[4] or nil
    local at = args[5] ~= "" and args[5] or nil
    local chest = base_map.chest_at(game.surfaces[1], { x = x, y = y })
    if not chest then
      u.json_response({ error = "no chest at " .. x .. "," .. y })
      return
    end
    local r, err = M.set(chest, role ~= "none" and role or nil, item, at)
    if err then
      u.json_response({ error = err })
      return
    end
    u.json_response({
      role = r and r.role or "none",
      kind = r and M.kind_of(r) or "none",
      item = r and r.item,
      at = r and r.at,
      unit = chest.unit_number,
    })
  end)
end)

commands.add_command("fac_store_target", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%d+)$", cmd.parameter)
    local r, err = M.set_target(args[1], tonumber(args[2]))
    u.json_response(r or { error = err })
  end)
end)

commands.add_command("fac_passing_stores", nil, function(cmd)
  u.safe_command(function()
    local list = u.json_param(cmd.parameter, "passing stores")
    if not list then
      return
    end
    for _, row in ipairs(list) do
      if not (tonumber(row.x) and tonumber(row.y) and tonumber(row.count)) then
        u.json_response({ error = "a store needs x, y and count" })
        return
      end
    end
    u.json_response(M.set_passing(game.surfaces[1], list))
  end)
end)

return M
