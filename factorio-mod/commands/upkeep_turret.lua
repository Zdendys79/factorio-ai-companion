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
--   magazines it lacks, or as many of them as can be had now (fill_count), and an insert of them, at
--   upkeep_carry.ARMS_PRIORITY (above every build: armed first) -- with `arms`: at that rank it never
--   waits for a furnace, which would hold the builds behind it (P2, P4). With none to be had now
--   nothing is submitted, logged with [WHY], and the next scan looks again: a shortage is no failure
--   of the turret and holds it off for no time once magazines or plates are back (P28);
-- - a task that failed holds its turret off (upkeep_part.hold_off), logged with [WHY];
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
local Part = require("commands.upkeep_part")
local BackOff = require("commands.back_off")
local base_map = require("commands.base_map")
local FirstGroup = require("commands.first_group")
local Carry = require("commands.upkeep_carry")
local ArmsKeep = require("commands.arms_keep")
local ArmsKept = require("commands.arms_kept")
local Feeds = require("commands.upkeep_feeds")
local ClearingTurrets = require("commands.clearing_turrets")
local R = require("commands.reservations")
local Free = require("commands.free_stock")
local Fetch = require("commands.task_pool_fetch")
local Policy = require("commands.hand_craft_policy")
local Fit = require("commands.recipe_fit")
local priority = require("commands.priority")

local M = {}

M.KEEP = 20 -- magazines a turret is filled to (docs/combat.md 3.6)
M.LOW_SHARE = 0.5 -- under this share of KEEP: a fill
local DRY_SCANS = 3 -- scan intervals with no magazine at its inserter: a belt-fed turret is dry
local dry_ticks -- DRY_SCANS of the upkeep's scan intervals (configure)
local FEEDER_SEARCH_TICKS = 3600 -- a turret with no inserter dropping into it searched again after
local SHORT_LOG_TICKS = 3600
M.LOG_BOOKS = { turret_short = SHORT_LOG_TICKS } -- (its log book, pruned by commands/upkeep.lua)

-- The upkeep's settings (`cfg`: the upkeep module, which requires this one): the dry span.
function M.configure(cfg)
  dry_ticks = DRY_SCANS * cfg.SCAN_TICKS
end

function M.init()
  -- storage.upkeep.turret = {tasks = {[cid] = task_id}, turret = {[cid] = unit_number},
  --   backoff = {[unit_number] = its hold (upkeep_part.hold_off)}, belted = {[unit_number] = true},
  --   feeder = {[unit_number] = {entity = inserter} | {searched = tick}},
  --   dry = {[unit_number] = tick of the first dry reading}}
  return Part.record("turret", { "tasks", "turret", "backoff", "belted", "feeder", "dry" })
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

-- Her own task's end: a failure holds its turret off (logged), a success ends the back-off; the
-- record forgotten. Returns the open task or nil.
local function prune(s, cid, c)
  local unit = s.turret[cid]
  local open = Part.ended(s.tasks, cid, function(t)
    if unit and t.status == "failed" then
      local ticks = Part.hold_off(s.backoff, unit, t.error, c.entity)
      local text = "[ai-companion] [WHY] upkeep turret: the fill of turret %d failed (%s) -- "
        .. "held off %d ticks"
      log(string.format(text, unit, tostring(t.error), ticks))
    elseif unit and t.status == "done" then
      s.backoff[unit] = nil
    end
  end)
  if not open then
    s.turret[cid] = nil
  end
  return open
end

-- The turrets another companion's open task fills, and those the base's first turret group still loads
-- itself (first_group.to_load: the order of iron for arms, P28).
local function taken(s, cid, e)
  local out = FirstGroup.to_load(e)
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

-- Whether `turret` wants a fill, whoever feeds it: not a fight's own (`fights`: clearing_turrets.units),
-- not held off after a failed one (`off`: the back-off book), holding under LOW_SHARE of KEEP.
local function wants_fill(off, turret, fights)
  local unit = turret.unit_number
  return not fights[unit] and not BackOff.held(off, unit) and held(turret) < M.LOW_SHARE * M.KEEP
end

-- The turret nearest to her that wants a fill (module header), or nil; the books of turrets no
-- longer standing on her surface dropped.
local function wanting(s, cid, c)
  local e = c.entity
  local busy = taken(s, cid, e)
  local turrets = base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })
  forget_gone(s, turrets)
  local fights = ClearingTurrets.units()
  local best, best_d
  for _, turret in ipairs(turrets) do
    local fed = belted(s, turret) -- (every turret: kept_magazines counts the unfed ones)
    if not fed and not busy[turret.unit_number] and wants_fill(s.backoff, turret, fights) then
      local d = (turret.position.x - e.position.x) ^ 2 + (turret.position.y - e.position.y) ^ 2
      if not best_d or d < best_d then
        best, best_d = turret, d
      end
    end
  end
  return best
end

-- What the places she may take `item` from give: all that is worth a walk, else `least` when one of
-- them holds that (a place holding little still gives the whole of a small need).
local function in_places(c, item, least)
  local worth = Fetch.held_in_places(c, item)
  if worth == 0 and Fetch.held_by_place(c, item, least) then
    return least
  end
  return worth
end

-- A fill not submitted yet, as free_stock judges it: an arms top-up of her upkeep at its rank.
local FILL = {
  kind = priority.UPKEEP_KIND,
  priority = Carry.ARMS_PRIORITY,
  steps = { { type = "ensure_item", item = ArmsKept.AMMO, arms = true } },
}

-- What of `item` she holds free for a fill (`open`: her open one, nil: none): no other task's, no stock
-- of a build ranked at or above it (her own arms still in it).
local function own_free(cid, c, item, open)
  local count = c.entity.get_main_inventory().get_item_count(item)
  return math.max(0, (Free.balance(cid, item, count, { task = open or FILL, hold = "stock" })))
end

-- What of `item` she can have now with no wait: what she holds free and what the places give
-- (in_places).
local function at_hand(cid, c, item, least)
  return own_free(cid, c, item) + in_places(c, item, least)
end

-- The magazines her hands make now of what is at hand; none while the hand-craft rule lets them wait
-- for a starving production's plates (P3).
local function craftable(cid, c)
  if Policy.reason(ArmsKept.AMMO) == "waits" then
    return 0
  end
  local recipe = c.entity.force.recipes[ArmsKept.AMMO]
  local crafts = math.huge
  for _, ingredient in pairs(recipe.ingredients) do
    local amount = ingredient.amount
    crafts = math.min(crafts, math.floor(at_hand(cid, c, ingredient.name, amount) / amount))
  end
  return crafts * Fit.yield_of(recipe, ArmsKept.AMMO)
end

-- How many of the `lack` magazines of a turret a fill brings: what can be had now beyond her own arms
-- (P28), 0 for none.
local function fill_count(cid, c, lack)
  local ready = at_hand(cid, c, ArmsKept.AMMO, 1) - ArmsKept.kept(c, ArmsKept.AMMO)
  if ready < lack then
    ready = ready + craftable(cid, c)
  end
  return math.max(0, math.min(lack, ready))
end

-- The fill scan of one companion (module header).
function M.scan(cid, c, _acting, log_once)
  local s = M.init()
  if prune(s, cid, c) or not (c.entity.force.recipes[ArmsKept.AMMO] or {}).enabled then
    return
  end
  local turret = wanting(s, cid, c)
  if not turret then
    return
  end
  local count = fill_count(cid, c, M.KEEP - held(turret))
  local p = turret.position
  if count == 0 then
    local text = "[WHY] upkeep turret: turret %d at (%.1f,%.1f) waits: no magazine to be had now, "
      .. "nor the plates to make one"
    log_once("turret_short", cid, "fill", SHORT_LOG_TICKS, string.format(text, turret.unit_number, p.x, p.y))
    return
  end
  local r = ledger.submit_task(cid, {
    { type = "ensure_item", item = ArmsKept.AMMO, count = count, arms = true },
    { type = "insert", x = p.x, y = p.y, entity = turret.name, item = ArmsKept.AMMO, count = count },
  }, "upkeep", Carry.ARMS_PRIORITY)
  if not r.task_id then
    log("[ai-companion] upkeep turret: the fill not submitted: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.turret[cid] = r.task_id, turret.unit_number
end

-- Whether `e` can arm a turret now: she holds a magazine free beyond her own arms -- what her open
-- fill (`s`: the part's record, nil: none yet) holds reserved is for that -- or can hand-craft one from
-- what she holds.
local function can_arm(e, s)
  local cid, c = R.cid_of(e), { entity = e }
  local open = s and storage.tasks[s.tasks[cid]]
  local spare = e.get_main_inventory() and own_free(cid, c, ArmsKept.AMMO, open) or 0
  return spare > ArmsKept.kept(c, ArmsKept.AMMO) or e.get_craftable_count(ArmsKept.AMMO) > 0
end

-- Whether a turret of `e`'s force on its surface wants a fill she can give now: an open fill task
-- of any companion, or a turret of the base no belt feeds (the last scan's s.belted), not held off
-- after a failed fill, holding under LOW_SHARE of KEEP -- the other upkeep fills rank below the arms
-- then (upkeep_lab_fill). With no magazine
-- she holds or can craft, no fill goes, and nothing yields to one that cannot.
function M.any_dry(e)
  local s = storage.upkeep and storage.upkeep.turret
  if not can_arm(e, s) then
    return false
  end
  if s and next(s.tasks) then
    return true
  end
  local fed, off = s and s.belted or {}, s and s.backoff
  local fights = ClearingTurrets.units()
  for _, turret in ipairs(base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })) do
    if not fed[turret.unit_number] and wants_fill(off, turret, fights) then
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
  return Part.has_tasks("turret", cid)
end

-- Upkeep switched off: her open task cancelled unless being acted on (its record then kept until
-- it ended).
function M.stop(cid, acting)
  local s = M.init()
  if Part.cancel_or_forget(s.tasks, cid, acting, Part.SWITCHED_OFF) then
    s.turret[cid] = nil
  end
end

return M
