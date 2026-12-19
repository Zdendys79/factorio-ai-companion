-- The ammo upkeep of her force's gun turrets (factorio-ai docs/combat.md 3.6; P4 hand feeding:
-- the mod's upkeep fills each turret by hand until a belt of magazines reaches it). Called by the
-- upkeep's scan (commands/upkeep.lua) every SCAN_TICKS for a companion with upkeep on.
--
-- Why: a turret with no ammo does not defend the base -- what the turrets fire is the mod's to
-- keep, Python only places them.
-- What:
-- - scan(cid, c, acting, log_once): with no open task of hers, the turret of her force on her
--   surface nearest to her holding under LOW_SHARE of KEEP magazines and not taken by another
--   companion's task nor held off gets ONE task of the upkeep's kind: an ensure_item of the
--   magazines it lacks (a need: crafted from any plates, its ingredients gathered as any need's)
--   and an insert of them, at upkeep_carry.ARMS_PRIORITY (above every build: armed first);
-- - a task that failed holds its turret off FAIL_BACKOFF_TICKS, doubled while it repeats up to
--   x16, logged with [WHY];
-- - kept_magazines(): the magazines the base keeps -- the companions' keeps and the turrets' fill
--   (the production plan's demand, read by the controller through fac_companions.watch);
-- - status(cid), stop(cid, acting), has_tasks(cid): the upkeep's part interface.
local ledger = require("commands.task_pool_ledger")
local base_map = require("commands.base_map")
local Carry = require("commands.upkeep_carry")
local ArmsKeep = require("commands.arms_keep")

local M = {}

M.AMMO = "firearm-magazine"
M.KEEP = 20 -- magazines a turret is filled to (docs/combat.md 3.6)
M.LOW_SHARE = 0.5 -- under this share of KEEP: a fill
local FAIL_BACKOFF_TICKS = 3600
local MAX_BACKOFF_DOUBLINGS = 4 -- x16

function M.init()
  -- storage.upkeep.turret = {tasks = {[cid] = task_id}, turret = {[cid] = unit_number},
  --   backoff = {[unit_number] = {until_tick, n}}}
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.turret or {}
  for _, k in ipairs({ "tasks", "turret", "backoff" }) do
    s[k] = s[k] or {}
  end
  storage.upkeep.turret = s
  return s
end

-- The magazines in `turret`'s ammo slots.
local function held(turret)
  local inv = turret.get_inventory(defines.inventory.turret_ammo)
  return inv and inv.get_item_count(M.AMMO) or 0
end

-- `turret` (its unit number) held off after a fill that failed (`why`), logged.
local function hold_off(s, unit, why)
  local off = s.backoff[unit] or { n = 0 }
  off.n = math.min(off.n + 1, MAX_BACKOFF_DOUBLINGS)
  off.until_tick = game.tick + FAIL_BACKOFF_TICKS * 2 ^ (off.n - 1)
  s.backoff[unit] = off
  log(
    string.format(
      "[ai-companion] [WHY] upkeep turret: the fill of turret %d %s -- held off %d ticks",
      unit,
      why,
      off.until_tick - game.tick
    )
  )
end

-- Her own task's end: a failure holds its turret off, a success ends the back-off; the record
-- forgotten. Returns the open task or nil.
local function prune(s, cid)
  local task_id = s.tasks[cid]
  local t = task_id and storage.tasks[task_id]
  if t and t.status == "active" then
    return t
  end
  local unit = s.turret[cid]
  if t and unit and t.status == "failed" then
    hold_off(s, unit, "failed (" .. tostring(t.error) .. ")")
  elseif t and unit and t.status == "done" then
    s.backoff[unit] = nil
  end
  if task_id then
    storage.tasks[task_id] = nil
  end
  s.tasks[cid], s.turret[cid] = nil, nil
  return nil
end

-- The turrets another companion's open task fills.
local function taken(s, cid)
  local out = {}
  for other, unit in pairs(s.turret) do
    if other ~= cid then
      out[unit] = true
    end
  end
  return out
end

-- The turret nearest to her that wants a fill (module header), or nil; the back-offs of turrets
-- no longer standing on her surface dropped.
local function wanting(s, cid, c)
  local e = c.entity
  local busy = taken(s, cid)
  local turrets = base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })
  local standing = {}
  for _, turret in ipairs(turrets) do
    standing[turret.unit_number] = true
  end
  for unit in pairs(s.backoff) do
    s.backoff[unit] = standing[unit] and s.backoff[unit] or nil
  end
  local best, best_d
  for _, turret in ipairs(turrets) do
    local off = s.backoff[turret.unit_number]
    local free = not busy[turret.unit_number] and not (off and game.tick < off.until_tick)
    if free and held(turret) < M.LOW_SHARE * M.KEEP then
      local d = (turret.position.x - e.position.x) ^ 2 + (turret.position.y - e.position.y) ^ 2
      if not best_d or d < best_d then
        best, best_d = turret, d
      end
    end
  end
  return best
end

-- The fill scan of one companion (module header).
function M.scan(cid, c, _acting, _log_once)
  local s = M.init()
  if prune(s, cid) or not (c.entity.force.recipes[M.AMMO] or {}).enabled then
    return
  end
  local turret = wanting(s, cid, c)
  if not turret then
    return
  end
  local count = M.KEEP - held(turret)
  local p = turret.position
  local r = ledger.submit_task(cid, {
    { type = "ensure_item", item = M.AMMO, count = count },
    { type = "insert", x = p.x, y = p.y, entity = turret.name, item = M.AMMO, count = count },
  }, "upkeep", Carry.ARMS_PRIORITY)
  if not r.task_id then
    log("[ai-companion] upkeep turret: the fill not submitted: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.turret[cid] = r.task_id, turret.unit_number
end

-- The magazines the base keeps, read only: every companion's keep (arms_keep.known) and every gun
-- turret's fill on the companions' surfaces -- the production plan's demand for them (factorio-ai
-- P25, P27: the mall's magazine cell; remote fac_companions.watch).
function M.kept_magazines()
  local n, surfaces = 0, {}
  for _, c in pairs(storage.companions or {}) do
    local e = c.entity
    if e and e.valid then
      n = n + ArmsKeep.known(c, Carry.KEEP[M.AMMO])
      surfaces[e.surface.index] = e
    end
  end
  for _, e in pairs(surfaces) do
    n = n + M.KEEP * #base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })
  end
  return n
end

-- Her turret state for the upkeep status: {turret, task_id} of her open fill.
function M.status(cid)
  local s = storage.upkeep and storage.upkeep.turret
  if not s then
    return {}
  end
  return { turret = s.turret[cid], task_id = s.tasks[cid] }
end

-- Whether the companion has a turret task record (upkeep.tick: cleaned up while off).
function M.has_tasks(cid)
  local s = storage.upkeep and storage.upkeep.turret
  return s ~= nil and s.tasks[cid] ~= nil
end

-- Upkeep switched off: her open task cancelled unless being acted on (its record then kept until
-- it ended).
function M.stop(cid, acting)
  local s = M.init()
  local task_id = s.tasks[cid]
  local t = task_id and storage.tasks[task_id]
  if t and t.status == "active" and acting(task_id) then
    return
  end
  if t and t.status == "active" then
    ledger.cancel_task(task_id, "upkeep switched off")
  end
  if task_id then
    storage.tasks[task_id] = nil
  end
  s.tasks[cid], s.turret[cid] = nil, nil
end

return M
