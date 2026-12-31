-- Nyara's activity: game ticks with an action in hand vs. ticks standing idle.
--
-- Zdendys (2026-11-07): the game runs at a fixed speed, so the ticks that pass while
-- Python reads the state and decides are not the mod's slowness -- but they must be
-- tracked, apart from the mod's own action time (the mod and Python are to run
-- asynchronously; docs/companion_task_queue.md in factorio-ai, "Decided").
--
-- M.tick runs every 5 ticks (control.lua's on_nth_tick(5), after every queue had its
-- turn) and credits the ticks since its last sample to "busy" or "idle"
-- per companion. Read through M.counters (attached to every json_response that names
-- the companion, and /fac_companion_activity).
--
-- Busy:
-- - one of her queues holds a running entry (a finished one -- state "done" / "failed",
--   kept until its status poll reads it -- does not count: she stands);
-- - a task-pool step is in flight (storage.active_step), including the step's own waits
--   (an ensure_item smelt wait, a place step's retry): the mod is working on it;
-- - she is mining or walking, or she hand-crafts (her character's craft queue or the
--   mod's timed craft queue).
-- A follow-player entry counts only while she walks (it never leaves the queue).
-- Idle: everything else -- also a submitted task-pool task that waits for its items
-- (no step in flight): the mod holds it, but she does nothing for it.
-- Craft-only (a part of busy): hand-crafting is the only thing busy -- she stands while
-- it crafts (review: the measured ~68 % of a run's ticks spent hand-
-- crafting research packs while Python waited would otherwise all read "busy").
-- Fight, together (parts of busy): a fight, a clearing or a call of the combat loop holds her; it holds
-- every companion that stands -- then nobody builds.
local M = {}

-- The job books: each keeps one entry per companion while a job of it has her. The one list of them
-- (what she does: M.state; her status: init.lua; whose hands she is in: combat_still_line.lua) --
-- each reader adds what only it needs (the craft queue, the scout's spiral).
M.JOB_BOOKS = {
  { name = "walking", book = "walking_queues" },
  { name = "harvest", book = "harvest_queues" },
  { name = "gather", book = "gather_queues" },
  { name = "build", book = "build_queues" },
  { name = "combat", book = "combat_loop" },
}

-- a queue entry's states after its job ended
local ENDED = { done = true, failed = true }

-- what an ensure_item step does while she walks to its build's site (commands/task_pool_site_way.lua)
M.SITE_WALK = "site_walk"

-- a gap longer than this between two samples of a companion (her entity was invalid --
-- dead, respawning -- so she was not sampled) is credited to neither side
local MAX_CREDIT_TICKS = 60
-- her move between two samples (a few ticks: walking makes well under a tile) counted as
-- walked only up to this many tiles -- a teleport, a respawn is no walk
local MAX_STEP_TILES = 3

function M.init()
  -- storage.activity[cid] = {busy = ticks, idle = ticks, craft_only = ticks (a part of
  -- busy), fight = ticks, together = ticks, last = tick of the last sample, walked = tiles,
  -- walked_for = {[purpose] = tiles} (what_for), pieces = pieces she put down (M.put_down),
  -- cut_short = {[why] = {ticks, tiles}}, her walks ended before their place (M.cut_short),
  -- x, y = her last position}
  storage.activity = storage.activity or {}
end

-- Whether a queue entry's job still runs: an entry whose job ended ("done" / "failed")
-- stays until its status poll reads it, and then holds her no more. (The task pool's
-- busy_elsewhere uses it too, adding its own read window for a finished gather / build:
-- task_pool_dispatch.lua HOLDING.)
-- @param q table|nil the entry
-- @return boolean
function M.running(q)
  return q ~= nil and not ENDED[q.state]
end

-- Whether a fight holds companion `cid` (commands/combat_loop.lua): her walk and her hands are the
-- fight's -- a command given now waits, a gather or build of hers rests.
function M.fighting(cid)
  return (storage.combat_loop and storage.combat_loop[cid]) ~= nil
end

-- What the companion is doing right now.
-- @param cid number the companion id
-- @param entity LuaEntity her character
-- @return string "busy", "craft_only" (only her hand-craft queue runs) or "idle"
function M.state(cid, entity)
  for _, job in ipairs(M.JOB_BOOKS) do
    local entries = storage[job.book]
    local q = entries and entries[cid]
    if M.running(q) and not q.follow_player then
      return "busy"
    end
  end
  if storage.active_step and storage.active_step[cid] then
    return "busy"
  end
  local mining = entity.mining_state
  if mining and mining.mining then
    return "busy"
  end
  local walking = entity.walking_state
  if walking and walking.walking then
    return "busy"
  end
  local crafting = storage.craft_queues and storage.craft_queues[cid]
  if crafting or (entity.crafting_queue_size or 0) > 0 then
    return "craft_only"
  end
  return "idle"
end

-- Add `dt` ticks to the counter `name` of `rec` when `holds`.
local function add(rec, name, holds, dt)
  rec[name] = (rec[name] or 0) + (holds and dt or 0)
end

-- Credit the ticks since the last sample to busy, idle, craft_only, crafts, fight and together.
-- @param rec table her activity record (mutated)
-- @param cid number the companion id
-- @param entity LuaEntity her character
-- @param tick number the current tick
-- @param all_fight boolean every companion that stands fights
local function credit_time(rec, cid, entity, tick, all_fight)
  local dt = tick - (rec.last or tick)
  rec.last = tick
  if dt <= 0 or dt > MAX_CREDIT_TICKS then
    return
  end
  local state = M.state(cid, entity)
  add(rec, "fight", M.fighting(cid), dt)
  add(rec, "together", all_fight, dt)
  add(rec, "crafts", (entity.crafting_queue_size or 0) > 0, dt)
  add(rec, "idle", state == "idle", dt)
  add(rec, "busy", state ~= "idle", dt)
  add(rec, "craft_only", state == "craft_only", dt)
end

-- What the step `step` of the task `t` has her walk for: its kind and type, a build's item with it -- the
-- ways for a build's items are her longest, and only the item tells which store or line shortens them.
local function step_purpose(active, t, step)
  local purpose = t.kind .. "/" .. step.type
  if active.ensuring_kind == M.SITE_WALK then
    return t.kind .. "/" .. M.SITE_WALK
  end
  local stack = step.type == "ensure_item" and t.ctx and t.ctx.ensure_stack
  local need = stack and stack[#stack]
  return need and purpose .. ":" .. need.item or purpose
end

-- What companion `cid` walks for now: a fight, the step of the task in hand (step_purpose), or nothing of
-- the pool's (her charting, a command's walk).
local function what_for(cid)
  if M.fighting(cid) then
    return "fight"
  end
  local active = storage.active_step and storage.active_step[cid]
  local t = active and storage.tasks and storage.tasks[active.task_id]
  local step = t and t.steps[t.cursor]
  return step and step_purpose(active, t, step) or "off the pool"
end

-- Add the tiles she walked (her moves between samples up to MAX_STEP_TILES), in all and by purpose.
-- @param rec table her activity record (mutated)
-- @param cid number the companion id
-- @param entity LuaEntity her character
local function credit_walk(rec, cid, entity)
  local pos = entity.position
  if rec.x then
    local d = math.sqrt((pos.x - rec.x) ^ 2 + (pos.y - rec.y) ^ 2)
    if d <= MAX_STEP_TILES then
      rec.walked = (rec.walked or 0) + d
      rec.walked_for = rec.walked_for or {}
      local purpose = what_for(cid)
      rec.walked_for[purpose] = (rec.walked_for[purpose] or 0) + d
    end
  end
  rec.x, rec.y = pos.x, pos.y
end

local function stands(c)
  return c.entity ~= nil and c.entity.valid
end

-- Whether every one of `companions` that stands fights (none standing: false).
local function all_fighting(companions)
  local met = false
  for cid, c in pairs(companions) do
    if stands(c) then
      if not M.fighting(cid) then
        return false
      end
      met = true
    end
  end
  return met
end

-- Sample one companion: her record made on first sight, then time and walk credited.
-- @param cid number the companion id
-- @param c table her storage.companions entry
-- @param tick number the current tick
-- @param all_fight boolean every companion that stands fights
local function sample(cid, c, tick, all_fight)
  if not stands(c) then
    return
  end
  local rec = storage.activity[cid]
  if not rec then
    rec = { busy = 0, idle = 0, last = tick }
    storage.activity[cid] = rec
  end
  credit_time(rec, cid, c.entity, tick, all_fight)
  credit_walk(rec, cid, c.entity)
end

-- Credit the ticks since each companion's last sample to busy or idle. Reads game.tick
-- itself: control.lua's guard_tick runs every tick function as pcall(fn), with no
-- argument (live check: a `tick` parameter was nil, the arithmetic failed every call
-- and the counters stood at 0).
function M.tick()
  local tick = game.tick
  storage.activity = storage.activity or {}
  local companions = storage.companions or {}
  for cid in pairs(storage.activity) do -- a companion gone: her record too
    if not companions[cid] then
      storage.activity[cid] = nil
    end
  end
  local all_fight = all_fighting(companions)
  for cid, c in pairs(companions) do
    sample(cid, c, tick, all_fight)
  end
end

-- The tiles companion `cid` has walked since her record began (0 before it).
-- @param cid number
-- @return number
function M.walked(cid)
  local rec = storage.activity and storage.activity[cid]
  return rec and rec.walked or 0
end

-- Companion `cid` put a piece down.
function M.put_down(cid)
  local rec = storage.activity and storage.activity[cid]
  if rec then
    rec.pieces = (rec.pieces or 0) + 1
  end
end

-- Why: a walk ended before its place is time nothing came of, and no step of the task journal tells it.
-- What: her walk since the tick `since`, `walked_from` tiles walked then, ended for `why`.
function M.cut_short(cid, why, since, walked_from)
  local rec = storage.activity and storage.activity[cid]
  if not rec then
    return
  end
  rec.cut_short = rec.cut_short or {}
  local sum = rec.cut_short[why] or { ticks = 0, tiles = 0 }
  sum.ticks = sum.ticks + math.max(0, game.tick - since)
  sum.tiles = sum.tiles + math.max(0, (rec.walked or 0) - (walked_from or 0))
  rec.cut_short[why] = sum
end

-- The walks cut short of the record `rec` for a reply, tiles in whole numbers.
local function cut_short_of(rec)
  local out = {}
  for why, sum in pairs(rec.cut_short or {}) do
    out[why] = { ticks = sum.ticks, tiles = math.floor(sum.tiles) }
  end
  return out
end

-- The companion's counters for a reply.
-- @param cid number
-- @return table|nil {busy, idle, craft_only, crafts (her queue made something), fight, together = ticks,
--   walked = tiles, walked_for = {purpose = tiles}, pieces, cut_short = {why = {ticks, tiles}}}, nil before
--   her first sample
function M.counters(cid)
  local rec = storage.activity and storage.activity[cid]
  if not rec then
    return nil
  end
  local walked_for = {}
  for purpose, tiles in pairs(rec.walked_for or {}) do
    walked_for[purpose] = math.floor(tiles)
  end
  return {
    busy = rec.busy or 0,
    idle = rec.idle or 0,
    craft_only = rec.craft_only or 0,
    crafts = rec.crafts or 0,
    fight = rec.fight or 0,
    together = rec.together or 0,
    walked = math.floor(rec.walked or 0),
    walked_for = walked_for,
    pieces = rec.pieces or 0,
    cut_short = cut_short_of(rec),
  }
end

return M
