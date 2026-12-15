-- The fuel upkeep scan's second half (commands/upkeep.lua, its module header has the
-- rules): the needs the scan found ranked, made into upkeep tasks (kept, created,
-- replaced, cancelled) and the coal she lacks fetched. Kept apart from upkeep.lua so
-- each file has one job; the upkeep's settings come in as `cfg` (the upkeep module).
local u = require("commands.init")
local R = require("commands.reservations")
local ledger = require("commands.task_pool_ledger")
local Fetch = require("commands.upkeep_fetch")
local B = require("commands.upkeep_batch")
local Logs = require("commands.upkeep_logs")

local M = {}

local log_once = Logs.log_once
-- a need with no more than this many seconds of fuel is urgent: it gets coal even while
-- a step of another task awaits coal (upkeep.lua coal_awaited_by_step)
local URGENT_FUEL_S = 120

-- The needs sorted by rank (the highest p first, nearer first on a tie), by key.
local function rank(needs)
  table.sort(needs, function(a, b)
    if a.p ~= b.p then
      return a.p > b.p
    end
    return a.dist < b.dist
  end)
  local by_key = {}
  for _, n in ipairs(needs) do
    by_key[n.key] = n
  end
  return by_key
end

local function free_coal(cfg, s)
  return s.inv.get_item_count(cfg.FUEL) - R.get(s.cid, cfg.FUEL) - cfg.COAL_FLOOR
end

-- the fuel an upkeep task for need n takes (upkeep_batch.choose; `extra`: what a task
-- about to be replaced would release, by item)
local function choose(cfg, s, n, extra)
  return B.choose(
    cfg,
    n,
    extra or {},
    s.inv,
    s.blocked or (s.awaited and (n.t or math.huge) > URGENT_FUEL_S),
    free_coal(cfg, s),
    s.cid
  )
end

local function open_count(mine)
  local k = 0
  for _ in pairs(mine) do
    k = k + 1
  end
  return k
end

-- Whether need n is a plant top-up (not dark) while PLANT_MAX_TASKS of her open tasks
-- already serve the plant's top-ups (upkeep_need.plant_first): it waits for a slot of
-- its own kind.
local function plant_capped(cfg, s, n)
  if not n.plant or n.dark then
    return false
  end
  local held = 0
  for key in pairs(s.mine) do
    local open = s.by_key[key]
    if open and open.plant and not open.dark then
      held = held + 1
    end
  end
  return held >= cfg.PLANT_MAX_TASKS
end

-- The weakest open task that may be replaced (not being acted on): key, its p.
local function weakest(s)
  local wk, wp = nil, math.huge
  for key, task_id in pairs(s.mine) do
    local np = s.by_key[key] and s.by_key[key].p or 0
    if not s.acting(task_id) and np < wp then
      wk, wp = key, np
    end
  end
  return wk, wp
end

local function submit(cfg, s, n, amount, item, swap)
  -- a fuel chest is filled by an "insert" step, a burner by a "fuel" step (swap: its
  -- other fuel into her inventory first)
  local step = n.into
      and {
        type = "insert",
        x = n.into.position.x,
        y = n.into.position.y,
        entity = n.into.name,
        item = item,
        count = amount,
      }
    or {
      type = "fuel",
      x = n.e.position.x,
      y = n.e.position.y,
      item = item,
      count = amount,
      swap = swap or nil,
    }
  local r = ledger.submit_task(s.cid, { step }, "upkeep", n.p)
  if r.task_id then
    s.mine[n.key] = r.task_id
    -- (a burner given less than its room, a fuel chest less than its 4 stacks -- her
    -- coal or wood short: the fill goes on past the low mark until full -- reviews of
    -- 0.16.177)
    local want, room
    if swap then
      want, room = B.wanted_after_swap(cfg, n)
    else
      want, room = B.wanted(n.e, n, item)
    end
    s.fill[n.key] = (amount < (n.into and want or room)) and game.tick or nil
  else
    u.log_error(
      "upkeep: submit for " .. n.e.name .. " at " .. n.key .. " failed: " .. tostring(r.error),
      "upkeep"
    )
  end
end

-- A need given a free task slot: submitted, or -- no free coal for it -- listed short.
local function place_free(cfg, s, n)
  local item, amount, coal_short, swap = choose(cfg, s, n)
  if amount >= 1 then
    submit(cfg, s, n, amount, item, swap)
  elseif coal_short then
    -- (what the fetch is to get for it: upkeep_batch.short_entry)
    local entry = B.short_entry(cfg, n)
    if entry then
      s.short[#s.short + 1] = entry
    end
    log_once(
      "short",
      s.cid,
      n.key,
      cfg.SHORT_LOG_TICKS,
      string.format(
        "upkeep: no free coal for %s at %s (%.0f s of fuel " .. "left; %d free above the floor)",
        n.e.name,
        n.key,
        n.t,
        math.max(0, free_coal(cfg, s))
      )
    )
  end
end

-- A need with all task slots open: it replaces the weakest open task when it is
-- REPLACE_MARGIN higher and can be submitted.
local function place_replacing(cfg, s, n)
  local mine = s.mine
  local wk, wp = weakest(s)
  if not (wk and n.p > wp + cfg.REPLACE_MARGIN) then
    return
  end
  local old = storage.tasks[mine[wk]]
  local _, amount = choose(cfg, s, n, old and old.reserved)
  if amount >= 1 then
    ledger.cancel_task(mine[wk], "upkeep: replaced by a bigger need")
    storage.tasks[mine[wk]] = nil
    mine[wk] = nil
    local item, now, _, swap = choose(cfg, s, n) -- (what it released now free)
    if now >= 1 then
      submit(cfg, s, n, now, item, swap)
    end
  end
end

-- the open tasks: their priority kept up to date, those no longer needed cancelled
local function refresh_open(s)
  local mine = s.mine
  for key, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    if s.by_key[key] and t then
      t.priority = s.by_key[key].p
    elseif not s.acting(task_id) then
      ledger.cancel_task(task_id, "upkeep: no longer needed")
      storage.tasks[task_id] = nil
      mine[key] = nil
    end
  end
end

-- getting the coal she lacks (not while another task waits for coal: its own
-- ensure_item gets it, and a fetch under way is not withdrawn meanwhile)
local function fetch(cfg, s)
  local urgent = false
  for _, n in ipairs(s.needs) do
    if (n.t or math.huge) <= URGENT_FUEL_S then
      urgent = true
      break
    end
  end
  if not s.blocked and not (s.awaited and not urgent) then
    local fills = {}
    for _, n in ipairs(s.needs) do
      if n.into then
        fills[n.key] = true
      end
    end
    Fetch.update(s.cid, s.c, cfg.FUEL, s.short, free_coal(cfg, s), fills, s.acting, log_once, cfg.TARGET_S)
  else
    Fetch.clear_short(s.cid)
  end
end

-- The scan's needs made into tasks. `s`: {cid, c, needs, fill (her filling book), mine
-- (her open upkeep tasks by key), acting (task_id -> being acted on), blocked (another
-- task waits for coal), awaited (a step of another task awaits coal)}.
function M.run(cfg, s)
  s.by_key = rank(s.needs)
  s.inv = s.c.entity.get_main_inventory()
  -- the needs in rank order: a free slot takes the next one; with all MAX_TASKS slots
  -- open, a need replaces the weakest open task only when it is REPLACE_MARGIN higher
  -- AND can be submitted (its fuel, counting what the replaced task releases) --
  -- decided before anything is cancelled (review); a plant top-up past PLANT_MAX_TASKS
  -- waits
  -- the needs she has no free coal for (getting material, commands/upkeep_fetch.lua)
  s.short = {}
  for _, n in ipairs(s.needs) do
    if not s.mine[n.key] and not plant_capped(cfg, s, n) then
      if open_count(s.mine) < cfg.MAX_TASKS then
        place_free(cfg, s, n)
      else
        place_replacing(cfg, s, n)
      end
    end
  end
  refresh_open(s)
  fetch(cfg, s)
end

return M
