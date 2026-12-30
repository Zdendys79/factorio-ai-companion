-- The ammo upkeep of her force's gun turrets (factorio-ai docs/combat.md 3.6; P4 hand feeding:
-- the mod's upkeep fills each turret by hand until a belt of magazines reaches it). Called by the
-- upkeep's scan (commands/upkeep.lua) every SCAN_TICKS for a companion with upkeep on.
--
-- Why: a turret with no ammo does not defend the base -- what the turrets fire is the mod's to
-- keep, Python only places them. A plain magazine hardly hurts a unit whose resistance swallows its shot:
-- the turrets that face such units fire the stronger one as soon as it can be had.
-- What:
-- - scan(cid, c, acting, log_once): with no open fill of hers, the turret of her force on her surface
--   nearest to her of the emptiest that hold under LOW_SHARE of KEEP magazines, not taken by
--   another companion's task nor held off, gets ONE task of the upkeep's kind: an ensure_item of
--   the magazines it lacks, or as many as can be had now (fill_of), and an insert of them -- with
--   `arms`: it never waits for a furnace. With none to be had now nothing is submitted, logged with
--   [WHY], and the next scan looks again: a shortage is no failure of the turret and holds it off for no
--   time once magazines or plates are back (P28);
-- - a turret of hers to fill that holds no magazine is told as a fault in play at each scan until it holds
--   one: it is set down loaded (task_pool_place.lua), so none should ever stand so;
-- - that fill's rank (rank_now): while an attack hits her surface (attack_hot.hot)
--   upkeep_carry.ARMS_PRIORITY, above every build, and it gives her to nobody; with no attack the one law
--   of the upkeep's needs by the emptiest turret she may fill (upkeep_need.priority_of: half of KEEP ranks as
--   half the time left of any other, 3 magazines above the ores' first lines), its craft going on in her
--   queue while she builds (`yields`: P2, P3). Every scan judges an open fill anew (judge_open); one whose
--   turret is not hers to fill, or still fires while another is empty, ends unless she is at it (why_ended);
-- - an empty turret goes before what a companion has for a nest (arms_kept.kept) and, its first load alone,
--   before the hand-craft rule's "waits" of the magazines (the step's `keep`: of the magazine it asks alone,
--   the ones that one is crafted of are taken as they lie there; arms_at_hand leaves what the dead plate's
--   restart takes): it guards nothing until then;
-- - which magazine a low turret gets: the one the sides it guards are reckoned with (base_fronts.asked_at)
--   once a whole KEEP of it can be had, or whatever can be had to one that fires it already; else the kind
--   that leaves it the most rounds -- never fewer than it holds, and never none while any kind can be had;
-- - with no turret low, one that holds a weaker kind than the one its side asks for is loaded anew
--   with a whole KEEP (the insert's `swap`: what it held goes to her, for the next turret), the side that
--   needs the most turrets with the rounds in them first, the nearest of them first. It fires meanwhile,
--   and those rounds take her hands long to make: such a task ranks below the builds
--   (upkeep_carry.PRIORITY), and one not begun gives way to a turret that runs low;
-- - a task that failed holds its turret off (upkeep_part.hold_off; one merely short of plates by its
--   SHORT_RULE), logged with [WHY];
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
local Carry = require("commands.upkeep_carry")
local ArmsKeep = require("commands.arms_keep")
local AtHand = require("commands.arms_at_hand")
local ArmsKept = require("commands.arms_kept")
local faults = require("commands.faults")
local BaseFronts = require("commands.base_fronts")
local belt_contents = require("commands.belt_contents")
local Feeds = require("commands.upkeep_feeds")
local links = require("commands.machine_links")
local ClearingTurrets = require("commands.clearing_turrets")
local R = require("commands.reservations")
local Gathered = require("commands.task_pool_ensure_gathered")
local step_cause = require("commands.step_cause")
local attack_hot = require("commands.attack_hot")
local Need = require("commands.upkeep_need")
local task_book = require("commands.task_book")
local tools = require("commands.combat_tools")
local Lend = require("commands.upkeep_turret_lend")
local Reach = require("commands.upkeep_turret_reach")

local M = {}

M.KEEP = 20 -- magazines a turret is filled to (docs/combat.md 3.6)
M.LOW_SHARE = 0.5 -- under this share of KEEP: a fill
-- the next wave empties a turret with this few: it ranks as an empty one, still below what an attack asks
local LAST_MAGAZINES = 2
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
  return belt ~= nil and Feeds.BELT_TYPES[belt.type] ~= nil and belt_contents.carries(belt, ArmsKept.AMMO)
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
      local rule = step_cause.merely_short(t.cause) and Part.SHORT_RULE or nil
      local ticks = Part.hold_off(s.backoff, unit, t.cause, c.entity, rule)
      local text = "[ai-companion] [WHY] upkeep turret: the fill of turret %d failed (%s), held off %d ticks"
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
  local busy = taken(s, cid)
  local turrets = base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })
  forget_gone(s, turrets)
  local fights, out = ClearingTurrets.units(), {}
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

-- The magazine the side of `turret` asks for (module header), and how many turrets it needs with the
-- rounds `turret` holds.
local function asked_at(turret)
  local _, loaded = ArmsKept.loaded(turret)
  local need = BaseFronts.asked_at(turret.surface, turret.position, loaded)
  return need.magazine or ArmsKept.AMMO, need.turrets or 0
end

-- Why: ranked above the builds with its last magazine alone, a load waited up to 90,000 ticks in her hands
-- and the turret stood empty in the next wave (factorio-ai P28). What: the rank of a fill of one of
-- `turrets` now (module header; `attacked`: an attack hits).
local function rank_now(turrets, attacked)
  if attacked then
    return Carry.ARMS_PRIORITY
  end
  local rank = Need.MIN_P
  for _, turret in ipairs(turrets) do
    local holds = math.max(LAST_MAGAZINES, (ArmsKept.loaded(turret)))
    rank = math.max(rank, Need.priority_of(holds, M.KEEP, 0) or rank)
  end
  return rank
end

-- What `turret`, low on magazines, gets now at `rank` (module header): the magazine and how many, 0 for none.
local function fill_of(cid, c, turret, rank)
  local count, loaded = ArmsKept.loaded(turret)
  local asked, kind, most, gets = asked_at(turret), ArmsKept.AMMO, count, 0
  local fill = { cid = cid, c = c, rank = rank, steps = ArmsKept.fill_steps(turret) }
  for _, magazine in ipairs(ArmsKept.MAGAZINES) do
    local has = loaded == magazine and count or 0
    local ready = Reach.to_be_had(fill, magazine, M.KEEP - has, count == 0)
    if magazine == asked and ready > 0 and has + ready >= (loaded == asked and 1 or M.KEEP) then
      return magazine, ready
    end
    if has + ready > most then
      kind, most, gets = magazine, has + ready, ready
    end
  end
  return kind, gets
end

-- Why: magazines a build only keeps for later are no reason to craft a load for minutes. What: those the
-- `fill` {cid, c, rank, steps} of an empty turret lacks (`lack`) lent by her builds below it
-- (upkeep_turret_lend), of the first of `kinds` that makes it whole, else of the one it gets the most of --
-- none where her own arms would keep them all: the build would only take them back. Returns the magazine lent
-- and how many the fill gets of it, nil for none.
local function borrow(fill, lack, kinds)
  local best, most, lies, lent = nil, 0, 0, 0
  for _, magazine in ipairs(kinds) do
    local ready, lendable = Reach.lies_ready(fill, magazine), Lend.lendable(fill.cid, magazine, fill.rank)
    local gets = math.min(lack, ready + lendable)
    if gets > most then
      best, most, lies, lent = magazine, gets, ready, lendable
    end
  end
  if lent == 0 or Lend.lend(fill.cid, best, lack - lies, fill.rank) == 0 then
    return nil
  end
  return best, most
end

-- Of `turrets` the one to be loaded with `magazine`, which its side asks for and is stronger than what it
-- holds (module header), or nil.
local function first_without(turrets, magazine)
  local first, most = nil, -1
  for _, turret in ipairs(turrets) do
    local _, loaded = ArmsKept.loaded(turret)
    local asked, needs = asked_at(turret)
    local weaker = loaded ~= magazine and ArmsKept.stronger(loaded, magazine) == magazine
    if weaker and asked == magazine and needs > most then
      first, most = turret, needs
    end
  end
  return first
end

-- The turret of `turrets`, none of them low, to be loaded anew now and its magazine (module header), or nil.
local function to_load_anew(cid, c, turrets)
  local fill = { cid = cid, c = c, rank = Carry.PRIORITY, steps = ArmsKept.fill_steps(turrets[1]) }
  for rank = #ArmsKept.MAGAZINES, 2, -1 do
    local magazine = ArmsKept.MAGAZINES[rank]
    if tools.enabled(c.entity.force, magazine)
      and Reach.to_be_had(fill, magazine, M.KEEP, false) == M.KEEP then
      local turret = first_without(turrets, magazine)
      if turret then
        return turret, magazine
      end
    end
  end
  return nil
end

-- The one of `turrets` (nearest first) to fill first, the one its rank goes by (rank_now): the emptiest of
-- the low ones, the nearest of those alike, or nil.
local function first_low(turrets)
  local low, least = nil, M.LOW_SHARE * M.KEEP
  for _, turret in ipairs(turrets) do
    local holds = ArmsKept.loaded(turret)
    if holds < least then
      low, least = turret, holds
    end
  end
  return low
end

-- Whether the open fill `t` loads anew a turret that fires (its rank says so: below every need).
local function loads_anew(t)
  return t.priority < Need.MIN_P
end

-- What the steps `gather` and `fill` of a turret's fill tell of now: whether its craft gives her to other
-- work (`yields`; `attacked`: an attack hits, then not), and whether the turret holds nothing (`holds`: its
-- magazines).
local function tell_steps(gather, fill, holds, attacked)
  gather.yields = not attacked
  fill.empty = holds == 0 or nil
  gather.keep = fill.empty
end

-- The open fill `t` of `turret` judged by what `turrets` hold now (module header).
local function judge_open(t, turret, turrets, attacked)
  tell_steps(t.steps[1], t.steps[2], ArmsKept.loaded(turret), attacked)
  local rank = rank_now(turrets, attacked)
  if t.priority == rank then
    return
  end
  t.priority = rank
  task_book.unpark(t) -- (it waits for the crafts of others no more)
  R.look_again()
end

-- Why: she has one fill open at a time, so one that serves nothing, or can wait, keeps her from an empty
-- turret. What: why the open fill `t` of `turret` (nil: not hers to fill now) ends for `low`, or nil.
local function why_ended(t, turret, low)
  if not turret then
    return "its turret is gone, fed by its belt or not hers to fill"
  end
  if loads_anew(t) then
    return low and "a turret runs low"
  end
  return low and ArmsKept.loaded(low) == 0 and ArmsKept.loaded(turret) > 0 and "another turret stands empty"
end

-- Whether her open fill `t` goes on, judged by what `turrets` hold now (module header).
local function goes_on(s, cid, c, t, turrets, low, acting, attacked)
  local turret
  for _, one in ipairs(turrets) do
    turret = one.unit_number == s.turret[cid] and one or turret
  end
  local why = why_ended(t, turret, low)
  if why and Part.cancel_or_forget(s.tasks, cid, acting, why) then
    s.turret[cid] = nil
    return false
  end
  if turret and not loads_anew(t) then
    judge_open(t, turret, turrets, attacked)
    if t.steps[2].empty then
      local magazine = t.steps[2].item
      local fill = { cid = cid, c = c, rank = t.priority, steps = ArmsKept.fill_steps(turret) }
      borrow(fill, Gathered.open_needs(t)[magazine] or 0, { magazine })
    end
  end
  return true
end

-- The fill of `turret`, `count` of `magazine`, submitted at `rank` and booked (`attacked`: an attack hits);
-- a refused one logged.
local function submit(s, cid, turret, magazine, count, rank, attacked)
  local p = turret.position
  local fill = { type = "insert", x = p.x, y = p.y, entity = turret.name, item = magazine, count = count }
  local holds, loaded = ArmsKept.loaded(turret)
  fill.swap = holds > 0 and loaded ~= magazine or nil
  local gather = { type = "ensure_item", item = magazine, count = count, arms = true }
  tell_steps(gather, fill, holds, attacked)
  local r = ledger.submit_task(cid, { gather, fill }, "upkeep", rank)
  if not r.task_id then
    log("[ai-companion] upkeep turret: the fill not submitted: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.turret[cid] = r.task_id, turret.unit_number
end

-- Each of `turrets` with no magazine told (module header).
local function tell_empty(turrets)
  for _, turret in ipairs(turrets) do
    if ArmsKept.loaded(turret) == 0 then
      local at = string.format("(%.1f,%.1f)", turret.position.x, turret.position.y)
      faults.play_fault("the turret at " .. at .. " stands with no magazine", "turret_empty")
    end
  end
end

-- The fill scan of one companion (module header).
function M.scan(cid, c, acting, log_once)
  local s = M.init()
  local open = prune(s, cid, c)
  local attacked = attack_hot.hot(c.entity.surface.index) ~= nil
  if not tools.enabled(c.entity.force, ArmsKept.AMMO) then
    return
  end
  local turrets = fillable(s, cid, c)
  tell_empty(turrets)
  local low = first_low(turrets)
  if open and goes_on(s, cid, c, open, turrets, low, acting, attacked) or #turrets == 0 then
    return
  end
  if not low then
    local turret, magazine = to_load_anew(cid, c, turrets)
    if turret then
      submit(s, cid, turret, magazine, M.KEEP, Carry.PRIORITY, attacked)
    end
    return
  end
  local rank = rank_now(turrets, attacked)
  local magazine, count
  if ArmsKept.loaded(low) == 0 then
    local fill = { cid = cid, c = c, rank = rank, steps = ArmsKept.fill_steps(low) }
    magazine, count = borrow(fill, M.KEEP, { asked_at(low), ArmsKept.AMMO })
  end
  if not magazine then -- (what is lent goes in before a stronger kind is crafted: empty, it guards nothing)
    magazine, count = fill_of(cid, c, low, rank)
  end
  if count > 0 then
    submit(s, cid, low, magazine, count, rank, attacked)
    return
  end
  local text, p = "[WHY] upkeep turret: turret %d at (%.1f,%.1f) waits: no magazine or plates", low.position
  log_once("turret_short", cid, "fill", SHORT_LOG_TICKS, string.format(text, low.unit_number, p.x, p.y))
end

-- Whether `e` can give the fill `steps` (arms_kept.fill_steps) a magazine now: she holds one of any kind free
-- beyond her own arms -- what her open fill (`s`: the part's record, nil: none yet) holds reserved is for
-- that -- or can hand-craft one from what she holds.
local function can_arm(e, s, steps)
  local cid, c = R.cid_of(e), { entity = e }
  local open = s and storage.tasks[s.tasks[cid]]
  for _, magazine in ipairs(e.get_main_inventory() and ArmsKept.MAGAZINES or {}) do
    if AtHand.own_free(cid, c, magazine, open) > ArmsKept.kept(c, magazine, steps) then
      return true
    end
  end
  return e.get_craftable_count(ArmsKept.AMMO) > 0
end

-- The steps of a companion's open fill of a low turret (`tasks`: the part's book), or nil.
local function low_fill(tasks)
  for _, id in pairs(tasks) do
    local t = storage.tasks[id]
    if t and not loads_anew(t) then
      return t.steps
    end
  end
  return nil
end

-- Whether a turret of `e`'s force on its surface wants a fill she can give now: any companion's open
-- fill of a low one, or a turret of the base no belt feeds (the last scan's s.belted), not held off
-- after a failed fill, holding under LOW_SHARE of KEEP -- the other upkeep fills rank below the arms
-- then (upkeep_lab_fill); a turret loaded anew fires meanwhile and is none. With no magazine she holds
-- or can craft, no fill goes, and nothing yields to one that cannot.
function M.any_dry(e)
  local s = storage.upkeep and storage.upkeep.turret
  local open = s and low_fill(s.tasks)
  if open and can_arm(e, s, open) then
    return true
  end
  local fed, off = s and s.belted or {}, s and s.backoff
  local fights = ClearingTurrets.units()
  for _, turret in ipairs(base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })) do
    if
      not fed[turret.unit_number]
      and wants_fill(off, turret, fights)
      and can_arm(e, s, ArmsKept.fill_steps(turret))
    then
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
