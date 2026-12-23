-- The science packs she carries put into a lab (factorio-ai P8 and P23; the rules refactor's point C:
-- hand feeding is the mod's). Called by the upkeep's scan (commands/upkeep.lua) every SCAN_TICKS for a
-- companion with upkeep on.
--
-- Why: research never stands still while a powered lab has room and she holds its packs. A fill asked
-- by the controller as a build task ranked below her upkeep's own steps (a coal fetch, a flight) and
-- never got a step; what she carries is the mod's to put where it is used.
-- What:
-- - scan(cid, c, acting, log_once): with no open task of hers, the science packs she holds free (less
--   what other tasks reserved and the controller holds) go by ONE task of the upkeep's kind -- an insert
--   of one pack kind into the powered lab with room for it (energy above 0, open to her:
--   item_sources; packs only a closed lab would take wait, logged with [WHY]; a lab another companion
--   is about to fill with that kind is hers, these packs wait) that holds the most packs
--   already (a hand-made kind joins the kinds an assembler line feeds it), the nearest on a tie --, at
--   the put-away's priority (upkeep_surplus: doubled every DOUBLING_TICKS) from PRIORITY, counted from
--   the tick her packs first found such a lab and never reset while they do: it wins over every other
--   step within a bound (PRIORITY 3, below the arms' fill, is past a starving burner's need in two
--   doublings, past a dark plant's in three), kept up to date on every scan -- but while a wave hits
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
local base_map = require("commands.base_map")
local Sources = require("commands.item_sources")
local R = require("commands.reservations")
local Hold = require("commands.controller_hold")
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
M.LOG_BOOKS = { lab_closed = CLOSED_LOG_TICKS } -- (its log book, pruned by commands/upkeep.lua)

function M.init()
  -- storage.upkeep.lab_fill = {tasks = {[cid] = task_id}, lab = {[cid] = "unit|pack"},
  --   since = {[cid] = tick her packs first found a lab with room}, backoff = {["unit|pack"] = its
  --   hold (upkeep_part.hold_off)}}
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
      local ticks = Part.hold_off(s.backoff, key, t.error, c.entity)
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

-- What she holds of `pack` free: no other task reserved it and the controller does not hold it.
local function free_of(cid, inv, pack)
  local held = inv.get_item_count(pack)
  if held == 0 then
    return 0
  end
  return held - R.get(cid, pack) - Hold.held(cid, pack)
end

-- Whether a lab's input takes another `pack`. Its get_insertable_count ignores the slot each kind has
-- (live: 2000 read with the slot full at 220); can_insert knows the slot, but answers only whether
-- any fit, not how many -- the insert then puts in what fits.
local function takes(inv, pack)
  return inv.can_insert({ name = pack, count = 1 })
end

-- The packs a lab's input holds, of every kind.
local function packs_in(inv)
  local n = 0
  for _, it in pairs(inv.get_contents()) do
    n = n + it.count
  end
  return n
end

-- Whether `a` (a lab's {held, distance}) ranks before `b`: more packs held, then nearer.
local function better(a, b)
  if not b then
    return true
  end
  if a.held ~= b.held then
    return a.held > b.held
  end
  return a.distance < b.distance
end

-- The best {lab, pack, count} for the packs she holds free (module header), or nil. A pack is
-- what the lab's prototype takes (lab_inputs: the science packs are plain items, no item type
-- marks them). With it, why a lab that would take them is closed to her, or nil, and whether
-- another companion is about to fill one.
local function best_fill(s, c, cid, mine)
  local e = c.entity
  local others = Served.by_others(s.tasks, cid, function(other)
    return s.lab[other]
  end)
  local best, closed, served
  for _, lab in ipairs(base_map.find({ surface = e.surface, force = e.force, type = "lab" })) do
    local inv = lab.energy > 0 and lab.get_inventory(defines.inventory.lab_input)
    for _, pack in ipairs(inv and lab.prototype.lab_inputs or {}) do
      local key = lab.unit_number .. "|" .. pack
      local free = free_of(cid, mine, pack)
      local room = free > 0 and takes(inv, pack)
      if room and others[key] then
        served = true
      elseif room and not BackOff.held(s.backoff, key) then
        local cand = {
          lab = lab,
          pack = pack,
          key = key,
          count = free,
          held = packs_in(inv),
          distance = (lab.position.x - e.position.x) ^ 2 + (lab.position.y - e.position.y) ^ 2,
        }
        if better(cand, best) then
          local open, why = Sources.open_place(lab)
          best = open and cand or best
          closed = closed or why
        end
      end
    end
  end
  return best, closed, served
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
  local inv = c.entity.get_main_inventory()
  local fill, closed, served
  if inv then
    fill, closed, served = best_fill(s, c, cid, inv)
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
-- ended); her packs' time forgotten.
function M.stop(cid, acting)
  local s = M.init()
  s.since[cid] = nil
  if Part.cancel_or_forget(s.tasks, cid, acting, Part.SWITCHED_OFF) then
    s.lab[cid] = nil
  end
end

return M
