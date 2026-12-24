-- Everything a companion carries goes with her or lands on the ground -- never destroyed.
-- Her body is replaced (respawn) or removed (kill, disappear): this module moves every one
-- of her inventories (main, guns, ammo, armor, trash), the cursor stack and the refund of
-- a cancelled hand-craft queue to the new body, or spills them at her position.
--
-- The hand-craft queue cannot be carried to another body: it is cancelled and the engine
-- returns the ingredients to her main inventory, which is carried like the rest. Her craft runs
-- end with it, booked for what was made (queues_craft.stop_craft).
local u = require("commands.init")
local Craft = require("commands.queues_craft")
local give_back = require("commands.give_back")
local inv_watch = require("commands.inventory_watch")

local M = {}

-- (name, defines.inventory) of every inventory a character body owns, in carry order
local KINDS = {
  { "main", defines.inventory.character_main },
  { "guns", defines.inventory.character_guns },
  { "ammo", defines.inventory.character_ammo },
  { "armor", defines.inventory.character_armor },
  { "trash", defines.inventory.character_trash },
}
local MAX_CANCELS = 64 -- the queue is cancelled one entry per round, bounded

local function inventories(entity)
  local list = {}
  for _, k in ipairs(KINDS) do
    local inv = entity.get_inventory(k[2])
    if inv and inv.valid then
      list[#list + 1] = { name = k[1], kind = k[2], inv = inv }
    end
  end
  return list
end

-- Cancels her whole hand-craft queue (the ingredients return to her inventory): her runs, then
-- whatever else is left in it.
local function cancel_crafting(entity, cid)
  Craft.stop_craft(cid)
  local cancelled = 0
  while entity.crafting_queue_size > 0 and cancelled < MAX_CANCELS do
    local queue = entity.crafting_queue
    local last = queue and queue[#queue]
    if not last then
      break
    end
    entity.cancel_crafting { index = last.index, count = last.count }
    cancelled = cancelled + 1
  end
  if entity.crafting_queue_size > 0 then
    u.log_error(
      string.format(
        "inventory_carry: companion %s's craft queue still holds %d " .. "entries after %d cancels",
        tostring(cid),
        entity.crafting_queue_size,
        cancelled
      ),
      "inventory_carry"
    )
  end
end

-- Takes everything she carries into a scratch inventory, slot for slot (a stack keeps its
-- ammo, durability and equipment grid), so the old body may be destroyed.
-- @param entity LuaEntity her character body (still valid)
-- @return table a hold for release() / spill_hold(); must be given to one of them
function M.hold(entity, cid)
  cancel_crafting(entity, cid)
  local invs, layout, total = inventories(entity), {}, 0
  for _, k in ipairs(invs) do
    k.offset = total
    layout[#layout + 1] = { kind = k.kind, offset = total, size = #k.inv }
    total = total + #k.inv
  end
  local scratch = game.create_inventory(total + 1)
  local held = {
    scratch = scratch,
    layout = layout,
    cursor_slot = total + 1,
    kept = 0,
  }
  for _, k in ipairs(invs) do
    for i = 1, #k.inv do
      if k.inv[i].valid_for_read then
        if scratch[k.offset + i].set_stack(k.inv[i]) then
          held.kept = held.kept + 1
        else
          u.log_error(
            string.format(
              "inventory_carry: %s slot %d of companion %s did not " .. "go into the hold",
              k.name,
              i,
              tostring(cid)
            ),
            "inventory_carry"
          )
        end
      end
    end
  end
  local cursor = entity.cursor_stack
  if cursor and cursor.valid and cursor.valid_for_read then
    if scratch[held.cursor_slot].set_stack(cursor) then
      held.kept = held.kept + 1
    else
      u.log_error(
        "inventory_carry: the cursor stack of companion " .. tostring(cid) .. " did not go into the hold",
        "inventory_carry"
      )
    end
  end
  return held
end

-- Puts `stack` into her main inventory; what does not fit goes on the ground at her feet.
-- @param stack LuaItemStack the held stack
-- @param entity LuaEntity her new body
-- @return boolean true when all of it went into the main inventory
local function put_anywhere(stack, entity)
  local count = stack.count
  return give_back.give(entity, stack, entity.position, "inventory_carry", true) >= count
end

-- Puts `src` into its own empty `slot`, else anywhere (put_anywhere).
-- @param slot LuaItemStack|nil its own slot in the new body
-- @param src LuaItemStack the held stack
-- @param entity LuaEntity her new body
-- @return boolean true when placed, false when (partly) spilled
local function place(slot, src, entity)
  if slot and not slot.valid_for_read and slot.set_stack(src) then
    return true
  end
  return put_anywhere(src, entity)
end

-- Puts one held inventory (layout entry `l`) into the new body.
-- @return number, number stacks placed, stacks spilled
local function release_inventory(held, l, entity)
  local placed, spilled = 0, 0
  local dst = entity.get_inventory(l.kind)
  for i = 1, l.size do
    local src = held.scratch[l.offset + i]
    if src.valid_for_read then
      local slot = dst and dst.valid and i <= #dst and dst[i] or nil
      if place(slot, src, entity) then
        placed = placed + 1
      else
        spilled = spilled + 1
      end
    end
  end
  return placed, spilled
end

-- Puts the hold into the new body: each stack to its own slot, else into the main
-- inventory, what fits nowhere on the ground at her feet. The hold ends, and her slots are
-- reported when tight (give_back's own report does not know the new body as hers yet).
-- @return table {placed = stacks, spilled = stacks}
function M.release(held, entity, cid)
  local placed, spilled = 0, 0
  for _, l in ipairs(held.layout) do
    local p, s = release_inventory(held, l, entity)
    placed, spilled = placed + p, spilled + s
  end
  local cur = held.scratch[held.cursor_slot]
  if cur.valid_for_read then
    local hand = entity.cursor_stack
    if place(hand and hand.valid and hand or nil, cur, entity) then
      placed = placed + 1
    else
      spilled = spilled + 1
    end
  end
  held.scratch.destroy()
  local main = entity.get_main_inventory()
  if main then
    inv_watch.report(cid, main)
  end
  if spilled > 0 then
    u.log_error(
      string.format(
        "inventory_carry: companion %s's new body had no room for %d " .. "stack(s): spilled at her feet",
        tostring(cid),
        spilled
      ),
      "inventory_carry"
    )
  end
  return { placed = placed, spilled = spilled }
end

-- Puts the hold on the ground at `position` (no new body came). The hold ends.
-- @return number stacks spilled
function M.spill_hold(held, surface, position)
  local n = held.kept
  surface.spill_inventory {
    position = position,
    inventory = held.scratch,
    enable_looted = true,
    allow_belts = false,
    use_start_position_on_failure = true,
  }
  held.scratch.destroy()
  return n
end

-- Everything she carries onto the ground at her position (kill, disappear): the craft
-- queue is cancelled first, then every inventory and the cursor stack are spilled.
-- @return table list of {name=, count=} of what was spilled (summed per item name)
function M.spill_all(entity, cid)
  cancel_crafting(entity, cid)
  local surface, pos = entity.surface, entity.position
  local totals, order = {}, {}
  local function count(inv_or_stack)
    for _, item in pairs(inv_or_stack.get_contents()) do
      if not totals[item.name] then
        order[#order + 1] = item.name
        totals[item.name] = 0
      end
      totals[item.name] = totals[item.name] + item.count
    end
  end
  for _, k in ipairs(inventories(entity)) do
    if not k.inv.is_empty() then
      count(k.inv)
      surface.spill_inventory {
        position = pos,
        inventory = k.inv,
        enable_looted = true,
        allow_belts = false,
        use_start_position_on_failure = true,
      }
      k.inv.clear()
    end
  end
  local cursor = entity.cursor_stack
  if cursor and cursor.valid and cursor.valid_for_read then
    if not totals[cursor.name] then
      order[#order + 1] = cursor.name
      totals[cursor.name] = 0
    end
    totals[cursor.name] = totals[cursor.name] + cursor.count
    surface.spill_item_stack {
      position = pos,
      stack = cursor,
      enable_looted = true,
      allow_belts = false,
      use_start_position_on_failure = true,
    }
    cursor.clear()
  end
  local spilled = {}
  for _, name in ipairs(order) do
    spilled[#spilled + 1] = { name = name, count = totals[name] }
  end
  return spilled
end

return M
