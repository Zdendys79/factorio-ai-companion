-- AI Companion -- the task pool's "module_swap" step: a lower module in a machine's module
-- slots exchanged for a higher one she carries (factorio-ai P10: "Every drill carries
-- productivity modules as soon as they are made, upgraded with every module level").
-- Python decides when (a higher module in store or made) and which modules are lower;
-- the mod only exchanges, the mod walking there (the acting state, a hand step within her
-- reach). factorio-ai: CompanionAPI.swap_modules.
--
-- {type="module_swap", x=, y=, item=NAME, count=N, replace={NAME, ...}}: in the machine with
-- module slots nearest (x, y) (within SWAP_RADIUS), up to N slots holding a module named in
-- `replace` (a lower level) or `item` itself at a lower quality than the best `item` she holds
-- -- each exchanged for that best one: her piece taken out of her inventory first, the slot set
-- only once it came out, the old module then into her inventory (on the ground beside her if it
-- does not fit: nothing is lost). Uses what she holds FREE (ledger.free_count, as the fill
-- step). Result {swapped, item, quality, into, out = {NAME = count}}; none swapped fails the
-- step (the caller's steps are optional). The modules taken out are her surplus from the first
-- one (upkeep_surplus.KEEP_NONE_TYPES): her put-away brings them to a store.

local u = require("commands.init")
local ledger = require("commands.task_pool_ledger")
local targeting = require("commands.task_pool_targeting")

local M = {}

-- the target: the machine nearest the requested position within this radius
local SWAP_RADIUS = 3
-- the entity types that carry module slots (the target is searched among them only)
local MODULE_TYPES = { "mining-drill", "assembling-machine", "furnace", "lab", "beacon" }

-- The machine with a module inventory nearest `pos` within SWAP_RADIUS, and that inventory.
-- @return LuaEntity|nil, LuaInventory|nil
local function nearest_machine(c, pos)
  local best, best_inv, best_d = nil, nil, math.huge
  local found = c.entity.surface.find_entities_filtered {
    position = pos,
    radius = SWAP_RADIUS,
    type = MODULE_TYPES,
    force = c.entity.force,
  }
  for _, e in ipairs(found) do
    local inv = e.valid and e.get_module_inventory() or nil
    local d = inv and ((e.position.x - pos.x) ^ 2 + (e.position.y - pos.y) ^ 2) or math.huge
    if d < best_d then
      best, best_inv, best_d = e, inv, d
    end
  end
  return best, best_inv
end

-- A lookup set of the step's `replace` names (only real item names; none for an upgrade of
-- the item's quality alone), or nil when `replace` is no list.
local function lower_set(replace)
  if type(replace) ~= "table" then
    return nil
  end
  local set = {}
  for _, name in ipairs(replace) do
    if type(name) == "string" and prototypes.item[name] then
      set[name] = true
    end
  end
  return set
end

-- The quality of the best `item` she holds (LuaQualityPrototype), or nil when she holds none.
local function best_held_quality(inv, item)
  local best
  for i = 1, #inv do
    local stack = inv[i]
    if stack.valid_for_read and stack.name == item and (not best or stack.quality.level > best.level) then
      best = stack.quality
    end
  end
  return best
end

-- Whether the module in `stack` is to be exchanged for `item` of `quality`: a lower level named
-- in `lower`, or the item itself at a lower quality.
local function replaceable(stack, lower, item, quality)
  if not stack.valid_for_read then
    return false
  end
  return lower[stack.name] == true or (stack.name == item and stack.quality.level < quality.level)
end

-- One slot's exchange (the header): her `item` of `quality` out of `inv` first, then into the
-- slot, then the old module into her inventory (spilled beside her if it does not fit).
-- @return string|nil the old module's name when exchanged
local function swap_slot(c, inv, stack, item, quality)
  local old = { name = stack.name, count = 1, quality = stack.quality.name }
  local piece = { name = item, count = 1, quality = quality.name }
  local removed = inv.remove(piece)
  if removed ~= 1 then
    local text = string.format("module_swap: %d %s taken out of her inventory, 1 wanted", removed, item)
    u.log_error(text, "module_swap")
    return nil
  end
  if not stack.set_stack(piece) then
    inv.insert(piece)
    u.log_error("module_swap: the slot took no " .. item .. " -- its module kept", "module_swap")
    return nil
  end
  if inv.insert(old) < 1 then
    c.entity.surface.spill_item_stack {
      position = c.entity.position,
      stack = old,
      enable_looted = true,
      allow_belts = false,
      use_start_position_on_failure = true,
    }
    u.log_error("module_swap: no room for the " .. old.name .. " taken out -- spilled", "module_swap")
  end
  return old.name
end

-- Up to `most` replaceable slots of `modules` (replaceable) exchanged (swap_slot), the slots in
-- their order; stops at the first exchange that fails.
-- @return number swapped, table out (the modules taken out, by name)
local function swap_lower(c, inv, modules, want, most)
  local swapped, out = 0, {}
  for i = 1, #modules do
    if swapped >= most then
      break
    end
    local stack = modules[i]
    if replaceable(stack, want.lower, want.item, want.quality) then
      local name = swap_slot(c, inv, stack, want.item, want.quality)
      if not name then
        break
      end
      out[name] = (out[name] or 0) + 1
      swapped = swapped + 1
    end
  end
  return swapped, out
end

-- The step's run (the header): ok, err, result.
-- @return boolean ok, string|nil err, table|nil result
function M.run(c, t, step)
  local pos = targeting.step_target_pos(t, step)
  if not pos then
    return false, "module_swap: no target position resolved"
  end
  local item, lower = step.item, lower_set(step.replace)
  if type(item) ~= "string" or not prototypes.item[item] or not lower then
    return false, "module_swap: unknown item " .. tostring(item) .. " or no list of lower modules"
  end
  local inv = c.entity.get_main_inventory()
  local target, modules = nearest_machine(c, pos)
  if not (inv and target and modules) then
    return false,
      string.format("module_swap: no machine with module slots at (%.1f,%.1f)", pos.x, pos.y)
  end
  local quality = best_held_quality(inv, item)
  if not quality then
    return false, "module_swap: she holds no " .. item
  end
  local held = inv.get_item_count { name = item, quality = quality.name }
  local free = math.min(held, (ledger.givable_count(t, c, item, inv.get_item_count(item))))
  local most = math.min(math.floor(tonumber(step.count) or 1), free)
  local want = { lower = lower, item = item, quality = quality }
  local swapped, out = swap_lower(c, inv, modules, want, most)
  if swapped < 1 then
    return false,
      string.format("module_swap: no lower module exchanged in the %s (%d %s free)", target.name, free, item)
  end
  return true, nil, { swapped = swapped, item = item, quality = quality.name, into = target.name, out = out }
end

return M
