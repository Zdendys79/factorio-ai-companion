-- The item commands (/fac_item_*): her hand crafts and their count, the recipes, her pick from the ground.
local u = require("commands.init")
local command_args = require("commands.command_args")
local queues = require("commands.queues")
local inv_watch = require("commands.inventory_watch")
local fetch = require("commands.task_pool_fetch")
local Policy = require("commands.hand_craft_policy")
local Fit = require("commands.recipe_fit")
local ground_pick = require("commands.ground_pick")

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

-- fac_item_craft <cid> <item> [count]: `count` craft actions of `item` at once
-- (one run in her crafting queue, queues_craft), as the hand-craft rule rules it
-- (commands/hand_craft_policy.lua): for a product whose production stands or is built first what
-- the places within her reach hold of it is taken first and only the rest is crafted -- the rest
-- of one whose production stands booked for Python as its production's shortfall. Replies {id,
-- crafted (the crafts begun), taken, item} or {id, error[, missing][, taken]} ("No room": her
-- inventory has no room for the item -- no craft is begun).
commands.add_command("fac_item_craft", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s+(%S+)%s*(%d*)$")
    if not id then
      return
    end
    local item, count = args[2], tonumber(args[3]) or 1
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
    local why = Policy.reason(item)
    local yield = Fit.yield_of(recipe, item)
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
    local run = queues.start_craft(id, item, count)
    if run.error then
      u.json_response({ id = id, error = run.error, taken = taken })
      return
    end
    Policy.note(item, run.target * yield, why)
    u.json_response({ id = id, crafted = run.target, taken = taken, item = item })
  end)
end)

-- fac_item_hand_crafts <cid>: her hand crafts so far per recipe (hand_crafts.note) --
-- {id, crafts = {[recipe] = n}, total}. Read-only.
commands.add_command("fac_item_hand_crafts", nil, function(cmd)
  u.safe_command(function()
    local id = command_args.companion_args(cmd, "^(%S+)$")
    if not id then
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

-- fac_item_pick <cid> [item] [radius]: what lies on the ground (every `item`, or anything) within
-- `radius` tiles of her (default 5) goes into her main inventory as far as it fits -- never from
-- beyond her own reach, however wide the radius asked for. Replies {id, picked = {{name, count}}}.
commands.add_command("fac_item_pick", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s*(%S*)%s*(%d*)$")
    if not id then
      return
    end
    local filter = args[2] ~= "" and args[2] or nil
    local radius = math.min(tonumber(args[3]) or 5, command_args.reach(c.entity))
    local items = c.entity.surface.find_entities_filtered({
      type = "item-entity",
      position = c.entity.position,
      radius = radius,
    })
    local inv = c.entity.get_main_inventory()
    local picked = {}
    for _, item in ipairs(items) do
      if item.valid and (not filter or item.stack.name == filter) then
        local name = item.stack.name
        local moved = ground_pick.take(inv, item)
        if moved > 0 then
          picked[#picked + 1] = { name = name, count = moved }
        end
      end
    end
    if #picked > 0 then
      inv_watch.gained(c.entity)
    end
    u.json_response({ id = id, picked = picked })
  end)
end)

commands.add_command("fac_item_recipes", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s*(%S*)$")
    if not id then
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
    local id, _, args = command_args.companion_args(cmd, "^(%S+)%s+(%S+)%s*(%d*)$")
    if not id then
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
    local id = command_args.companion_args(cmd, "^(%S+)$")
    if not id then
      return
    end
    local status = queues.get_craft_status(id)
    -- (the id as the second argument attaches her queues status to the reply: init.lua)
    u.json_response({ id = id, status = status }, id)
  end)
end)

commands.add_command("fac_item_craft_stop", nil, function(cmd)
  u.safe_command(function()
    local id = command_args.companion_args(cmd, "^(%S+)$")
    if not id then
      return
    end
    local result = queues.stop_craft(id)
    u.json_response({ id = id, stopped = result.stopped, crafted = result.crafted or 0 })
  end)
end)
