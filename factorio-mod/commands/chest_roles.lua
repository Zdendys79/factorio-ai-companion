-- Chest roles (factorio-ai docs/stores_and_buffers.md, P9: three kinds of chest):
--   buffer  -- the "vyrovnavaci bedna" at a production: its machine outputs into it until
--              the product goes straight onto a belt; everyone may take from it;
--   supply  -- a store the helpers take from: one per material at the end of the main belt;
--   store   -- the older name of a giving chest, set by builds of before the three kinds: its
--              kind is read from what fills it (kind_of: an inserter from a belt -- supply,
--              anything else -- buffer);
--   surplus -- the "prebytkova bedna": the helpers put their surplus into it; several,
--              placed where its consumption is assured -- `at`:
--                "consumer" -- joined by an inserter into a consumer (a fuel chest, the
--                              plastic plant's coal chest): the consumer's;
--                "belt"     -- at a belt's start, its inserter putting onto the belt
--                              first (a plate row's head coal chest): the belt's;
--                "central"  -- in the central store near the map centre, for an item
--                              with no consumer: nobody's, so it may be taken from;
--              a store's `at` is nil or "machine" -- the store at a lone machine's output
--              (factorio-ai assembler_site_ops.output_store): its stock is bounded even for a
--              bulk material, so the machine stops once its consumers' draw is held (P9).
--
-- storage.chest_roles[unit_number] = {entity, role, item, at}. A chest with a role is
-- judged by it for its item (another item by the old rule), not by the inserters round
-- it: a store and a central surplus chest give everything (even with an inserter taking
-- from them -- the old rule read such a chest as giving nothing) and are stores; a
-- consumer's or a belt's surplus chest gives nothing (review: her coal fetches drained
-- the fuel chests) and is no store. An entry goes with its chest
-- (script.register_on_object_destroyed -> M.on_destroyed); a read of an entry whose
-- entity is gone drops it too.
--
-- /fac_chest_role <x> <y> <buffer|supply|store|surplus|none> [item] [at] -- set (or clear)
--   the role of the chest at (x, y) -> {role, kind, item, at, unit} or {error}
-- /fac_chests -- {count, chests = [{x, y, role, kind, item, at, name, count, slots, stack}]}
-- /fac_store_target <item> <count> -- every store of `item` sized to hold `count` pieces (the
--   next growth's need, factorio-ai store_size_ops; game rule 74, P9: "every building the next
--   growth needs gets a store sized to that growth"), 0 back to BUFFER_SLOTS
--   -> {item, count, slots, stores} or {error}
local u = require("commands.init")
local base_map = require("commands.base_map")

local M = {}

local CHEST_TYPES = { "container", "logistic-container" }

M.ROLES = { store = true, buffer = true, supply = true, surplus = true }
-- the roles whose chest gives what it holds and is barred to its slots (store_slots)
local GIVING = { store = true, buffer = true, supply = true }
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
  -- the reserves made ahead in thousands (P27, game rule 122): rails, substations, solar panels
  -- and accumulators, the takers of the surplus steel
  ["rail"] = true,
  ["substation"] = true,
  ["solar-panel"] = true,
  ["accumulator"] = true,
}
M.AT = { consumer = true, belt = true, central = true }
-- where a store stands: at a lone machine's output (its stock bounded, store_slots)
M.STORE_AT = { machine = true }

local function book()
  storage.chest_roles = storage.chest_roles or {} -- (lazily: no init without a version change)
  return storage.chest_roles
end

-- item -> the pieces its stores are to hold (the next growth's need; /fac_store_target)
local function targets()
  storage.store_targets = storage.store_targets or {} -- (lazily, as book)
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

-- The slots a store of `item` standing `at` may fill: its share of the target (the target split
-- across the item's stores) at the item's stack size, never fewer than BUFFER_SLOTS; nil for a
-- bulk material (no bar) but at a lone machine's output (STORE_AT: a machine with no belt to
-- take its product makes only what its consumers draw).
function M.store_slots(item, at)
  if M.BULK[item] and not M.STORE_AT[at] then
    return nil
  end
  local want = targets()[item] or 0
  local proto = prototypes.item[item]
  local stack = proto and proto.stack_size or 1
  local share = want / math.max(store_count(item), 1)
  return math.max(M.BUFFER_SLOTS, math.ceil(share / stack))
end

-- An entry saved by 0.16.214/0.16.215 (roles buffer, central, surplus without a place)
-- converted to the two kinds in place (review: a relocation copying an old role made
-- the mod refuse its whole plan).
local OLD = { buffer = "consumer", central = "central" }
local function upgrade(r)
  if OLD[r.role] then
    r.at, r.role = OLD[r.role], "surplus"
  elseif r.role == "surplus" and not r.at then
    r.at = "belt"
  end
end

-- The role entry of `chest`, or nil.
function M.get(chest)
  if not (chest and chest.valid and chest.unit_number) then
    return nil
  end
  local roles = book()
  local r = roles[chest.unit_number]
  if r and not (r.entity and r.entity.valid) then
    roles[chest.unit_number] = nil
    return nil
  end
  if r then
    upgrade(r)
  end
  return r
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

-- The role entries of `force`'s chests on `surface` ({entity, role, item, at}, the role book's own
-- tables -- read only), whatever their item: her relief's search for full output buffers and her
-- fuel book's for the belts' fuel chests (upkeep_relief_chests.lua, upkeep_chests.lua).
function M.entries(surface, force)
  local out = {}
  for _, r in pairs(book()) do
    local chest = r.entity
    if chest and chest.valid and chest.surface == surface and chest.force == force then
      upgrade(r)
      out[#out + 1] = r
    end
  end
  return out
end

local BELT_TYPES = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true }

-- how far from a chest the centre of an inserter serving it may lie (a long-handed one too), and
-- of one right beside it
local INSERTER_REACH = 3
local BESIDE = 1.5

-- Whether an inserter of the map within `radius` of `chest` passes `test(inserter)`.
local function any_inserter(chest, radius, test)
  local near = { surface = chest.surface, position = chest.position, radius = radius, type = "inserter" }
  for _, ins in ipairs(base_map.find(near)) do
    if test(ins) then
      return true
    end
  end
  return false
end

-- Whether an inserter of the map drops into `chest` what it picks from a belt.
local function filled_from_belt(chest)
  return any_inserter(chest, INSERTER_REACH, function(ins)
    local from = ins.pickup_target
    return ins.drop_target == chest and from ~= nil and BELT_TYPES[from.type] == true
  end)
end

-- Whether an inserter takes from `chest` into a boiler: the plant's side fuel chest (P15).
function M.feeds_boiler(chest)
  return any_inserter(chest, INSERTER_REACH, function(ins)
    local into = ins.drop_target
    return ins.pickup_target == chest and into ~= nil and into.type == "boiler"
  end)
end

-- The kind of chest of a role entry (P9's three kinds): buffer, supply or surplus; an
-- entry of the older "store" role by what fills it.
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

-- The bar of a store chest of `item`: a store is a BUFFER between a production and its
-- consumption (Zdendys: furnace > chest > belt, where she takes what her production needs),
-- not a warehouse -- its slots limited (store_slots: BUFFER_SLOTS, or what the next growth
-- takes), so a surplus nobody consumes backs the production up (a signal) instead of piling up
-- tons; a bulk material's store (BULK) has no limit (a bar an earlier rule left is lifted), nor
-- has a store whose target is the whole chest or more; a lone machine's store (`at` "machine")
-- is barred whatever its item.
function M.store_bar(chest, item, at)
  local inv = chest.get_inventory(defines.inventory.chest)
  if not inv then
    return
  end
  local slots = M.store_slots(item, at)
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

-- Whether `chest` is filled by an inserter right beside it taking from an assembling machine: a
-- lone machine's output store.
local function at_machine(chest)
  return any_inserter(chest, BESIDE, function(ins)
    local from = ins.pickup_target
    return ins.drop_target == chest and from ~= nil and from.valid and from.type == "assembling-machine"
  end)
end

-- A store registered without its place (before a store knew `at`) given `at` "machine" when a
-- machine's inserter fills it -- its stock bounded like a new one's (P9), on its next rebar.
local function heal_at(r)
  if r.role == "store" and r.at == nil and at_machine(r.entity) then
    r.at = "machine"
  end
end

-- Every store of `item` barred again (its target's share changes with its target and with the
-- number of its stores).
function M.rebar(item)
  for _, r in pairs(book()) do
    if GIVING[r.role] and r.item == item and r.entity and r.entity.valid then
      heal_at(r)
      M.store_bar(r.entity, item, r.at)
    end
  end
end

-- on_configuration_changed: every store's bar set again by the current rule (a save made
-- with an older mod keeps the bars of its rule otherwise), an older store's place healed.
function M.reapply_store_bars()
  for unit, r in pairs(storage.chest_roles or {}) do
    if r.entity and r.entity.valid then
      if GIVING[r.role] then
        heal_at(r)
        M.store_bar(r.entity, r.item, r.at)
      end
    else
      storage.chest_roles[unit] = nil
    end
  end
end

-- Why a chest of `role` cannot stand `at` (a surplus chest's place, a store's STORE_AT), or nil.
local function place_error(role, at)
  if role == "surplus" and not M.AT[at] then
    return "a surplus chest needs at = consumer | belt | central, not " .. tostring(at)
  end
  if role ~= "surplus" and at ~= nil and not M.STORE_AT[at] then
    return "a " .. role .. " chest takes at = machine or none, not " .. tostring(at)
  end
  return nil
end

-- Set `chest`'s role (`role` nil clears it); `at` for a surplus chest or a machine's store. Returns the entry
-- or nil, error.
function M.set(chest, role, item, at)
  if not (chest and chest.valid and chest.unit_number) then
    return nil, "no chest"
  end
  if chest.type ~= "container" and chest.type ~= "logistic-container" then
    return nil, "not a chest: " .. chest.name
  end
  local roles = book()
  if role == nil then
    roles[chest.unit_number] = nil
    return nil
  end
  if not M.ROLES[role] then
    return nil, "unknown role: " .. tostring(role)
  end
  if not (item and prototypes.item[item]) then
    return nil, "unknown item: " .. tostring(item)
  end
  local at_err = place_error(role, at)
  if at_err then
    return nil, at_err
  end
  roles[chest.unit_number] = {
    entity = chest,
    role = role,
    item = item,
    at = at,
  }
  if GIVING[role] then
    M.rebar(item)
  end
  script.register_on_object_destroyed(chest)
  return roles[chest.unit_number]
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

-- The chest nearest to (x, y) within half a tile, or nil (the base map's).
local function nearest_chest(x, y)
  return base_map.nearest(game.surfaces[1], { x = x, y = y }, 0.5, CHEST_TYPES)
end

commands.add_command("fac_chest_role", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)%s+(%S+)%s*(%S*)%s*(%S*)$", cmd.parameter)
    local x, y, role = tonumber(args[1]), tonumber(args[2]), args[3]
    local item = args[4] ~= "" and args[4] or nil
    local at = args[5] ~= "" and args[5] or nil
    local chest = nearest_chest(x, y)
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

commands.add_command("fac_chests", nil, function(_cmd)
  u.safe_command(function()
    local out = {}
    for unit, r in pairs(book()) do
      if r.entity and r.entity.valid then
        upgrade(r)
        -- (slots: what the chest may hold under its bar -- a store barred to BUFFER_SLOTS
        -- holds 2 stacks, however many slots its kind has; store_bar)
        local inv = r.entity.get_inventory(defines.inventory.chest)
        out[#out + 1] = {
          x = r.entity.position.x,
          y = r.entity.position.y,
          role = r.role,
          kind = M.kind_of(r),
          item = r.item,
          at = r.at,
          name = r.entity.name,
          count = r.entity.get_item_count(r.item),
          slots = inv and inv.get_bar() - 1,
          stack = prototypes.item[r.item] and prototypes.item[r.item].stack_size,
        }
      else
        storage.chest_roles[unit] = nil
      end
    end
    -- (count too: an empty list encodes as {} -- review)
    u.json_response({ count = #out, chests = out })
  end)
end)

return M
