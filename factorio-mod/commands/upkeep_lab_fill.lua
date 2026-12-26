-- The science packs that lie over in her bag put into a lab (factorio-ai P8 and P23; the rules refactor's
-- point C: hand feeding is the mod's). Called by the upkeep's scan (commands/upkeep.lua) every SCAN_TICKS
-- for a companion with upkeep on.
--
-- Why: the task that makes packs by hand carries them into the labs itself (task_pool_ensure_step); what no
-- lab took then -- none stood, all were full or closed to her -- is still hers, and research never stands
-- still while a lab has room and she holds its packs. What she carries is the mod's to put where it is used.
-- What:
-- - scan(cid, c, acting, log_once): with no open task of hers, the science packs she holds free (less
--   what other tasks reserved and the controller holds) go by ONE task of the upkeep's kind -- an insert
--   of one pack kind into the lab lab_choice picks, as many as it gives it (packs only a lab closed to her
--   would take wait, logged with [WHY]; a lab another companion is about to fill with that kind is hers,
--   these packs wait) --, at the put-away's priority (upkeep_surplus: doubled every DOUBLING_TICKS) from
--   PRIORITY, counted from the tick her packs first found such a lab and never reset while they do: it wins
--   over every other step within a bound (PRIORITY 3, below the arms' fill, is past a starving burner's need
--   in two doublings, past a dark plant's in three), kept up to date on every scan -- but while a wave hits
--   her surface (attack_book.hot) it stays at PRIORITY, below the arms (upkeep_carry.ARMS_PRIORITY):
--   the base is defended first (P28); with no wave, a turret that wants ammo she holds or can craft
--   (upkeep_turret.any_dry) holds it there only DRY_BOUND_TICKS from that tick, and never while she
--   stands within NEAR tiles of the lab (the packs in her hands go in on her way: one step);
-- - a task that failed holds its lab off for that pack (upkeep_part.hold_off), logged with [WHY];
-- - status(cid), stop(cid, acting), has_tasks(cid): the upkeep's part interface.
local u = require("commands.init")
local ledger = require("commands.task_pool_ledger")
local Part = require("commands.upkeep_part")
local Served = require("commands.upkeep_served")
local BackOff = require("commands.back_off")
local LabChoice = require("commands.lab_choice")
local Free = require("commands.free_stock")
local Surplus = require("commands.upkeep_surplus")
local Carry = require("commands.upkeep_carry")
local Turret = require("commands.upkeep_turret")
local attack_book = require("commands.attack_book")
local priority = require("commands.priority")

local M = {}

M.PRIORITY = Carry.ARMS_PRIORITY - 1 -- (below the arms' fill: the base is defended first)
-- the longest a dry turret holds the fill back with no wave at the base: a turret fill's craft of its
-- magazines and its walk (arms_ready.BOUND_TICKS, the same span her keep may hold an errand)
M.DRY_BOUND_TICKS = 7200
M.NEAR = 10 -- tiles: her reach, within which the packs go in with no walk worth yielding
local CLOSED_LOG_TICKS = 18000
-- its log books, pruned by commands/upkeep.lua
M.LOG_BOOKS = { lab_closed = CLOSED_LOG_TICKS }

function M.init()
  -- storage.upkeep.lab_fill = {tasks = {[cid] = task_id}, lab = {[cid] = "unit|pack"},
  --   since = {[cid] = tick her packs first found a lab with room},
  --   backoff = {["unit|pack"] = its hold (upkeep_part.hold_off)}}
  return Part.record("lab_fill", { "tasks", "lab", "since", "backoff" })
end

-- The fill's priority for her packs that first found a lab at tick `since`, the lab at `at` (module
-- header): held at PRIORITY while a wave hits, or for a bounded span while a turret is dry and she is
-- not near the lab.
local function fill_priority(c, since, at)
  local e = c.entity
  if attack_book.hot(e.surface.index) then
    return M.PRIORITY
  end
  local near = at and u.distance(e.position, at) <= M.NEAR
  if not near and game.tick - since < M.DRY_BOUND_TICKS and Turret.any_dry(e) then
    return M.PRIORITY
  end
  return priority.doubled(M.PRIORITY, since, Surplus.DOUBLING_TICKS)
end

-- Her own task's end: a failure holds its lab off for its pack (logged), a success ends that
-- back-off; the record forgotten. Returns the open task or nil.
local function prune(s, cid, c)
  local key = s.lab[cid]
  local open = Part.ended(s.tasks, cid, function(t)
    if key and t.status == "failed" then
      local ticks = Part.hold_off(s.backoff, key, t.cause, c.entity)
      local text = "[ai-companion] [WHY] upkeep lab fill: the fill %s failed (%s) -- held off %d ticks"
      log(string.format(text, key, tostring(t.error), ticks))
    elseif key and t.status == "done" then
      s.backoff[key] = nil
    end
  end)
  if not open then
    s.lab[cid] = nil
  end
  return open
end

-- How much of a pack she may give, asked of her stock once for all the labs of a scan.
local function free_packs(cid, c)
  local known = {}
  return function(pack)
    known[pack] = known[pack] or Free.free(cid, c, pack, { hold = "all" })
    return known[pack]
  end
end

-- The {lab, pack, key, count} for the packs she holds free (lab_choice), those another companion is about
-- to fill or a failed fill holds off left out, or nil; with it, why a lab that would take them is closed to
-- her, or nil, and whether another companion is about to fill one.
local function best_fill(s, c, cid)
  local free_of = free_packs(cid, c)
  local others = Served.by_others(s.tasks, cid, function(other)
    return s.lab[other]
  end)
  local served = nil
  local labs, closed = LabChoice.open(c, free_of, function(key)
    served = served or others[key]
    return others[key] or BackOff.held(s.backoff, key)
  end)
  local fill, count = LabChoice.best(labs, free_of)
  if fill then
    fill.count = count
  end
  return fill, closed, served
end

-- One fill task submitted (module header); a refused submit logged.
local function submit(s, cid, c, fill)
  local p = fill.lab.position
  local since = s.since[cid]
  local r = ledger.submit_task(cid, {
    { type = "insert", x = p.x, y = p.y, entity = fill.lab.name, item = fill.pack, count = fill.count },
  }, "upkeep", fill_priority(c, since, p))
  if not r.task_id then
    log("[ai-companion] upkeep lab fill: not submitted: " .. tostring(r.error))
    return
  end
  local t = storage.tasks[r.task_id]
  t.aged_from = since
  t.priority = fill_priority(c, since, p)
  s.tasks[cid], s.lab[cid] = r.task_id, fill.key
  log(
    string.format(
      "[ai-companion] upkeep lab fill: %d %s into the lab at (%.1f,%.1f), priority %.1f",
      fill.count,
      fill.pack,
      p.x,
      p.y,
      t.priority
    )
  )
end

-- The fill scan of one companion (module header).
function M.scan(cid, c, _acting, log_once)
  local s = M.init()
  local open = prune(s, cid, c)
  if open then
    open.priority = fill_priority(c, open.aged_from or game.tick, open.steps and open.steps[1])
    return
  end
  local fill, closed, served
  if c.entity.get_main_inventory() then
    fill, closed, served = best_fill(s, c, cid)
  end
  if not fill then
    s.since[cid] = served and (s.since[cid] or game.tick) or nil
    if closed then
      local text = "[WHY] upkeep lab fill: her packs wait: the lab with room is closed to her: "
      log_once("lab_closed", cid, "lab", CLOSED_LOG_TICKS, text .. closed)
    end
    return
  end
  s.since[cid] = s.since[cid] or game.tick
  submit(s, cid, c, fill)
end

-- Her lab fill for the upkeep status: {lab, task_id, since} of her open fill.
function M.status(cid)
  local s = storage.upkeep and storage.upkeep.lab_fill
  if not s then
    return {}
  end
  return { lab = s.lab[cid], task_id = s.tasks[cid], since = s.since[cid] }
end

-- Whether the companion has a lab fill task record (upkeep.tick: cleaned up while off).
function M.has_tasks(cid)
  return Part.has_tasks("lab_fill", cid)
end

-- Upkeep switched off: her open task cancelled unless being acted on (its record then kept until it
-- ended); her packs' times forgotten.
function M.stop(cid, acting)
  local s = M.init()
  s.since[cid] = nil
  if Part.cancel_or_forget(s.tasks, cid, acting, Part.SWITCHED_OFF) then
    s.lab[cid] = nil
  end
end

return M
