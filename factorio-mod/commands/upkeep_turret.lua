-- The ammo upkeep of her force's gun turrets (factorio-ai docs/combat.md 3.6; P4 hand feeding:
-- the mod's upkeep fills each turret by hand until a belt of magazines reaches it). Called by the
-- upkeep's scan (commands/upkeep.lua) every SCAN_TICKS for a companion with upkeep on.
--
-- Why: a turret with no ammo does not defend the base -- what the turrets fire is the mod's to
-- keep, Python only places them. A plain magazine hardly hurts a unit whose resistance swallows its shot:
-- the turrets that face such units fire the stronger one as soon as it can be had.
-- What:
-- - scan(cid, c, acting, log_once): with no open fill of hers, the turret of her force on her
--   surface nearest to her holding under LOW_SHARE of KEEP magazines and not taken by another
--   companion's task nor held off gets ONE task of the upkeep's kind: an ensure_item of the
--   magazines it lacks, or as many of them as can be had now (fill_count), and an insert of them, at
--   upkeep_carry.ARMS_PRIORITY (above every build: armed first) -- with `arms`: at that rank it never
--   waits for a furnace, which would hold the builds behind it (P2, P4). With none to be had now
--   nothing is submitted, logged with [WHY], and the next scan looks again: a shortage is no failure
--   of the turret and holds it off for no time once magazines or plates are back (P28);
-- - which magazine a low turret gets: the one the side it stands at asks for (guard_need.facing) once a
--   whole KEEP of it can be had, or whatever can be had to one that fires it already; else the kind that
--   leaves it the most rounds -- never fewer than it holds, and never none while any kind can be had;
-- - with no turret low, one that holds another kind than the stronger its side asks for is loaded anew
--   with a whole KEEP (the insert's `swap`: what it held goes to her, for the next turret), the side that
--   needs the most turrets with the rounds in them first, the nearest of them first. It fires meanwhile,
--   and those rounds take her hands long to make: such a task ranks below the builds
--   (upkeep_carry.PRIORITY), and one not begun gives way to a turret that runs low;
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
--   the controller through fac_companions.watch); asked_magazines(): what of them only a clearing
--   asks, {[tostring(cid)] = count} (arms_keep.asked_beyond); stronger_magazines(): {[item] = count} of
--   the hand fill of the unfed turrets whose side asks for a stronger kind already unlocked (the same
--   demand: made by a machine, not by her hands);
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
local AtHand = require("commands.arms_at_hand")
local ArmsKept = require("commands.arms_kept")
local GuardNeed = require("commands.guard_need")
local Feeds = require("commands.upkeep_feeds")
local links = require("commands.machine_links")
local ClearingTurrets = require("commands.clearing_turrets")
local R = require("commands.reservations")
local Policy = require("commands.hand_craft_policy")
local Fit = require("commands.recipe_fit")
local tools = require("commands.combat_tools")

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

-- Whether `turret` holds under LOW_SHARE of KEEP.
local function is_low(turret)
  return (ArmsKept.loaded(turret)) < M.LOW_SHARE * M.KEEP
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
-- else one search round it (none found: not searched again for FEEDER_SEARCH_TICKS).
local function feeder(s, turret)
  local unit = turret.unit_number
  local known = s.feeder[unit] or {}
  local cached = known.entity
  if cached and cached.valid and links.drops_into(cached, turret) then
    return cached
  end
  if known.searched and game.tick - known.searched < FEEDER_SEARCH_TICKS then
    return nil
  end
  for _, source in ipairs(links.into(turret)) do
    if source.type == "inserter" then -- (a drill may drop into it too: no ammo comes from that)
      s.feeder[unit] = { entity = source }
      return source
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
  local belt = links.source_of(inserter)
  return belt ~= nil and Feeds.BELT_TYPES[belt.type] ~= nil and carries_ammo(belt)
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
      local ticks = Part.hold_off(s.backoff, unit, t.cause, c.entity)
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

-- Whether `turret` is the upkeep's to fill, whoever feeds it: not a fight's own (`fights`:
-- clearing_turrets.units), not held off after a failed fill (`off`: the back-off book).
local function is_mine(off, turret, fights)
  local unit = turret.unit_number
  return not fights[unit] and not BackOff.held(off, unit)
end

-- Whether `turret` wants a fill: the upkeep's (is_mine), holding under LOW_SHARE of KEEP.
local function wants_fill(off, turret, fights)
  return is_mine(off, turret, fights) and is_low(turret)
end

-- The turrets on her surface she may fill now, the nearest first: the upkeep's, fed by no belt, no other's
-- task's; the books of turrets no longer standing there dropped.
local function fillable(s, cid, c)
  local e = c.entity
  local busy = taken(s, cid, e)
  local turrets = base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })
  forget_gone(s, turrets)
  local fights = ClearingTurrets.units()
  local out = {}
  for _, turret in ipairs(turrets) do
    local fed = belted(s, turret) -- (every turret: kept_magazines counts the unfed ones)
    if not fed and not busy[turret.unit_number] and is_mine(s.backoff, turret, fights) then
      out[#out + 1] = turret
    end
  end
  local function gap(turret)
    return (turret.position.x - e.position.x) ^ 2 + (turret.position.y - e.position.y) ^ 2
  end
  table.sort(out, function(a, b)
    return gap(a) < gap(b) or (gap(a) == gap(b) and a.unit_number < b.unit_number)
  end)
  return out
end

local to_be_had

-- The `magazine`s her hands make now for a fill at `rank` of what is at hand; none while the hand-craft
-- rule lets them wait for a starving production's plates (P3).
local function craftable(cid, c, magazine, rank)
  local recipe = c.entity.force.recipes[magazine]
  if not (recipe and recipe.enabled) or Policy.reason(magazine) == "waits" then
    return 0
  end
  local crafts = math.huge
  for _, ingredient in pairs(recipe.ingredients) do
    local name, amount = ingredient.name, ingredient.amount
    local ready = ArmsKept.is_ammo(name) and to_be_had(cid, c, name, math.huge, rank)
      or AtHand.at_hand(cid, c, name, amount, rank)
    crafts = math.min(crafts, math.floor(ready / amount))
  end
  return crafts * Fit.yield_of(recipe, magazine)
end

-- How many of `lack` `magazine`s can be had now for a fill at `rank` beyond her own arms (P28), 0 for none.
to_be_had = function(cid, c, magazine, lack, rank)
  local ready = AtHand.at_hand(cid, c, magazine, 1, rank) - ArmsKept.kept(c, magazine)
  if ready < lack then
    ready = ready + craftable(cid, c, magazine, rank)
  end
  return math.max(0, math.min(lack, ready))
end

-- The magazine the side of `turret` asks for (module header), and how many turrets it needs with the
-- rounds `turret` holds.
local function asked_at(turret)
  local _, loaded = ArmsKept.loaded(turret)
  local need = GuardNeed.facing(turret.surface, turret.position, loaded)
  return need.magazine or ArmsKept.AMMO, need.turrets
end

-- What `turret`, low on magazines, gets now (module header): the magazine and how many, 0 for none.
local function fill_of(cid, c, turret)
  local count, loaded = ArmsKept.loaded(turret)
  local asked, kind, most, gets = asked_at(turret), ArmsKept.AMMO, count, 0
  for _, magazine in ipairs(ArmsKept.MAGAZINES) do
    local has = loaded == magazine and count or 0
    local ready = to_be_had(cid, c, magazine, M.KEEP - has, Carry.ARMS_PRIORITY)
    if magazine == asked and ready > 0 and has + ready >= (loaded == asked and 1 or M.KEEP) then
      return magazine, ready
    end
    if has + ready > most then
      kind, most, gets = magazine, has + ready, ready
    end
  end
  return kind, gets
end

-- Of `turrets` the one to be loaded with `magazine`, which its side asks for and it does not hold
-- (module header), or nil.
local function first_without(turrets, magazine)
  local first, most = nil, -1
  for _, turret in ipairs(turrets) do
    local _, loaded = ArmsKept.loaded(turret)
    local asked, needs = asked_at(turret)
    if loaded ~= magazine and asked == magazine and needs > most then
      first, most = turret, needs
    end
  end
  return first
end

-- The turret of `turrets` to be loaded anew now and its magazine (module header), or nil.
local function to_load_anew(cid, c, turrets)
  for rank = #ArmsKept.MAGAZINES, 2, -1 do
    local magazine = ArmsKept.MAGAZINES[rank]
    if tools.enabled(c.entity.force, magazine)
      and to_be_had(cid, c, magazine, M.KEEP, Carry.PRIORITY) == M.KEEP then
      local turret = first_without(turrets, magazine)
      if turret then
        return turret, magazine
      end
    end
  end
  return nil
end

-- The nearest low one of `turrets` (the nearest first), or nil.
local function nearest_low(turrets)
  for _, turret in ipairs(turrets) do
    if is_low(turret) then
      return turret
    end
  end
  return nil
end

-- Whether the open fill `t` loads a turret anew that fires meanwhile (its rank says so; nil: an older
-- save's, for a low one).
local function loads_anew(t)
  return t.priority ~= nil and t.priority < Carry.ARMS_PRIORITY
end

-- Whether her open fill `t`, if any, leaves the turret `low` to a fill now: one that loads another anew
-- and is not begun is cancelled for it.
local function gives_way(s, cid, t, low, acting)
  if not t then
    return true
  end
  return low ~= nil and loads_anew(t) and Part.cancel_or_forget(s.tasks, cid, acting, "a turret runs low")
end

-- The fill of `turret`, `count` of `magazine`, submitted at `rank` and booked; a refused one logged.
local function submit(s, cid, turret, magazine, count, rank)
  local p = turret.position
  local fill = { type = "insert", x = p.x, y = p.y, entity = turret.name, item = magazine, count = count }
  local holds, loaded = ArmsKept.loaded(turret)
  fill.swap = holds > 0 and loaded ~= magazine or nil
  local r = ledger.submit_task(cid, {
    { type = "ensure_item", item = magazine, count = count, arms = true },
    fill,
  }, "upkeep", rank)
  if not r.task_id then
    log("[ai-companion] upkeep turret: the fill not submitted: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.turret[cid] = r.task_id, turret.unit_number
end

-- The fill scan of one companion (module header).
function M.scan(cid, c, acting, log_once)
  local s = M.init()
  local open = prune(s, cid, c)
  if open and not loads_anew(open) or not tools.enabled(c.entity.force, ArmsKept.AMMO) then
    return
  end
  local turrets = fillable(s, cid, c)
  local low = nearest_low(turrets)
  if #turrets == 0 or not gives_way(s, cid, open, low, acting) then
    return
  end
  if not low then
    local turret, magazine = to_load_anew(cid, c, turrets)
    if turret then
      submit(s, cid, turret, magazine, M.KEEP, Carry.PRIORITY)
    end
    return
  end
  local magazine, count = fill_of(cid, c, low)
  if count > 0 then
    submit(s, cid, low, magazine, count, Carry.ARMS_PRIORITY)
    return
  end
  local text = "[WHY] upkeep turret: turret %d at (%.1f,%.1f) waits: no magazine to be had now, "
    .. "nor the plates to make one"
  local told = string.format(text, low.unit_number, low.position.x, low.position.y)
  log_once("turret_short", cid, "fill", SHORT_LOG_TICKS, told)
end

-- Whether `e` can arm a turret now: she holds a magazine of any kind free beyond her own arms -- what her
-- open fill (`s`: the part's record, nil: none yet) holds reserved is for that -- or can hand-craft one
-- from what she holds.
local function can_arm(e, s)
  local cid, c = R.cid_of(e), { entity = e }
  local open = s and storage.tasks[s.tasks[cid]]
  for _, magazine in ipairs(e.get_main_inventory() and ArmsKept.MAGAZINES or {}) do
    if AtHand.own_free(cid, c, magazine, open) > ArmsKept.kept(c, magazine) then
      return true
    end
  end
  return e.get_craftable_count(ArmsKept.AMMO) > 0
end

-- Whether a companion's open task fills a low turret (`tasks`: the part's book).
local function low_one_filled(tasks)
  for _, id in pairs(tasks) do
    local t = storage.tasks[id]
    if t and not loads_anew(t) then
      return true
    end
  end
  return false
end

-- Whether a turret of `e`'s force on its surface wants a fill she can give now: any companion's open
-- fill of a low one, or a turret of the base no belt feeds (the last scan's s.belted), not held off
-- after a failed fill, holding under LOW_SHARE of KEEP -- the other upkeep fills rank below the arms
-- then (upkeep_lab_fill); a turret loaded anew fires meanwhile and is none. With no magazine she holds
-- or can craft, no fill goes, and nothing yields to one that cannot.
function M.any_dry(e)
  local s = storage.upkeep and storage.upkeep.turret
  if not can_arm(e, s) then
    return false
  end
  if s and low_one_filled(s.tasks) then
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

-- Every gun turret on the companions' surfaces her hands fill: no fight's own, fed by no belt (the last
-- scan's s.belted).
local function hand_filled()
  local surfaces, out = {}, {}
  for _, c in pairs(storage.companions or {}) do
    local e = c.entity
    if e and e.valid then
      surfaces[e.surface.index] = e
    end
  end
  local fed = storage.upkeep and storage.upkeep.turret and storage.upkeep.turret.belted or {}
  local fights = ClearingTurrets.units()
  for _, e in pairs(surfaces) do
    for _, turret in ipairs(base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })) do
      if not fed[turret.unit_number] and not fights[turret.unit_number] then
        out[#out + 1] = turret
      end
    end
  end
  return out
end

-- The magazines the base keeps, read only: every companion's keep (arms_keep.known) and the fill of
-- every hand-filled turret -- the production plan's demand for them and the magazine store's size
-- (factorio-ai P25, P27, P9; remote fac_companions.watch).
function M.kept_magazines()
  local n = M.KEEP * #hand_filled()
  for _, c in pairs(storage.companions or {}) do
    if c.entity and c.entity.valid then
      n = n + ArmsKeep.known(c, Carry.KEEP[ArmsKept.AMMO])
    end
  end
  return n
end

function M.stronger_magazines()
  local out = {}
  for _, turret in ipairs(hand_filled()) do
    local magazine = asked_at(turret)
    if magazine ~= ArmsKept.AMMO and tools.enabled(turret.force, magazine) then
      out[magazine] = (out[magazine] or 0) + M.KEEP
    end
  end
  return out
end

function M.asked_magazines()
  local asked = {}
  for cid, c in pairs(storage.companions or {}) do
    if c.entity and c.entity.valid then
      asked[tostring(cid)] = ArmsKeep.asked_beyond(c, Carry.KEEP[ArmsKept.AMMO])
    end
  end
  return asked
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
