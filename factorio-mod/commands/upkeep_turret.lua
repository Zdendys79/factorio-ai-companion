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
-- - a turret whose belt runs (an inserter dropping into it holds a magazine or picks from a belt
--   carrying one: a guard ring's ammo belt, factorio-ai docs/combat.md 3.8) is belt-fed and not
--   filled by hand (P28: fed from the magazines' production); read at every scan from the
--   inserter cached per turret (searched again only after FEEDER_SEARCH_TICKS while none is found),
--   a belt-fed turret counted dry only once its belt stayed dry DRY_SCANS scan intervals of the
--   upkeep's SCAN_TICKS (configure(cfg): the upkeep's settings) from its first dry reading
--   (ticks, not scans: every companion scans; a thin belt is no flip), then filled by hand again;
-- - kept_magazines(): the magazines the base keeps -- the companions' keeps and the hand fill of
--   the turrets no belt feeds (the production plan's demand and the magazine store's size, read by
--   the controller through fac_companions.watch);
-- - a fight's own turret (clearing_turrets: a clearing's backline, a stand's) is no guard of the
--   base: its placer fills it, it is neither filled here nor counted;
-- - any_dry(e): whether a turret wants a fill she can give now -- one not held off (the other
--   fills yield to the arms then);
-- - status(cid), stop(cid, acting), has_tasks(cid): the upkeep's part interface.
local ledger = require("commands.task_pool_ledger")
local base_map = require("commands.base_map")
local Carry = require("commands.upkeep_carry")
local ArmsKeep = require("commands.arms_keep")
local ArmsKept = require("commands.arms_kept")
local Feeds = require("commands.upkeep_feeds")
local ClearingTurrets = require("commands.clearing_turrets")

local M = {}

M.KEEP = 20 -- magazines a turret is filled to (docs/combat.md 3.6)
M.LOW_SHARE = 0.5 -- under this share of KEEP: a fill
local FAIL_BACKOFF_TICKS = 3600
local MAX_BACKOFF_DOUBLINGS = 4 -- x16
local DRY_SCANS = 3 -- scan intervals with no magazine at its inserter: a belt-fed turret is dry
local dry_ticks -- DRY_SCANS of the upkeep's scan intervals (configure)
local FEEDER_SEARCH_TICKS = 3600 -- a turret with no inserter dropping into it searched again after

-- The upkeep's settings (`cfg`: the upkeep module, which requires this one): the dry span.
function M.configure(cfg)
  dry_ticks = DRY_SCANS * cfg.SCAN_TICKS
end

function M.init()
  -- storage.upkeep.turret = {tasks = {[cid] = task_id}, turret = {[cid] = unit_number},
  --   backoff = {[unit_number] = {until_tick, n}}, belted = {[unit_number] = true},
  --   feeder = {[unit_number] = {entity = inserter} | {searched = tick}},
  --   dry = {[unit_number] = tick of the first dry reading}}
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.turret or {}
  for _, k in ipairs({ "tasks", "turret", "backoff", "belted", "feeder", "dry" }) do
    s[k] = s[k] or {}
  end
  storage.upkeep.turret = s
  return s
end

-- The magazines in `turret`'s ammo slots.
local function held(turret)
  local inv = turret.get_inventory(defines.inventory.turret_ammo)
  return inv and inv.get_item_count(ArmsKept.AMMO) or 0
end

-- Whether a belt holds a magazine on any of its lanes.
local function carries_ammo(belt)
  for i = 1, belt.get_max_transport_line_index() do
    if belt.get_transport_line(i).get_item_count(ArmsKept.AMMO) > 0 then
      return true
    end
  end
  return false
end

-- The inserter dropping into `turret`: the cached one while it is valid and still drops into it,
-- else one search of the base map (none found: not searched again for FEEDER_SEARCH_TICKS).
local function feeder(s, turret)
  local unit = turret.unit_number
  local known = s.feeder[unit] or {}
  local cached = known.entity
  if cached and cached.valid and cached.drop_target == turret then
    return cached
  end
  if known.searched and game.tick - known.searched < FEEDER_SEARCH_TICKS then
    return nil
  end
  local near = {
    surface = turret.surface,
    position = turret.position,
    radius = 3,
    type = "inserter",
    force = turret.force,
  }
  for _, inserter in ipairs(base_map.find(near)) do
    if inserter.drop_target == turret then
      s.feeder[unit] = { entity = inserter }
      return inserter
    end
  end
  s.feeder[unit] = { searched = game.tick }
  return nil
end

-- Whether `turret`'s inserter holds a magazine or picks from a belt that carries one.
local function belt_runs(s, turret)
  local inserter = feeder(s, turret)
  if not inserter then
    return false
  end
  local hand = inserter.held_stack
  if hand and hand.valid_for_read and hand.name == ArmsKept.AMMO then
    return true
  end
  local belt = inserter.pickup_target
  return belt ~= nil and belt.valid and Feeds.BELT_TYPES[belt.type] ~= nil and carries_ammo(belt)
end

-- Whether `turret` is fed by its belt (module header: dry only after DRY_SCANS scan intervals of
-- dry readings), booked in s.belted; a change logged.
local function belted(s, turret)
  local unit = turret.unit_number
  local was = s.belted[unit] == true
  local runs = belt_runs(s, turret)
  s.dry[unit] = not runs and (s.dry[unit] or game.tick) or nil
  local fed = runs or (was and game.tick - s.dry[unit] < dry_ticks)
  if fed ~= was then
    local told = fed and "is fed by its belt -- no hand fill" or "has no running belt -- hand fill"
    log(string.format("[ai-companion] upkeep turret: turret %d %s", unit, told))
  end
  s.belted[unit] = fed or nil
  return fed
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

-- Every book of a turret no longer standing on her surface (`turrets`) dropped.
local function forget_gone(s, turrets)
  local standing = {}
  for _, turret in ipairs(turrets) do
    standing[turret.unit_number] = true
  end
  for _, book in ipairs({ s.backoff, s.belted, s.feeder, s.dry }) do
    for unit in pairs(book) do
      book[unit] = standing[unit] and book[unit] or nil
    end
  end
end

-- The turret nearest to her that wants a fill (module header), or nil; the books of turrets no
-- longer standing on her surface dropped.
local function wanting(s, cid, c)
  local e = c.entity
  local busy = taken(s, cid)
  local turrets = base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })
  forget_gone(s, turrets)
  local fights = ClearingTurrets.units()
  local best, best_d
  for _, turret in ipairs(turrets) do
    local off = s.backoff[turret.unit_number]
    local free = not busy[turret.unit_number] and not fights[turret.unit_number]
      and not (off and game.tick < off.until_tick)
    local fed = belted(s, turret) -- (every turret: kept_magazines counts the unfed ones)
    if free and not fed and held(turret) < M.LOW_SHARE * M.KEEP then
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
  if prune(s, cid) or not (c.entity.force.recipes[ArmsKept.AMMO] or {}).enabled then
    return
  end
  local turret = wanting(s, cid, c)
  if not turret then
    return
  end
  local count = M.KEEP - held(turret)
  local p = turret.position
  local r = ledger.submit_task(cid, {
    { type = "ensure_item", item = ArmsKept.AMMO, count = count },
    { type = "insert", x = p.x, y = p.y, entity = turret.name, item = ArmsKept.AMMO, count = count },
  }, "upkeep", Carry.ARMS_PRIORITY)
  if not r.task_id then
    log("[ai-companion] upkeep turret: the fill not submitted: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.turret[cid] = r.task_id, turret.unit_number
end

-- Whether `e` can arm a turret now: she holds a magazine she may give (her own arms kept:
-- arms_kept.givable) or can hand-craft one from what she holds.
local function can_arm(e)
  local inv = e.get_main_inventory()
  local have = inv and inv.get_item_count(ArmsKept.AMMO) or 0
  return ArmsKept.givable({ entity = e }, ArmsKept.AMMO, have) > 0 or e.get_craftable_count(ArmsKept.AMMO) > 0
end

-- Whether a turret of `e`'s force on its surface wants a fill she can give now: an open fill task
-- of any companion, or a turret of the base no belt feeds (the last scan's s.belted), not held off
-- after a failed fill, holding under LOW_SHARE of KEEP -- the other upkeep fills rank below the arms
-- then (upkeep_lab_fill). With no magazine
-- she holds or can craft, no fill goes, and nothing yields to one that cannot.
function M.any_dry(e)
  if not can_arm(e) then
    return false
  end
  local s = storage.upkeep and storage.upkeep.turret
  if s and next(s.tasks) then
    return true
  end
  local fed, off = s and s.belted or {}, s and s.backoff or {}
  local fights = ClearingTurrets.units()
  for _, turret in ipairs(base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })) do
    local unit = turret.unit_number
    local held_off = off[unit] and game.tick < off[unit].until_tick
    if not (fed[unit] or fights[unit] or held_off) and held(turret) < M.LOW_SHARE * M.KEEP then
      return true
    end
  end
  return false
end

-- The magazines the base keeps, read only: every companion's keep (arms_keep.known) and the fill of
-- every gun turret on the companions' surfaces no belt feeds (the last scan's s.belted) -- the
-- production plan's demand for them and the magazine store's size (factorio-ai P25, P27, P9;
-- remote fac_companions.watch).
function M.kept_magazines()
  local n, surfaces = 0, {}
  for _, c in pairs(storage.companions or {}) do
    local e = c.entity
    if e and e.valid then
      n = n + ArmsKeep.known(c, Carry.KEEP[ArmsKept.AMMO])
      surfaces[e.surface.index] = e
    end
  end
  local fed = storage.upkeep and storage.upkeep.turret and storage.upkeep.turret.belted or {}
  local fights = ClearingTurrets.units()
  for _, e in pairs(surfaces) do
    for _, turret in ipairs(base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })) do
      local unit = turret.unit_number
      n = n + ((fed[unit] or fights[unit]) and 0 or M.KEEP)
    end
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
