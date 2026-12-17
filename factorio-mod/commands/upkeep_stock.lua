-- Her stock (factorio-ai docs/mod_upkeep_supply.md B; game rules 11 and 33 -- Zdendys:
-- keeping her inventory is purely Nyara's while she is not building). Stage 1: the
-- plates, taken from furnace outputs and from the STORE chests of the item (chest_roles),
-- or off a belt carrying them when that is nearer (a player's pick-up off a belt: the
-- "take_belt" step). Called by the upkeep's scan (commands/upkeep.lua) every SCAN_TICKS
-- for a companion with upkeep on.
--
-- For each item of STOCK_ITEMS: below half a stack in her inventory, a stock need --
-- p = log2(the shortfall to TARGET_SHARE of a stack); its sources are her force's
-- furnaces holding it in their output that no inserter picks from (an output an
-- inserter takes feeds a line, not her) and that the controller did not mark its own --
-- the nearest holding the whole shortfall, else the nearest holding MIN_TAKE (or the
-- whole shortfall, when it is less); one task: a "take_out" there, the shortfall at
-- most (never above TARGET_SHARE of a stack, never more than fits her inventory -- a
-- full one takes nothing), priority p kept up to date; none: logged. A task that
-- failed holds its source off FAIL_BACKOFF_TICKS for that item, doubled while it
-- repeats (at most x16), logged (review: an unreachable furnace was walked to again
-- every scan).
-- The gate (Zdendys: "when she is not building"): no stock task while a build /
-- relocate / dismantle task of hers is ready (its needs reserved -- a task Python
-- submitted ahead, waiting for its parts, is no building); an open one not being acted
-- on is cancelled when one becomes ready. At most MAX_TASKS stock tasks per companion.
local u = require("commands.init")
local base_map = require("commands.base_map")
local ledger = require("commands.task_pool_ledger")
local targeting = require("commands.task_pool_targeting")
local F = require("commands.upkeep_feeds")
local N = require("commands.upkeep_need")
local Regs = require("commands.upkeep_feed_regs")
local roles = require("commands.chest_roles")
local machine_steps = require("commands.task_pool_machine_steps")
local rail_parts = require("commands.rail_parts")

local M = {}

M.STOCK_ITEMS = { "iron-plate", "copper-plate", "steel-plate", "stone-brick" }
local STOCK_SET = {}
for _, item in ipairs(M.STOCK_ITEMS) do
  STOCK_SET[item] = true
end

-- Whether `item` is one of her stock items (upkeep_surplus leaves them to this band).
function M.is_stock_item(item)
  return STOCK_SET[item] == true
end
M.LOW_SHARE = N.STOCK_LOW_SHARE -- below this share of a stack: a need
M.TARGET_SHARE = N.STOCK_TARGET_SHARE -- what a stock task fills up to
M.MIN_TAKE = 10 -- a source holding less (unless the whole need) is no source
M.MAX_TASKS = 2
local NOSOURCE_LOG_TICKS = 18000
local FAIL_BACKOFF_TICKS = 3600
local BUILDING = { build = true, relocate = true, dismantle = true }
-- the recipe levels a ready build's part is followed down (a belt: its gears, their plates)
local PART_DEPTH = 3
-- a belt carrying the item is searched within this many tiles of her (the area of one
-- surface search per scan, not a rule of the game: a farther belt is left to the furnace
-- or store sources) -- and only nearer than the furnace or store found (Zdendys: she takes
-- plates where they are nearest)
local BELT_SEARCH_R = 32
-- its log books (pruned by the upkeep with its own: commands/upkeep.lua LOG_BOOKS)
M.LOG_BOOKS = { nosource = NOSOURCE_LOG_TICKS }

function M.init()
  -- storage.upkeep.stock = {tasks = {[cid] = {[item] = task_id}}, from = {[cid] =
  --   {[item] = "x,y" of its task's source}}, backoff = {[cid] = {["x,y|item"] =
  --   {until_tick, n}}}}
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.stock or {}
  for _, k in ipairs({ "tasks", "from", "backoff" }) do
    s[k] = s[k] or {}
  end
  storage.upkeep.stock = s
  return s
end

local function pos_key(e)
  return string.format("%.1f,%.1f", e.position.x, e.position.y)
end

local function per(t, cid)
  t[cid] = t[cid] or {}
  return t[cid]
end

-- The stock priority of a shortfall of `want` items.
local function priority_of(want)
  return math.log(math.max(2, want), 2)
end

-- Whether `t` is a build / relocate / dismantle task of hers that is ready to run.
local function ready_build(t, cid)
  return t.cid == cid
    and t.status == "active"
    and BUILDING[t.kind or "build"]
    and t.cursor <= #t.steps
    and targeting.task_ready(t)
end

-- Whether a build / relocate / dismantle task of hers is ready to run (the gate).
function M.building(cid)
  for _, t in pairs(storage.tasks) do
    if ready_build(t, cid) then
      return true
    end
  end
  return false
end

-- `item` and, PART_DEPTH recipe levels down, the ingredients she may craft it from, added into
-- `parts`.
local function add_part(parts, item, depth)
  if not item or (parts[item] or -1) >= depth then
    return
  end
  parts[item] = depth
  local recipe = prototypes.recipe[item]
  if depth == 0 or not recipe then
    return
  end
  for _, ing in ipairs(recipe.ingredients) do
    if ing.type == "item" then
      add_part(parts, ing.name, depth - 1)
    end
  end
end

-- The items one step names: what it places, takes up, lays, fills or gathers.
local function step_items(s)
  local out = {}
  for _, item in ipairs({ s.item or false, s.belt or false }) do
    if item then
      out[#out + 1] = item
    end
  end
  if s.entity then
    out[#out + 1] = (rail_parts.item_of(s.entity))
  end
  for _, piece in ipairs(s.pieces or {}) do
    out[#out + 1] = (rail_parts.item_of(piece.entity))
  end
  return out
end

-- Why: the surplus put-away may not take what a ready build of hers still places or crafts its
-- parts from, yet a base that builds all the time must still put the rest away (P8). What: the
-- set {item = true} of every item the steps still ahead of her ready build tasks name, with the
-- ingredients of each PART_DEPTH recipe levels down; empty while no build of hers is ready.
function M.build_parts(cid)
  local parts = {}
  for _, t in pairs(storage.tasks) do
    if ready_build(t, cid) then
      for i = t.cursor, #t.steps do
        for _, item in ipairs(step_items(t.steps[i])) do
          add_part(parts, item, PART_DEPTH)
        end
      end
    end
  end
  local set = {}
  for item in pairs(parts) do
    set[item] = true
  end
  return set
end

-- What `e` holds of `item` for her: a furnace's output, or the plate STORE chest of its
-- production (chest_roles: the output inserter fills it, nothing else takes from it for
-- her: Zdendys's store); 0 for anything else.
local function source_count(e, item)
  local inv = nil
  if e.valid and e.type == "furnace" then
    inv = e.get_inventory(defines.inventory.crafter_output)
  elseif e.valid and roles.store(e, item) then
    inv = e.get_inventory(defines.inventory.chest)
  end
  return inv and inv.get_item_count(item) or 0
end

-- Whether the source `e` is held off for `item` (`off`: a failed take's back-off).
local function held_off(e, off, item)
  local v = off[pos_key(e) .. "|" .. item]
  return v ~= nil and game.tick < v[1]
end

-- The source for `want` of `item` nearest her among `furnaces`: (furnace, count there)
-- or nil -- one holding the whole of it, else the nearest holding MIN_TAKE at least (no
-- walk for a plate or two); never a furnace the controller marked its own (it loads
-- and empties it itself -- oil_ops' temporary smelt furnace waits for its product
-- there), nor one held off for this item (`off`).
local function source_for(c, furnaces, off, item, want)
  local pos = c.entity.position
  local least = math.min(M.MIN_TAKE, want)
  local whole, whole_d, whole_n, some, some_d, some_n = nil, math.huge, 0, nil, math.huge, 0
  for _, e in pairs(furnaces) do
    local n = source_count(e, item)
    if
      n >= least
      and not held_off(e, off, item)
      and not Regs.own(e)
      and (e.type ~= "furnace" or not F.picked_from(e))
    then
      local d = u.distance(pos, e.position)
      if n >= want and d < whole_d then
        whole, whole_d, whole_n = e, d, n
      end
      if d < some_d then
        some, some_d, some_n = e, d, n
      end
    end
  end
  if whole then
    return whole, whole_n
  end
  return some, some_n
end

-- The nearest belt END within BELT_SEARCH_R (and nearer than `limit`) whose full lanes of
-- the item carry at least `least` of it, with the count -- or nil (a player's pick-up off a
-- belt: the stock's source when it is nearer than a furnace or a store; only a backed-up
-- belt end -- task_pool_machine_steps.run_take_belt).
local function belt_source(c, item, least, limit)
  local pos = c.entity.position
  local best, best_d, best_n = nil, math.min(limit, BELT_SEARCH_R), 0
  for _, b in
    pairs(base_map.find {
      surface = c.entity.surface,
      type = "transport-belt",
      position = pos,
      radius = best_d,
      force = c.entity.force,
    })
  do
    local d = u.distance(pos, b.position)
    if d < best_d and machine_steps.belt_end(b) then
      -- (only a full lane, backed up -- task_pool_machine_steps.run_take_belt)
      local n = 0
      for i = 1, b.get_max_transport_line_index() do
        local line = b.get_transport_line(i)
        if line.get_item_count(item) >= machine_steps.BELT_FULL_LANE then
          n = n + line.get_item_count(item)
        end
      end
      if n >= least then
        best, best_d, best_n = b, d, n
      end
    end
  end
  return best, best_n
end

-- The stock scan of one companion (module header). `acting(task_id)`: whether that task
-- is her current step; `log_once(book, cid, key, every, msg)`: the upkeep's log books.
-- Forget ended tasks; one that failed holds its source off for its item, every failure
-- logged (the back-off spaces them -- review: a log book keyed by the doubled wait
-- swallowed the repeats).
local function prune(cid, s, mine)
  local from, off = per(s.from, cid), per(s.backoff, cid)
  for item, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    if not t or t.status ~= "active" then
      local key = from[item] and (from[item] .. "|" .. item)
      if key and t and t.status == "failed" then
        local n = ((off[key] and off[key][2]) or 0) + 1
        local wait = FAIL_BACKOFF_TICKS * 2 ^ math.min(n - 1, 4)
        off[key] = { game.tick + wait, n }
        log(
          string.format(
            "[ai-companion] upkeep stock: the take of %s at %s failed (%s) " .. "-- held off %d ticks",
            item,
            from[item],
            tostring(t.error),
            wait
          )
        )
      elseif key and t and t.status == "done" then
        off[key] = nil
      end
      storage.tasks[task_id] = nil
      mine[item] = nil
      from[item] = nil
    end
  end
  for key, v in pairs(off) do
    if game.tick >= v[1] then
      off[key] = nil
    end
  end
end

-- The furnaces and the chests with a role on her surface: where her stock is taken from.
local function stock_places(c)
  local furnaces = base_map.find {
    surface = c.entity.surface,
    type = "furnace",
    force = c.entity.force,
  }
  -- (the chests with a role, from the role book itself -- no area search)
  for _, r in pairs(storage.chest_roles or {}) do
    local ch = r.entity
    if ch and ch.valid and ch.surface == c.entity.surface and ch.force == c.entity.force then
      furnaces[#furnaces + 1] = ch
    end
  end
  return furnaces
end

-- Where `want` of `item` is taken from (a furnace output, a store chest, or a nearer belt
-- not held off): the source, how many it gives, the step type; nil when none.
local function pick_source(k, item, want)
  local c, off = k.c, k.off
  k.furnaces = k.furnaces or stock_places(c) -- (one surface search per scan, only when a task is due)
  local src, n = source_for(c, k.furnaces, off, item, want)
  local step_type = "take_out"
  local limit = src and u.distance(c.entity.position, src.position) or math.huge
  local belt, bn = belt_source(c, item, math.min(M.MIN_TAKE, want), limit)
  if
    belt and not (off[pos_key(belt) .. "|" .. item] and game.tick < off[pos_key(belt) .. "|" .. item][1])
  then
    src, n, step_type = belt, bn, "take_belt"
  end
  return src, n, step_type
end

-- A task taking `want` of `item` for her stock, from its source (or the missing source logged).
local function submit_take(k, item, want, have)
  local src, n, step_type = pick_source(k, item, want)
  if not src then
    k.log_once(
      "nosource",
      k.cid,
      item,
      NOSOURCE_LOG_TICKS,
      string.format(
        "upkeep stock: %d %s on hand (under half a stack) and no furnace output, "
          .. "store chest or belt to take it from",
        have,
        item
      )
    )
    return
  end
  local r = ledger.submit_task(k.cid, {
    {
      type = step_type,
      x = src.position.x,
      y = src.position.y,
      item = item,
      count = math.min(want, n),
    },
  }, "upkeep", priority_of(want))
  if r.task_id then
    k.mine[item] = r.task_id
    k.from[item] = pos_key(src)
    k.open = k.open + 1
  else
    u.log_error("upkeep stock: submit for " .. item .. " failed: " .. tostring(r.error), "upkeep")
  end
end

-- A stock item under LOW_SHARE of a stack is wanted; a task for it submitted when none is
-- open and a task slot is free.
local function judge_item(k, item)
  local stack = prototypes.item[item].stack_size
  local have = k.inv.get_item_count(item)
  -- (what fits her inventory: a full one takes nothing -- no walk for it)
  local want = math.min(math.ceil(M.TARGET_SHARE * stack) - have, k.inv.get_insertable_count(item))
  if not (have < M.LOW_SHARE * stack and want >= 1) then
    return
  end
  k.wanted[item] = want
  if not k.mine[item] and k.open < M.MAX_TASKS then
    submit_take(k, item, want, have)
  end
end

-- The open tasks: those still wanted get their priority kept up to date (review); those no
-- longer wanted (the stock filled, or a build became ready) cancelled unless being acted on.
local function refresh_open(mine, from, wanted, acting, building)
  for item, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    if wanted[item] and t then
      t.priority = priority_of(wanted[item])
    end
  end
  for item, task_id in pairs(mine) do
    if not wanted[item] and not acting(task_id) then
      ledger.cancel_task(
        task_id,
        building and "upkeep stock: a build is ready" or "upkeep stock: no longer needed"
      )
      storage.tasks[task_id] = nil
      mine[item] = nil
      from[item] = nil
    end
  end
end

-- One companion's stock scan (upkeep.lua): her stock items under LOW_SHARE of a stack
-- get a take task each, the open ones kept up to date or cancelled.
function M.scan(cid, c, acting, log_once)
  local s = M.init()
  local mine, from, off = per(s.tasks, cid), per(s.from, cid), per(s.backoff, cid)
  prune(cid, s, mine)
  local building = M.building(cid)
  local wanted = {}
  if not building then
    local open = 0
    for _ in pairs(mine) do
      open = open + 1
    end
    local k = {
      cid = cid,
      c = c,
      inv = c.entity.get_main_inventory(),
      mine = mine,
      from = from,
      off = off,
      open = open,
      wanted = wanted,
      log_once = log_once,
    }
    for _, item in ipairs(M.STOCK_ITEMS) do
      judge_item(k, item)
    end
  end
  refresh_open(mine, from, wanted, acting, building)
end

-- The stock part of the status: its open tasks, each with its source ("x,y").
function M.status(cid)
  local s = (storage.upkeep and storage.upkeep.stock) or {}
  local from = (s.from and s.from[cid]) or {}
  local out = {}
  for item, task_id in pairs((s.tasks and s.tasks[cid]) or {}) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" then
      out[#out + 1] = { item = item, task_id = task_id, priority = t.priority, at = from[item] }
    end
  end
  return out
end

-- Whether an open stock task of any companion takes `item` from the furnace output at
-- `pos` ("x,y") -- the fetch of a hand craft's material leaves that one (task_pool_fetch:
-- else the stock task found it emptied and held a good source off).
function M.claimed(pos, item)
  local s = storage.upkeep and storage.upkeep.stock
  for cid, from in pairs((s and s.from) or {}) do
    local task_id = s.tasks and s.tasks[cid] and s.tasks[cid][item]
    local t = task_id and storage.tasks[task_id]
    if from[item] == pos and t and t.status == "active" then
      return true
    end
  end
  return false
end

-- Whether the companion has stock task records left (upkeep.tick: clean them up while off).
function M.has_tasks(cid)
  local s = storage.upkeep and storage.upkeep.stock
  return s ~= nil and s.tasks[cid] ~= nil and next(s.tasks[cid]) ~= nil
end

-- Upkeep switched off: its open stock tasks not being acted on cancelled; the record of
-- one being acted on is cleared by a later call once it ended; its back-offs dropped.
function M.stop(cid, acting)
  local s = M.init()
  for item, task_id in pairs(s.tasks[cid] or {}) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" and not acting(task_id) then
      ledger.cancel_task(task_id, "upkeep switched off")
    end
    if not (t and t.status == "active" and acting(task_id)) then
      storage.tasks[task_id] = nil
      s.tasks[cid][item] = nil
      if s.from[cid] then
        s.from[cid][item] = nil
      end
    end
  end
  s.backoff[cid] = nil
end

return M
