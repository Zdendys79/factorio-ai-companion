-- A companion's upkeep state for the /fac_upkeep reply (commands/task.lua): the fuel
-- upkeep's (commands/upkeep.lua) open tasks, the burners she had no free coal for, the
-- coal fetch, the feed upkeep and the stock upkeep.
local upkeep = require("commands.upkeep")
local Fetch = require("commands.upkeep_fetch")
local Stores = require("commands.supply_stores")
local Feed = require("commands.upkeep_feed")
local Stock = require("commands.upkeep_stock")
local Hand = require("commands.upkeep_hand")
local Policy = require("commands.hand_craft_policy")
local SideFeed = require("commands.upkeep_side_feed")
local Carry = require("commands.upkeep_carry")

local M = {}

-- Her open fuel-upkeep tasks: [{key, task_id, status, priority, fills, at}].
local function open_tasks(up, cid)
  local tasks = {}
  for key, task_id in pairs((up.tasks and up.tasks[cid]) or {}) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" then
      -- fills: what the task fills -- the burner's slot ("fuel") or a fuel chest
      -- ("insert"), at "x,y"
      local s = t.steps and t.steps[1]
      tasks[#tasks + 1] = {
        key = key,
        task_id = task_id,
        status = t.status,
        priority = t.priority,
        fills = s and s.type,
        at = s and string.format("%.1f,%.1f", s.x, s.y),
      }
    end
  end
  return tasks
end

-- The keys of the burners she had no free coal for within `recent` ticks.
local function short_keys(logs, cid, recent)
  local short = {}
  for key, tick in pairs((logs.short and logs.short[cid]) or {}) do
    if game.tick - tick < recent then
      short[#short + 1] = key
    end
  end
  return short
end

-- Her force, or the player force while she has no valid entity.
local function force_of(cid)
  local comp = storage.companions and storage.companions[cid]
  return comp and comp.entity and comp.entity.valid and comp.entity.force or game.forces["player"]
end

-- The state: enabled, its open fuel-upkeep tasks, short (burners she had no free coal
-- for lately), blocked_by_coal_wait, fetch, feed and stock.
function M.status(cid)
  local up = storage.upkeep or {}
  local recent = upkeep.SHORT_LOG_TICKS
  local out = { enabled = (up.enabled and up.enabled[cid]) or false }
  out.tasks = open_tasks(up, cid)
  local logs = up.logs or {}
  out.short = short_keys(logs, cid, recent)
  -- another task waited for coal lately (no new upkeep task then)
  local blocked = logs.blocked and logs.blocked[cid] and logs.blocked[cid].coal
  out.blocked_by_coal_wait = blocked ~= nil and game.tick - blocked < recent
  -- getting the coal she lacks: {task_id, priority, how = "take" / "ensure_item"}
  out.fetch = Fetch.status(cid)
  -- a material she is short of (Zdendys 2026-11-09): {item, short, tick} -- no store of
  -- it while a drill of it with a chest works, so no hand mining -- or {item, short,
  -- tick, mining = true} -- mined by hand lately, no such drill; or nil. Python plans
  -- more drills with chests
  out.supply_short = Fetch.supply_short(cid)
  -- a build's raw material short (commands/supply_stores.lua): {[item] = {short, tick,
  -- mining = true when she mined it by hand for want of a drill with a chest}}
  out.build_short = Stores.shorts(cid)
  -- feeding: {tasks, hand_fed (rule 6: what she feeds by hand, each with the tick of its
  -- last feed), unknown (furnaces whose input it cannot tell), held_off (after
  -- failures)} -- commands/upkeep_feed.lua
  out.feed = Feed.status(cid)
  -- the burners / fuel chests it served by hand lately (0.16.189, Decided 8):
  -- [{at, fills, item, tick, supply = "broken" | "none"}] -- commands/upkeep_hand.lua
  out.hand_fuel = Hand.status(cid)
  -- keeping her stock: [{item, task_id, priority, at}] -- commands/upkeep_stock.lua
  out.stock = Stock.status(cid)
  -- her hand crafting after automation (commands/hand_craft_policy.lua): {limited,
  -- exempt_all, short = {[item] = {pieces, tick}} -- made by hand as no store held it,
  -- its production short or missing --, far = the same for pieces whose store lay far}
  local force = force_of(cid)
  out.hand_policy = Policy.status(force)
  -- why the mall's side-feed chests wait (commands/upkeep_side_feed.lua): {[item] = why}
  out.side_feed = SideFeed.status(cid)
  -- what she carries beyond her plates (commands/upkeep_carry.lua): {item, task_id, held_off}
  out.carry = Carry.status(cid)
  return out
end

return M
