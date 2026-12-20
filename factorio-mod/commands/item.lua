-- AI Companion v0.9.0 - Item commands
local u = require("commands.init")
local HandCrafts = require("commands.hand_crafts")
local queues = require("commands.queues")
local inv_watch = require("commands.inventory_watch")
local fetch = require("commands.task_pool_fetch")
local Policy = require("commands.hand_craft_policy")

-- Why a hand craft of `item` is booked (hand_craft_policy.lua's reason; "far" / "far-part"
-- when Python crafts a few pieces on the spot as their store lay far), or nil.
local function craft_reason(item, under)
  local why = Policy.reason(item)
  if why == nil and (under == "far" or under == "far-part") then
    why = under
  end
  return why
end

-- How many `item` one craft of `recipe` yields (1 when the recipe does not name it).
local function recipe_yield(recipe, item)
  for _, p in ipairs(recipe.products) do
    if p.name == item then
      return p.amount or 1
    end
  end
  return 1
end

-- The ingredients `entity`'s main inventory lacks for `count` crafts of `recipe`:
-- a list of {name, have, need}.
local function missing_ingredients(entity, recipe, count)
  local missing = {}
  local inv = entity.get_inventory(defines.inventory.character_main)
  for _, ing in ipairs(recipe.ingredients) do
    local have, need = inv.get_item_count(ing.name), ing.amount * count
    if have < need then
      missing[#missing + 1] = { name = ing.name, have = have, need = need }
    end
  end
  return missing
end

-- fac_item_craft <cid> <item> [count] [under]: `count` craft actions of `item` at once
-- (begin_crafting), as the hand-craft rule rules it (commands/hand_craft_policy.lua): for a
-- product whose production stands or is built first what the places within her reach hold of
-- it is taken first and only the rest is crafted -- the rest of one whose production stands
-- booked for Python as its production's shortfall (`under`: the root item of
-- the craft chain, only carried; or "far" / "far-part": a few pieces crafted as their store lay
-- far, and their ingredients). Replies {id, crafted, taken, item} or {id, error[, missing][,
-- taken]} ("No room": her inventory has no room for the item -- no craft is begun).
commands.add_command("fac_item_craft", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s*(%d*)%s*([%w%-_]*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local item, count = args[2], tonumber(args[3]) or 1
    local under = args[4] ~= "" and args[4] or nil
    if under and args[3] == "" then
      u.json_response({ id = id, error = "usage: /fac_item_craft <cid> <item> [count] [under]" })
      return
    end
    local force = c.entity.force
    local recipe = force.recipes[item]
    if not recipe then
      u.json_response({ id = id, error = "Recipe not found" })
      return
    end
    if not recipe.enabled then
      u.json_response({ id = id, error = "Not unlocked" })
      return
    end
    -- (under "far" / "far-part": Python crafts a few pieces on the spot as their store lay
    -- far -- booked far, its ingredients nowhere)
    local why = craft_reason(item, under)
    local yield = recipe_yield(recipe, item)
    local taken = 0
    if why ~= "free" then
      taken = fetch.take_near(c, item, count * yield)
      count = math.ceil(math.max(0, count * yield - taken) / yield)
      if count == 0 then
        u.json_response({ id = id, crafted = 0, taken = taken, item = item })
        return
      end
      if why == "waits" then -- (from the places only: no hand craft of it now)
        u.json_response({ id = id, error = Policy.refusal(item), taken = taken })
        return
      end
    end
    -- (no room left for the item in her inventory -- none at all, or filled by the take: a
    -- hand craft stands still while its result does not fit, so none is begun)
    local room = c.entity.get_main_inventory().get_insertable_count(item)
    if room <= 0 then
      u.json_response({ id = id, error = "No room", taken = taken })
      return
    end
    count = math.min(count, math.max(1, math.floor(room / yield)))
    if c.entity.get_craftable_count(recipe) < count then
      local missing = missing_ingredients(c.entity, recipe, count)
      u.json_response({ id = id, error = "Missing", missing = missing, taken = taken })
      return
    end
    local crafted = c.entity.begin_crafting({ recipe = item, count = count })
    -- headless: the companion's craft does not fire craft-item research triggers ->
    -- compensate (e.g. crafting a lab unlocks the automation-science-pack recipe).
    HandCrafts.fire_triggers(force, item, crafted)
    HandCrafts.note(id, item, crafted)
    Policy.note(item, crafted * yield, why)
    u.json_response({ id = id, crafted = crafted, taken = taken, item = item })
  end)
end)

-- fac_item_hand_crafts <cid>: her hand crafts so far per recipe (hand_crafts.note) --
-- {id, crafts = {[recipe] = n}, total}. Read-only.
commands.add_command("fac_item_hand_crafts", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)$", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local book = storage.hand_crafts and storage.hand_crafts[id] or {}
    local total = 0
    for _, n in pairs(book) do
      total = total + n
    end
    u.json_response({ id = id, crafts = book, total = total })
  end)
end)

commands.add_command("fac_item_pick", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s*(%S*)%s*(%d*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local filter = args[2] ~= "" and args[2] or nil
    local radius = tonumber(args[3]) or 5
    local items = c.entity.surface.find_entities_filtered({
      type = "item-entity",
      position = c.entity.position,
      radius = radius,
    })
    local picked = {}
    for _, item in ipairs(items) do
      if item.valid and (not filter or item.stack.name == filter) then
        local ins = c.entity.insert(item.stack)
        if ins > 0 then
          picked[#picked + 1] = { name = item.stack.name, count = ins }
          if ins >= item.stack.count then
            item.destroy()
          else
            item.stack.count = item.stack.count - ins
          end
        end
      end
      inv_watch.gained(c.entity)
    end
    u.json_response({ id = id, picked = picked })
  end)
end)

commands.add_command("fac_item_recipes", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s*(%S*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local filter = args[2]
    local result = {}
    for name, recipe in pairs(c.entity.force.recipes) do
      if recipe.enabled then
        local inc = true
        if filter == "active" then
          inc = c.entity.get_craftable_count(recipe) >= 1
        elseif filter and filter ~= "" then
          inc = name:find(filter, 1, true)
        end
        if inc then
          local ings = {}
          for _, ing in ipairs(recipe.ingredients) do
            ings[#ings + 1] = { name = ing.name, amount = ing.amount }
          end
          result[#result + 1] =
            { name = name, ingredients = ings, can_craft = c.entity.get_craftable_count(recipe) >= 1 }
        end
      end
    end
    if #result > 50 then
      local t = {}
      for i = 1, 50 do
        t[i] = result[i]
      end
      result = t
    end
    u.json_response({ id = id, recipes = result, count = #result })
  end)
end)

-- fac_item_craft_start <cid> <recipe> [count]: tick-based crafting (the MCP tool item_craft_start),
-- only of a product the hand-craft rule leaves free -- it takes nothing from the stores, so a
-- product whose production stands or is built first is refused (P3; /fac_item_craft takes its
-- stores first).
commands.add_command("fac_item_craft_start", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s*(%d*)$", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local recipe = args[2]
    local count = tonumber(args[3]) or 1
    if Policy.reason(recipe) ~= "free" then
      u.json_response({ id = id, error = Policy.refusal(recipe) })
      return
    end
    local result = queues.start_craft(id, recipe, count)
    result.id = id
    u.json_response(result)
  end)
end)

commands.add_command("fac_item_craft_status", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)$", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local status = queues.get_craft_status(id)
    -- id passed as 2nd arg (2026-07-05): free queue-status attachment, see init.lua.
    u.json_response({ id = id, status = status }, id)
  end)
end)

commands.add_command("fac_item_craft_stop", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)$", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local result = queues.stop_craft(id)
    u.json_response({ id = id, stopped = result.stopped, crafted = result.crafted or 0 })
  end)
end)
