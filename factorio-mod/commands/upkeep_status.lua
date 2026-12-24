-- A companion's upkeep state for the /fac_upkeep reply (commands/task.lua): the fuel
-- upkeep's (commands/upkeep.lua) open tasks, the burners she had no free coal for, the
-- coal fetch, the feed upkeep and the stock upkeep.
local upkeep = require("commands.upkeep")
local Part = require("commands.upkeep_part")
local Fetch = require("commands.upkeep_fetch")
local Stores = require("commands.supply_stores")
local Feed = require("commands.upkeep_feed")
local Stock = require("commands.upkeep_stock")
local Hand = require("commands.upkeep_hand")
local Policy = require("commands.hand_craft_policy")
local SideFeed = require("commands.upkeep_side_feed")
local Carry = require("commands.upkeep_carry")
local Dark = require("commands.upkeep_dark_plant")
local SurplusAsk = require("commands.upkeep_surplus_ask")
local pos_key = require("commands.map_keys").pos_key

local M = {}

-- Her open fuel-upkeep tasks: [{key, task_id, status, priority, fills, at}].
local function open_tasks(up, cid)
  return Part.open_list(up.tasks and up.tasks[cid], function(t, key)
    -- fills: what the task's last step fills -- the burner's slot ("fuel") or a fuel chest
    -- ("insert"), at "x,y" (a dark base's wood is got by a step before it)
    local s = t.steps and t.steps[#t.steps]
    return { key = key, status = t.status, fills = s and s.type, at = s and pos_key(s) }
  end)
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

-- The state: enabled, arms_only, its open fuel-upkeep tasks, short (burners she had no free coal
-- for lately), blocked_by_coal_wait, fetch, feed and stock.
function M.status(cid)
  local up = storage.upkeep or {}
  local recent = upkeep.SHORT_LOG_TICKS
  local out = { enabled = (up.enabled and up.enabled[cid]) or false }
  -- (off but for her arms: upkeep.set_arms_only, the scout)
  out.arms_only = (up.arms_only and up.arms_only[cid]) or false
  out.tasks = open_tasks(up, cid)
  local logs = up.logs or {}
  out.short = short_keys(logs, cid, recent)
  -- another task waited for coal lately (no new upkeep task then)
  local blocked = logs.blocked and logs.blocked[cid] and logs.blocked[cid].coal
  out.blocked_by_coal_wait = blocked ~= nil and game.tick - blocked < recent
  -- getting the coal she lacks: {task_id, priority, how = "take" / "ensure_item"}
  out.fetch = Fetch.status(cid)
  -- every material she is short of, whichever part of hers reported it
  -- (commands/supply_stores.lua): {[item] = {short, tick, mining = true when she mined it by
  -- hand for want of a drill with a chest}} -- Python plans its production
  out.shortages = Stores.shorts(cid)
  -- feeding: {tasks, hand_fed (rule 6: what she feeds by hand, each with the tick of its
  -- last feed), unknown (furnaces whose input it cannot tell), held_off (after
  -- failures)} -- commands/upkeep_feed.lua
  out.feed = Feed.status(cid)
  -- the burners / fuel chests it served by hand lately (0.16.189, Decided 8):
  -- [{at, fills, item, tick, supply = "broken" | "none"}] -- commands/upkeep_hand.lua
  out.hand_fuel = Hand.status(cid)
  -- keeping her stock: [{item, task_id, priority, at}] -- commands/upkeep_stock.lua
  out.stock = Stock.status(cid)
  -- her hand crafting (commands/hand_craft_policy.lua): {rule = Python's verdicts,
  -- short = {[item] = {pieces, tick}} -- made by hand as no store held it, its production
  -- short or missing --, far = the same for pieces whose store lay far}
  out.hand_policy = Policy.status()
  -- why the mall's side-feed chests wait (commands/upkeep_side_feed.lua): {[item] = why}
  out.side_feed = SideFeed.status(cid)
  -- what she carries beyond her plates (commands/upkeep_carry.lua): {item, task_id, held_off}
  out.carry = Carry.status(cid)
  -- her base gone dark, started by hand (commands/upkeep_dark_plant.lua): {began, boilers, item}
  out.dark = Dark.status(cid)
  -- the items no store and no surplus chest takes now, every companion's
  -- (commands/upkeep_surplus_ask.lua): {[item] = count} -- Python decides where and when a chest
  -- of each is built
  out.no_chest = SurplusAsk.open()
  return out
end

return M
