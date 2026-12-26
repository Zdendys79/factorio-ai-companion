-- Items handed to a companion, and the rest she has no room for laid on the ground.
--
-- Why: whatever comes back to her (an old recipe's items, a module, a piece whose settings
-- failed, her own things after a new body) is never lost and never made worse: a stack keeps
-- its quality, and a real LuaItemStack its ammo, durability and equipment grid, because the
-- stack itself is inserted and spilled, never one rebuilt from its name and count.
-- What:
-- - give(entity, stack, position, tag, looted): the stack into her main inventory, the rest
--   spilled at the caller's position, off the belts, with one log line;
-- - take_back(placed, char, why): a piece just placed that cannot stay, back into her hands.
local u = require("commands.init")

local M = {}

-- How many items the spilled entities `lying` hold.
local function count_of(lying)
  local count = 0
  for _, item in pairs(lying) do
    count = count + item.stack.count
  end
  return count
end

-- Hand `stack` to her. The returned number alone tells what she got: `stack` is not used up
-- (all of it taken, its count stays as it was; only a spill lowers it to the rest), so a
-- caller who passes a live slot empties the slot itself.
-- @param entity LuaEntity her character body
-- @param stack LuaItemStack|table a held stack, or {name=, count=, quality=}
-- @param position table where the rest is spilled
-- @param tag string log tag of the caller
-- @param looted boolean|nil whether a player walking over the spilled items picks them up
-- @return number how many she got
function M.give(entity, stack, position, tag, looted)
  local main = entity.get_main_inventory()
  local count = stack.count
  local got = main and main.insert(stack) or 0
  if got >= count then
    return got
  end
  local rest, name = count - got, stack.name
  stack.count = rest
  -- (no force: spilled items marked for deconstruction would call robots)
  local lying = entity.surface.spill_item_stack {
    position = position,
    stack = stack,
    enable_looted = looted,
    allow_belts = false,
    use_start_position_on_failure = true,
  }
  local text = "%d %s spilled at (%.1f,%.1f): her inventory is full"
  u.log_error(string.format(text, rest, name, position.x, position.y), tag)
  local lost = rest - count_of(lying)
  if lost > 0 then
    text = "%d %s of the %d spilled at (%.1f,%.1f) lie nowhere: lost"
    u.log_error(string.format(text, lost, name, rest, position.x, position.y), tag)
  end
  return got
end

-- Take the piece `placed` down again and hand its item to her (spilled at its place when she
-- has no room), logged with the reason `why`.
function M.take_back(placed, char, why)
  local item = { name = placed.name, count = 1, quality = placed.quality.name }
  local at = { x = placed.position.x, y = placed.position.y }
  placed.destroy()
  local back = M.give(char, item, at, "build_queue")
  u.log_error("build queue: " .. why .. " -- taken back (item returned: " .. back .. ")", "build_queue")
end

return M
