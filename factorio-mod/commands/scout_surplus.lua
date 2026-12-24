-- The scout's put-away of what she gathers on her way (factorio-ai docs/game_principles.md P8: the
-- scout may leave what she gathers on her rounds and does not need in a chest on her way, never
-- within 8 tiles of a rail grid line; P4: the put-away is the mod's).
--
-- Why: her walk fells the trees and mines the rocks in her way; with her slots full they never come
-- down. Her stores lie far behind her, so the base's put-away (upkeep_surplus.lua) would walk her
-- home from her spiral for every load.
-- What: under FREE_MIN empty slots a load of her YIELD goes into a wooden chest of her own beside her,
-- made from the wood she carries, her spiral standing while it is made (holds):
-- - its place is an emergency chest's (upkeep_emergency.spot_beside: no ore, no kept ground, no
--   danger) and off the grid lines' ground; on that ground she walks on and is looked at again. It may
--   stand outside the build area (build_area.scouts_chest). It has no role: a chest with one draws the
--   base's helpers far out (surplus_target, item_sources by role);
-- - at the base (arms_ready.at_base: a chest she left makes none) a chest within Target.RADIUS that
--   takes the item by role comes first; any other, however far, only when no chest of her own is
--   possible: nothing to make it of, or two tries in a row that found no place or failed
--   (after the first she walks on: another place may take it);
-- - neither possible: logged and tried again by the back-off of her upkeep's parts (upkeep_part.RULE),
--   her spiral on meanwhile.
-- Only a companion her upkeep keeps the arms of alone is served here (upkeep.lua scan_kept): a scout
-- standing in for the base's upkeep, or building for it, has the base's put-away, and what stood open
-- here is dropped (stop_others).
-- - scan(cid, c, log_once): one look at her;
-- - holds(cid): whether her spiral stands for her chest being made (scout_spiral.lua): a bounded hold
--   "surplus:<cid>" (bounded_hold.lua);
-- - stop_others(serves, acting_of): the tasks, holds and back-offs of every companion serves(cid)
--   denies dropped.
-- storage.upkeep.scout_surplus = {tasks = {[cid] = task_id}, crafting = {[cid] = true},
--   backoff = {[cid] = {[CHEST_KEY | NOWHERE_KEY | "x,y|item"] = entry}}}
local ledger = require("commands.task_pool_ledger")
local arms_ready = require("commands.arms_ready")
local bounded_hold = require("commands.bounded_hold")
local combat_loop = require("commands.combat_loop")
local task_book = require("commands.task_book")
local walks = require("commands.walk")
local Craft = require("commands.queues_craft")
local Policy = require("commands.hand_craft_policy")
local BackOff = require("commands.back_off")
local Emergency = require("commands.upkeep_emergency")
local Free = require("commands.free_stock")
local Part = require("commands.upkeep_part")
local Target = require("commands.surplus_target")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.FREE_MIN = 6 -- empty slots below which she puts her yield away
M.YIELD = { "wood", "stone", "coal" } -- what her clearing gathers (her tools stay)
M.WOOD_KEPT = 10 -- wood she keeps for her next chests
M.GRID = 250 -- tiles between two rail grid lines (factorio-ai src/rl/rail_grid.py)
M.GRID_KEEP_OFF = 8 -- tiles off such a line that are the rails' ground
M.CRAFT_BOUND_TICKS = 3600 -- her chest is made within this, or it is given up
M.PRIORITY = 1 -- of her put-away's task (her arms' top-ups rank above it)
M.LOG_BOOKS = { scout_full = 18000 }
local CHEST_KEY = "chest" -- the back-off of a chest of her own
local NOWHERE_KEY = "nowhere" -- the back-off once nothing takes her yield

local function record()
  return Part.record("scout_surplus", { "tasks", "crafting", "backoff" })
end

local function hold_key(cid)
  return "surplus:" .. cid
end

local function stack_of(item)
  return prototypes.item[item].stack_size
end

local function end_crafting(cid)
  record().crafting[cid] = nil
  bounded_hold.clear(hold_key(cid))
end

function M.holds(cid)
  local book = storage.upkeep and storage.upkeep.scout_surplus
  if not (book and book.crafting[cid]) then
    return false
  end
  return bounded_hold.wait(hold_key(cid), {
    state = "surplus",
    why = "her slots are full, the chest for her yield is being made",
    bound = M.CRAFT_BOUND_TICKS,
    fault = { what = "the scout's chest being made", after = "her spiral goes on" },
  }) == "held"
end

-- What the task `t` of hers was for, as a back-off key: her own chest, or the chest at "x,y|item".
local function key_of(t)
  local step = t.steps[1]
  if step.type == "place" then
    return CHEST_KEY
  end
  return pos_key(step) .. "|" .. step.item
end

-- The put-away `key` held off in `off` for `why` (`cause`: its task's), logged.
local function hold_off(cid, c, off, key, why, cause)
  local ticks = Part.hold_off(off, key, cause, c.entity)
  log(string.format("[ai-companion] scout surplus: #%d's put-away (%s) failed: %s -- held off %d ticks",
    cid, key, tostring(why), ticks))
end

-- What came of her put-away's task `t`, logged; a failed one holds its chest off (`off`).
local function note_end(cid, c, off, t)
  local key = key_of(t)
  if t.status == "done" then
    off[key] = nil
    log(string.format("[ai-companion] scout surplus: #%d's yield is put away (%s)", cid, key))
  elseif t.status == "failed" then
    hold_off(cid, c, off, key, t.error, t.cause)
  end
end

-- Her yield that may go, most first: {item, count}, her chests' wood kept back.
local function loads_of(cid, c)
  local loads = {}
  for _, item in ipairs(M.YIELD) do
    local kept = item == "wood" and M.WOOD_KEPT or 0
    local count = Free.free(cid, c, item, { hold = "all" }) - kept
    if count > 0 then
      loads[#loads + 1] = { item = item, count = count }
    end
  end
  table.sort(loads, function(a, b)
    return a.count > b.count
  end)
  return loads
end

-- Whether putting `loads` away is worth a chest: a whole stack of one of them, or -- with no slot
-- free -- at least one slot emptied by it.
local function worth_it(inv, loads)
  local none_free = inv.count_empty_stacks() == 0
  for _, load in ipairs(loads) do
    local stack, held = stack_of(load.item), inv.get_item_count(load.item)
    local empties = math.ceil(held / stack) > math.ceil((held - load.count) / stack)
    if load.count >= stack or (none_free and empties) then
      return true
    end
  end
  return false
end

-- How many chests one craft makes: one with a slot free; with none as many as take a whole slot of
-- wood -- else the chest made has nowhere to go --; nil when her wood does not empty one.
local function chests_to_craft(inv)
  if inv.count_empty_stacks() > 0 then
    return 1
  end
  local held, stack = inv.get_item_count("wood"), stack_of("wood")
  local wood_each = prototypes.recipe[Emergency.CHEST].ingredients[1].amount
  local slot = held % stack
  local chests = math.ceil((slot == 0 and stack or slot) / wood_each)
  return held > 0 and chests * wood_each <= held and chests or nil
end

-- Her chest begun from the wood she carries; whether it was.
local function craft_chest(cid, inv)
  local count = chests_to_craft(inv)
  local run = count and Craft.start_craft(cid, Emergency.CHEST, count)
    or { error = "her wood empties no slot for it" }
  if run.error then
    log(string.format("[ai-companion] scout surplus: #%d makes no chest: %s", cid, run.error))
    return false
  end
  Policy.note(Emergency.CHEST, run.target, "far") -- (her stores lie far: no production's shortfall)
  record().crafting[cid] = true
  return M.holds(cid)
end

-- Whether her chest is still being made; one that left her crafting queue without coming, or past the
-- hold's bound, holds her own chest off (`off`).
local function is_crafting(cid, c, off, held)
  if not record().crafting[cid] then
    return false
  end
  if held == 0 and Craft.queued_of(c, Emergency.CHEST) > 0 and M.holds(cid) then
    return true
  end
  end_crafting(cid)
  if held == 0 then
    hold_off(cid, c, off, CHEST_KEY, "it was not made")
  end
  return false
end

-- Whether (x, y) lies on a rail grid line's ground.
local function on_grid_line(x, y)
  for _, v in ipairs { x, y } do
    local past = v % M.GRID
    if math.min(past, M.GRID - past) <= M.GRID_KEEP_OFF then
      return true
    end
  end
  return false
end

local function submit(cid, steps, what)
  local r = ledger.submit_task(cid, steps, "upkeep", M.PRIORITY)
  if not r.task_id then
    log(string.format("[ai-companion] scout surplus: #%d's task not submitted: %s", cid, tostring(r.error)))
    return false
  end
  record().tasks[cid] = r.task_id
  log(string.format("[ai-companion] scout surplus: #%d's slots are full -- %s", cid, what))
  return true
end

local function insert_step(name, at, item, count)
  return { type = "insert", x = at.x, y = at.y, entity = name, item = item, count = count }
end

-- Her own chest at `at` with as much of `loads` as it holds, as a task; whether it was submitted.
local function fill_own_chest(cid, at, loads)
  local steps = { { type = "place", entity = Emergency.CHEST, x = at.x, y = at.y, dir = 0 } }
  local slots, told = Emergency.CHEST_SLOTS, {}
  for _, load in ipairs(loads) do
    local count = math.min(load.count, slots * stack_of(load.item))
    if count > 0 then
      steps[#steps + 1] = insert_step(Emergency.CHEST, at, load.item, count)
      slots = slots - math.ceil(count / stack_of(load.item))
      told[#told + 1] = count .. " " .. load.item
    end
  end
  return submit(cid, steps, table.concat(told, ", ") .. " into a chest at " .. pos_key(at))
end

-- "walk on" after the first failure of a chest of her own, nil after more in a row.
local function after_failure(off)
  return off[CHEST_KEY].n < 2 and "walk on" or nil
end

-- Her own chest beside her: made, or set down and filled. "under way"; "walk on" where the grid
-- lines' ground leaves no place, or after one failure; nil: not possible now.
local function own_chest(cid, c, off, loads)
  if BackOff.held(off, CHEST_KEY) then
    return after_failure(off)
  end
  local at = Emergency.spot_beside(c, on_grid_line)
  if not at then
    local here = c.entity.position
    if on_grid_line(here.x, here.y) then
      return "walk on"
    end
    hold_off(cid, c, off, CHEST_KEY, "no place for it round her")
    return after_failure(off)
  end
  local inv = c.entity.get_main_inventory()
  local begun
  if inv.get_item_count(Emergency.CHEST) > 0 then
    begun = fill_own_chest(cid, at, loads)
  else
    begun = craft_chest(cid, inv)
  end
  return begun and "under way" or nil
end

-- The way to a chest that takes one of `loads` by role -- `store_of`, a search of surplus_target --, as
-- a task: "under way", or nil: none does.
local function to_a_store(cid, c, off, loads, store_of)
  for _, load in ipairs(loads) do
    local box = store_of(c, load.item, off)
    if box then
      local room = box.get_inventory(defines.inventory.chest).get_insertable_count(load.item)
      local count = math.min(load.count, room)
      local steps = { insert_step(box.name, box.position, load.item, count) }
      if submit(cid, steps, count .. " " .. load.item .. " into the chest at " .. pos_key(box.position)) then
        return "under way"
      end
    end
  end
  return nil
end

-- Her yield put away: at the base a store first, away from it her own chest (module header).
local function put_away(cid, c, off, loads)
  local begun = arms_ready.at_base(c.entity) and to_a_store(cid, c, off, loads, Target.store_for)
    or own_chest(cid, c, off, loads)
    or to_a_store(cid, c, off, loads, Target.store_anywhere)
  if not begun then
    hold_off(cid, c, off, NOWHERE_KEY, "no chest of her own is possible and no store takes her yield")
  end
end

-- Whether something else has her now: a task of the pool, a fight, a walk the controller sent her on.
local function is_taken(cid)
  local walk = walks.get(cid)
  return task_book.open_of(cid)() ~= nil or combat_loop.busy(cid) or (walk ~= nil and walk.controller ~= nil)
end

function M.scan(cid, c, log_once)
  local book = record()
  local off = Part.per(book.backoff, cid)
  Part.ended(book.tasks, cid, function(t)
    note_end(cid, c, off, t)
  end)
  local inv = c.entity.get_main_inventory()
  if is_crafting(cid, c, off, inv.get_item_count(Emergency.CHEST)) or is_taken(cid) then
    return
  end
  if inv.count_empty_stacks() >= M.FREE_MIN or BackOff.held(off, NOWHERE_KEY) then
    return
  end
  local loads = loads_of(cid, c)
  if worth_it(inv, loads) then
    put_away(cid, c, off, loads)
  elseif inv.count_empty_stacks() == 0 then
    log_once("scout_full", cid, "no yield", M.LOG_BOOKS.scout_full, "scout surplus: #" .. cid
      .. "'s slots are full and putting her wood, stone and coal away empties none")
  end
end

-- What stands open here for companion `cid` dropped; her task kept while she acts on it.
local function stop(cid, acting)
  local book = record()
  end_crafting(cid)
  book.backoff[cid] = nil
  Part.cancel_or_forget(book.tasks, cid, acting, "she scouts no more")
end

function M.stop_others(serves, acting_of)
  local book = record()
  for _, mine in pairs { book.tasks, book.crafting, book.backoff } do
    for cid in pairs(mine) do
      if not serves(cid) then
        stop(cid, acting_of(cid))
      end
    end
  end
end

return M
