-- Setting a crafting machine's recipe: the one place for the task pool's set_recipe
-- step and the /fac_building_recipe command. The machine is the assembling machine
-- (assembler, chemical plant, refinery) nearest the target; the recipe must be known
-- and unlocked; what the machine held for its old recipe comes back to her inventory.
-- A switch whose returned items her inventory has no room for is refused, logged (the
-- caller tries again; factorio-ai game rules 11, 33: her surplus goes to its chests, never
-- onto the ground); a spill stays only for what still does not fit (logged).
-- Fluids are not returned.
local u = require("commands.init")
local inv_watch = require("commands.inventory_watch")

local M = {}

M.RADIUS = 1 -- how far from the target the machine may stand (its centre)

-- The assembling machine nearest pos within M.RADIUS (of `name` when given), or nil.
local function nearest_machine(c, pos, name)
  local filter = { position = pos, radius = M.RADIUS, force = c.entity.force }
  if name then
    filter.name = name
  end
  local target, best = nil, math.huge
  for _, e in pairs(c.entity.surface.find_entities_filtered(filter)) do
    if e.valid and e.type == "assembling-machine" then
      local d = u.distance(e.position, pos)
      if d < best then
        target, best = e, d
      end
    end
  end
  return target
end

-- Hand the removed items to her; spill the rest at the machine (logged).
local function return_items(c, machine, removed, tag)
  for _, it in pairs(removed or {}) do
    local got = c.entity.insert(it)
    if got > 0 then
      inv_watch.gained(c.entity)
    end
    if got < it.count then
      -- (no force: spilled items marked for deconstruction would call robots)
      c.entity.surface.spill_item_stack {
        position = machine.position,
        stack = { name = it.name, count = it.count - got, quality = it.quality },
        allow_belts = false,
        use_start_position_on_failure = true,
      }
      u.log_error(
        string.format(
          "set_recipe: %d %s from the %s spilled (her inventory full)",
          it.count - got,
          it.name,
          machine.name
        ),
        tag
      )
    end
  end
end

-- The free slots of `main` (her inventory) the machine's switch to another recipe needs
-- for what it gives back (its input and output inventories, and the ingredients of a craft
-- under way), per item and quality: what her part-filled stacks of it do not take, in whole
-- stacks (her stacks of an item counted as packed: never more room than she has).
local function slots_needed(machine, main)
  local counts = {}
  local function add(name, quality, count)
    local key = name .. "/" .. (quality or "normal")
    local e = counts[key] or { name = name, quality = quality or "normal", count = 0 }
    e.count = e.count + count
    counts[key] = e
  end
  for _, id in ipairs({ defines.inventory.crafter_input, defines.inventory.crafter_output }) do
    local inv = machine.get_inventory(id)
    if inv and inv.valid then
      for _, it in pairs(inv.get_contents()) do
        add(it.name, it.quality, it.count)
      end
    end
  end
  local now, quality = machine.get_recipe()
  if now and machine.is_crafting() then
    for _, ing in pairs(now.ingredients) do
      if ing.type == "item" then
        add(ing.name, quality and (type(quality) == "string" and quality or quality.name), ing.amount)
      end
    end
  end
  local n = 0
  for _, e in pairs(counts) do
    local stack = prototypes.item[e.name].stack_size
    local have = main.get_item_count({ name = e.name, quality = e.quality })
    local room = math.ceil(have / stack) * stack - have
    n = n + math.ceil(math.max(0, e.count - room) / stack)
  end
  return n
end

-- Whether her inventory lacks the room for what a switch to `recipe_name` gives back
-- (no check when the machine already has that recipe); logs the refusal.
-- @return string|nil the reason, nil when the switch may go on
local function no_room(c, machine, recipe_name, tag)
  local cur = machine.get_recipe()
  if not (cur and cur.name == recipe_name) then
    local main = c.entity.get_main_inventory()
    local need = main and slots_needed(machine, main) or math.huge
    local free = main and main.count_empty_stacks() or 0
    if need > free then
      local why = string.format(
        "set_recipe: the %s gives back what needs %d free slot(s), "
          .. "her inventory has %d -- not switched (no spill; tried "
          .. "again once she has room)",
        machine.name,
        need,
        free
      )
      u.log_error(why, tag)
      return why
    end
  end
  return nil
end

-- Set the recipe of the machine at pos.
-- @param c table companion record (c.entity her character)
-- @param pos table {x, y}
-- @param recipe_name string
-- @param entity_name string|nil only a machine of this name
-- @param tag string log tag of the caller
-- @return boolean ok, string|nil err
function M.set(c, pos, recipe_name, entity_name, tag)
  if type(recipe_name) ~= "string" then
    return false, "set_recipe: recipe missing"
  end
  local recipe = c.entity.force.recipes[recipe_name]
  if not recipe then
    return false, "set_recipe: unknown recipe " .. recipe_name
  end
  if not recipe.enabled then
    return false, "set_recipe: " .. recipe_name .. " not unlocked yet"
  end
  local machine = nearest_machine(c, pos, entity_name)
  if not machine then
    return false,
      "set_recipe: no " .. tostring(entity_name or "machine") .. " (an assembling machine) at the target"
  end
  local why = no_room(c, machine, recipe_name, tag)
  if why then
    return false, why
  end
  local ok, removed = pcall(machine.set_recipe, recipe_name)
  if not ok then
    u.log_error("set_recipe: " .. machine.name .. ".set_recipe failed: " .. tostring(removed), tag)
    return false, "set_recipe: the " .. machine.name .. " refused " .. recipe_name
  end
  return_items(c, machine, removed, tag)
  local now = machine.get_recipe()
  if not now or now.name ~= recipe_name then
    return false, "set_recipe: the " .. machine.name .. " did not take " .. recipe_name
  end
  return true, nil
end

return M
