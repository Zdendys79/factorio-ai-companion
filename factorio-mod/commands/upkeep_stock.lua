-- Her stock (factorio-ai docs/mod_upkeep_supply.md B; game rules 11 and 33 -- Zdendys:
-- keeping her inventory is purely Nyara's while she is not building). Stage 1: the
-- plates, taken from furnace outputs and from the STORE chests of the item (chest_roles),
-- or off a belt carrying them when that is nearer (a player's pick-up off a belt: the
-- "take_belt" step). Called by the upkeep's scan (commands/upkeep.lua) every SCAN_TICKS
-- for a companion with upkeep on.
--
-- For each item of STOCK_ITEMS: below half a stack in her inventory, a stock need --
-- p = log2(the shortfall to TARGET_SHARE of a stack); its sources are her force's furnaces and
-- the item's store chests she may walk to and take from (item_sources), the one item_sources.pick
-- names; one task: a "take_out" there, the shortfall at
-- most (never above TARGET_SHARE of a stack, never more than fits her inventory -- a
-- full one takes nothing), priority p kept up to date; none: logged, with why a place holding
-- it is closed to her (P4: a danger). A task that
-- failed holds its source off for that item (upkeep_part.hold_off), logged (an unreachable
-- furnace is not walked to again every scan); a source another companion's stock task takes the
-- item from is left to her.
-- The gate (Zdendys: "when she is not building"): no stock task while a build /
-- relocate / dismantle task of hers is ready (its needs reserved -- a task Python
-- submitted ahead, waiting for its parts, is no building); an open one not being acted
-- on is cancelled when one becomes ready. At most MAX_TASKS stock tasks per companion.
local u = require("commands.init")
local base_map = require("commands.base_map")
local task_book = require("commands.task_book")
local ledger = require("commands.task_pool_ledger")
local Part = require("commands.upkeep_part")
local Served = require("commands.upkeep_served")
local BackOff = require("commands.back_off")
local targeting = require("commands.task_pool_targeting")
local Sources = require("commands.item_sources")
local N = require("commands.upkeep_need")
local roles = require("commands.chest_roles")
local machine_steps = require("commands.task_pool_machine_steps")
local rail_parts = require("commands.rail_parts")
local Fit = require("commands.recipe_fit")
local pos_key = require("commands.map_keys").pos_key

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
M.MAX_TASKS = 2
local NOSOURCE_LOG_TICKS = 18000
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
  --   {[item] = "x,y" of its task's source}}, backoff = {[cid] = {["x,y|item"] = its hold
  --   (upkeep_part.hold_off)}}}
  return Part.record("stock", { "tasks", "from", "backoff" })
end

-- The stock priority of a shortfall of `want` items.
local function priority_of(want)
  return math.log(math.max(2, want), 2)
end

-- Whether her open task `t` is a build / relocate / dismantle that is ready to run.
local function ready_build(t)
  return BUILDING[t.kind or "build"]
    and t.cursor <= #t.steps
    and targeting.task_ready(t)
end

-- Whether a build / relocate / dismantle task of hers is ready to run (the gate).
function M.building(cid)
  for _, t in task_book.open_of(cid) do
    if ready_build(t) then
      return true
    end
  end
  return false
end

-- the steps whose entity only tells the machine a hand-over goes to: it is no item of hers
local HANDED_TO = { take_out = true, fill = true }

-- The items one step names: what it places, takes up, lays, fills or gathers.
local function step_items(s)
  local out = {}
  for _, item in ipairs({ s.item or false, s.belt or false }) do
    if item then
      out[#out + 1] = item
    end
  end
  if s.entity and not HANDED_TO[s.type] then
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
  for _, t in task_book.open_of(cid) do
    if ready_build(t) then
      for i = t.cursor, #t.steps do
        for _, item in ipairs(step_items(t.steps[i])) do
          Fit.parts_of(item, PART_DEPTH, parts)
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
  if e.type == "furnace" or roles.store(e, item) then
    inv = Sources.source_inv(e)
  end
  return inv and inv.get_item_count(item) or 0
end

-- The sources the other companions' stock tasks take from, as {["x,y|item"] = true}.
local function others_sources(s, cid)
  return Served.by_others(s.tasks, cid, function(other, item)
    local at = (s.from[other] or {})[item]
    return at and at .. "|" .. item
  end)
end

-- Whether the source `e` is not hers to take `item` from now: held off after a failed take, or
-- served by another companion.
local function passed_over(k, e, item)
  local key = pos_key(e.position) .. "|" .. item
  return k.others[key] or BackOff.held(k.off, key) ~= nil
end

-- The source for `want` of `item` among her places (item_sources.pick; none passed over):
-- {entity, count, distance} or nil, and why a place holding it is closed to her, or nil.
local function source_for(k, item, want)
  local source, _, closed = Sources.pick(k.places, item, want, k.c.entity.position, function(e)
    return passed_over(k, e, item) and 0 or source_count(e, item)
  end)
  return source, closed
end

-- The nearest belt END within BELT_SEARCH_R (and nearer than `limit`) whose full lanes of
-- the item carry at least `least` of it, with the count -- or nil (a player's pick-up off a
-- belt: the stock's source when it is nearer than a furnace or a store; only a backed-up
-- belt end -- task_pool_machine_steps.run_take_belt -- open to her: item_sources); and why one
-- that would do is closed to her, or nil.
local function belt_source(c, item, least, limit)
  local pos = c.entity.position
  local best, best_d, best_n, closed = nil, math.min(limit, BELT_SEARCH_R), 0, nil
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
      local open, why = false, nil
      if n >= least then
        open, why = Sources.open_place(b)
      end
      if open then
        best, best_d, best_n = b, d, n
      end
      closed = closed or why
    end
  end
  return best, best_n, closed
end

-- Forget ended tasks; one that failed holds its source off for its item, every failure
-- logged (the back-off spaces them).
local function prune(k)
  local from, off = k.from, k.off
  Part.ended_all(k.mine, function(item, t)
    local key = from[item] and (from[item] .. "|" .. item)
    if key and t.status == "failed" then
      local ticks = Part.hold_off(off, key, t.error, k.c.entity)
      local text = "[ai-companion] upkeep stock: the take of %s at %s failed (%s) -- held off %d ticks"
      log(string.format(text, item, from[item], tostring(t.error), ticks))
    elseif key and t.status == "done" then
      off[key] = nil
    end
  end)
  for item in pairs(from) do
    if not k.mine[item] then
      from[item] = nil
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
  for _, r in ipairs(roles.entries(c.entity.surface, c.entity.force)) do
    furnaces[#furnaces + 1] = r.entity
  end
  return furnaces
end

-- Where `want` of `item` is taken from (a furnace output, a store chest, or a nearer belt
-- not passed over): {entity, count, step = its take's step type}, or nil and why a place holding it
-- is closed to her (nil: none is).
local function pick_source(k, item, want)
  local c = k.c
  k.places = k.places or stock_places(c) -- (one surface search per scan, only when a task is due)
  local source, closed = source_for(k, item, want)
  local limit = source and source.distance or math.huge
  local belt, belt_count, belt_closed = belt_source(c, item, math.min(Sources.MIN_TAKE, want), limit)
  if belt and not passed_over(k, belt, item) then
    return { entity = belt, count = belt_count, step = "take_belt" }
  end
  if source then
    return { entity = source.entity, count = source.count, step = "take_out" }
  end
  return nil, closed or belt_closed
end

-- A task taking `want` of `item` for her stock, from its source (or the missing source logged).
local function submit_take(k, item, want, have)
  local source, closed = pick_source(k, item, want)
  if not source then
    k.log_once(
      "nosource",
      k.cid,
      item,
      NOSOURCE_LOG_TICKS,
      string.format(
        "upkeep stock: %d %s on hand (under half a stack) and no furnace output, "
          .. "store chest or belt to take it from%s",
        have,
        item,
        closed and (" (one holding it is closed to her: " .. closed .. ")") or ""
      )
    )
    return
  end
  local at = source.entity.position
  local step = { type = source.step, x = at.x, y = at.y, item = item, count = math.min(want, source.count) }
  if source.step == "take_out" then
    -- (she takes from that machine or store alone, and only while it still is a source of hers)
    step.entity, step.store = source.entity.name, true
  end
  local r = ledger.submit_task(k.cid, { step }, "upkeep", priority_of(want))
  if r.task_id then
    k.mine[item] = r.task_id
    k.from[item] = pos_key(at)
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

-- The open tasks: those still wanted get their priority kept up to date; those no
-- longer wanted (the stock filled, or a build became ready) cancelled unless being acted on.
local function refresh_open(k, acting, building)
  local why = building and "upkeep stock: a build is ready" or "upkeep stock: no longer needed"
  Part.refresh(k.mine, function(item, t)
    local want = k.wanted[item]
    t.priority = want and priority_of(want) or t.priority
    return want
  end, acting, why, function(item)
    k.from[item] = nil
  end)
end

-- One companion's stock scan (upkeep.lua): her stock items under LOW_SHARE of a stack
-- get a take task each, the open ones kept up to date or cancelled. `acting(task_id)`: whether
-- that task is her current step; `log_once(book, cid, key, every, msg)`: the upkeep's log books.
function M.scan(cid, c, acting, log_once)
  local s = M.init()
  local k = {
    cid = cid,
    c = c,
    inv = c.entity.get_main_inventory(),
    mine = Part.per(s.tasks, cid),
    from = Part.per(s.from, cid),
    off = Part.per(s.backoff, cid),
    others = others_sources(s, cid),
    wanted = {},
    log_once = log_once,
  }
  prune(k)
  k.open = Part.open_count(k.mine)
  local building = M.building(cid)
  if not building then
    for _, item in ipairs(M.STOCK_ITEMS) do
      judge_item(k, item)
    end
  end
  refresh_open(k, acting, building)
end

-- The stock part of the status: its open tasks, each with its source ("x,y").
function M.status(cid)
  local s = (storage.upkeep and storage.upkeep.stock) or {}
  local from = (s.from and s.from[cid]) or {}
  return Part.open_list(s.tasks and s.tasks[cid], function(_t, item)
    return { item = item, at = from[item] }
  end)
end

-- Whether the companion has stock task records left (upkeep.tick: clean them up while off).
function M.has_tasks(cid)
  return Part.has_tasks("stock", cid)
end

-- Upkeep switched off: its open stock tasks not being acted on cancelled; the record of
-- one being acted on is cleared by a later call once it ended; its back-offs dropped.
function M.stop(cid, acting)
  local s = M.init()
  local from = Part.per(s.from, cid)
  Part.stop(Part.per(s.tasks, cid), acting, function(item)
    from[item] = nil
  end)
  s.backoff[cid] = nil
end

return M
