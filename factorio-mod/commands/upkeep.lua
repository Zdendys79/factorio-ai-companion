-- Nyara's own fuel upkeep (Zdendys's architecture, factorio-ai docs/architecture_roles.md):
-- the routine upkeep is the mod's, never the controller's. Python never says "this
-- furnace is hungry, put coal in" -- the mod knows it, and such a task rises in her
-- queue the less fuel the burner has left.
--
-- Every SCAN_TICKS, for each companion with upkeep on (/fac_upkeep <id> on), every
-- player burner (furnace, mining drill, boiler, burner inserter) within SCAN_RADIUS of
-- her:
-- - a burner inserter: one that picks up a fuel feeds itself (live: it keeps ~1 item)
--   and is left alone until it stands without fuel at two scans in a row (a drained
--   one never restarts by itself) -- then served by hand, named underfed; any other one
--   is served by its fuel time like an unfed burner (the rules below are the others');
-- - Zdendys 2026-11-09 (docs/architecture_roles.md Decided 5): a burner is fuelled by
--   hand once its fuel is low -- its slot at half a stack or less (upkeep_need
--   FUEL_SKIP_SHARE) or its fuel lasting under 5 minutes (FUEL_LOW_S), whichever comes
--   first -- and then filled to full, the whole room of its slot;
-- - t = the seconds its fuel lasts at its full consumption (the burning fuel's energy
--   left + its fuel slot's); its target = min(TARGET_S, what a full slot lasts) (a
--   boiler's full slot lasts ~111 s); p = log2(target / max(1, t)) -- a production's
--   shortage in TIME left, the priority by its reciprocal (Zdendys), at least MIN_P
--   (a half slot can last far longer than the target -- a task still, the lowest);
-- - its output's fill lowers the part above 1: p' = 1 + (p - 1) x (1 - 0.9 x fill)
--   (products piling up need the supply less; a full output still leaves a little);
-- - a mined-out drill or a furnace with nothing to smelt needs no fuel now -- skipped;
-- - what feeds it (commands/upkeep_feeds.lua): a supply line of its own (an inserter
--   from a belt or a chest a fuel line fills, a fuel-mining drill -- a coal pair's
--   drills feed each other; an inserter from an ore belt or a plate buffer is none)
--   means it is not hers to serve by hand while one of its sources supplies it
--   (working, at low power too, or waiting for room in it -- an inserter keeps a
--   burner at 5 fuel items, a boiler's ~12 s, so its seconds left tell nothing) and its
--   fuel slot holds at least LINE_MIN_ITEMS (4); a supply line delivering nothing at
--   two scans in a row (an empty belt, a partner drill without fuel, a slot under 4)
--   makes it hers like an unfed one once its fuel lasts under LINE_DRY_S (a sparse
--   belt is slow, not dead), named underfed, logged once per UNDERFED_LOG_TICKS;
-- - a fuel chest an inserter feeds it from, supplied by nothing (Zdendys: she supplies
--   a production or a chest no belt with that material reaches yet), is what she fills
--   (Zdendys 2026-11-09: kept at 4 stacks at least, a task now and then -- found through
--   its burners, kept in a book and judged at every scan: commands/upkeep_chests.lua,
--   upkeep_need.chest_need); a burner of it under FED_DRY_S with no inserter from its
--   chest supplying it at two scans in a row is served by hand too (underfed when the
--   chest has fuel: its inserter does not deliver; one waiting only for the slot to
--   empty -- the chest's wood does not fit the slot's coal -- counts as supplying);
-- - a burner's or a fuel chest's need makes an upkeep task: one fuel step at the
--   burner (an insert step at a fuel chest) with the fuel and the amount
--   upkeep_batch.choose picks (a burner's coal to full, a fuel chest's up to 4 stacks,
--   capped by her free coal above COAL_FLOOR; none she has free coal for are "short" --
--   upkeep_batch.short_entry: what the fetch is to get), priority p' (kept up to date
--   each scan; the task pool's scheduler ranks it with every other task's step by
--   p' ^ (1 / (distance + 1)) -- it may come between a
--   build's steps). A burner given less than its room is marked filling (FILLING_KEEP_
--   TICKS at most): fuelled on past the low mark until full. What feeds a burner whose
--   fuel is not urgent (TARGET_S / 2 or more left) is read again only after
--   FEEDS_RECHECK_TICKS (every line-fed burner passes the low gate; a chest-fed one's
--   chest is kept with it and judged at every scan).
-- At most MAX_TASKS upkeep tasks per companion, the highest p' (nearer first on a tie;
-- one is replaced only by a need REPLACE_MARGIN higher, so ties do not churn); none
-- with coal submitted while another task waits for coal (its need comes first). A task
-- no longer needed (and not being acted on) is cancelled quietly; ended upkeep tasks
-- are removed from storage.tasks (nothing polls them). Coal comes from her inventory;
-- burners she has no free coal for are listed as "short" in the status and logged, and
-- getting the coal is an action of its own (commands/upkeep_fetch.lua: a coal store --
-- a coal drill's chest too -- or, while no drill with a chest can be had, mining).
local u = require("commands.init")
local R = require("commands.reservations")
local ledger = require("commands.task_pool_ledger")
local F = require("commands.upkeep_feeds")
local Fetch = require("commands.upkeep_fetch")
local N = require("commands.upkeep_need")
local B = require("commands.upkeep_batch")
local Feed = require("commands.upkeep_feed")
local Stock = require("commands.upkeep_stock")
local Surplus = require("commands.upkeep_surplus")
local Relief = require("commands.upkeep_relief")
local Regs = require("commands.upkeep_feed_regs")
local Chests = require("commands.upkeep_chests")
local Logs = require("commands.upkeep_logs")
local Hand = require("commands.upkeep_hand")

local M = {}

M.SCAN_TICKS = 120
M.SCAN_RADIUS = N.SCAN_RADIUS
M.TARGET_S = 300 -- the target stock, in seconds of a burner's consumption
M.MAX_TASKS = 3
M.FUEL = "coal"
M.MIN_BATCH = 5 -- coal per upkeep task at least (unless the room is less)
M.COAL_FLOOR = 10 -- free coal she keeps for the other tasks
M.WOOD = "wood"
-- wood she keeps for the builds (small poles); above it her wood is burned first -- the
-- controller's own wood stock cap (factorio-ai opening_targets RAW_MATERIAL_STOCK_CAPS)
M.WOOD_KEEP = 200
-- a chest-fed burner under this many seconds of fuel, no inserter from its chest
-- supplying it, is served by hand (a scan plus a walk to a far burner take that long --
-- review: 10 s let it run dry before she arrived)
M.FED_DRY_S = 30
-- a burner on a supply line delivering nothing is hers only under this many seconds of
-- fuel (upkeep_need.lua; a near build's steps still outrank a far upkeep task)
M.LINE_DRY_S = N.LINE_DRY_S
M.REPLACE_MARGIN = 0.5 -- a kept task is replaced only by a need this much higher
local UNDERFED_LOG_TICKS = N.UNDERFED_LOG_TICKS
-- (also how long upkeep_status.lua lists a burner as short)
M.SHORT_LOG_TICKS = 18000
local SHORT_LOG_TICKS = M.SHORT_LOG_TICKS
-- a burner whose upkeep task failed is left out this long, doubled while it repeats
local FAIL_BACKOFF_TICKS = 3600
-- (an inserter only with a burner: a burner inserter -- electric ones have none)
local BURNER_TYPES = { "furnace", "mining-drill", "boiler", "inserter" }
-- what feeds a burner whose fuel is not urgent (TARGET_S / 2 or more left) is read
-- again after this many ticks (review of 0.16.177: since the half-slot rule every
-- line-fed burner -- 5 items -- passes the scan's gate; feeds() is area searches)
M.FEEDS_RECHECK_TICKS = 600
-- a filling mark older than this is dropped (its burner gone or left alone)
local FILLING_KEEP_TICKS = 36000

function M.init()
  -- storage.upkeep = {enabled = {[cid] = true}, tasks = {[cid] = {[key] = task_id}},
  --   last_scan = {[cid] = tick},
  --   backoff = {[cid] = {[key] = {until_tick, n failures in a row}}},
  --   down = {[cid] = {[key] = {first, last, path}: scan ticks its supply delivered
  --   nothing}} (made by the scan), fetch (commands/upkeep_fetch.lua),
  --   logs = {[book] = {[cid] = {[key] = tick logged}}} -- the books underfed, short,
  --   blocked (key "coal": another task waited for coal), noroom; under one table so a
  --   book's name can never be a state field's (review: a "fetch" book's pruning
  --   deleted the fetch task's id),
  --   filling = {[cid] = {[key] = tick}}: a burner (a fuel chest) a task filled less
  --   than full (than 4 stacks; her coal or wood ran short) -- fuelled on past the low
  --   mark until full,
  --   chests = {[cid] = {[chest key] = {chest, burners, tick}}}: the fuel chests she
  --   supplies (found through their burners), their burners read at tick,
  --   feeds_seen = {[cid] = {[key] = {tick, kind, chest}}}: what feeds a burner whose
  --   fuel is not urgent ("other" / "chest" -- its nearest fuel chest -- / "none"), kept
  --   FEEDS_RECHECK_TICKS (a "chest" record without a valid chest -- 0.16.177's first
  --   form -- is dropped)}
  storage.upkeep = storage.upkeep or {}
  storage.upkeep.enabled = storage.upkeep.enabled or {}
  storage.upkeep.tasks = storage.upkeep.tasks or {}
  storage.upkeep.last_scan = storage.upkeep.last_scan or {}
  storage.upkeep.backoff = storage.upkeep.backoff or {}
  storage.upkeep.logs = storage.upkeep.logs or {}
  storage.upkeep.filling = storage.upkeep.filling or {}
  storage.upkeep.feeds_seen = storage.upkeep.feeds_seen or {}
  storage.upkeep.chests = storage.upkeep.chests or {}
  -- (the books of 0.16.154 and before, at the top level: dropped)
  storage.upkeep.underfed, storage.upkeep.short, storage.upkeep.blocked = nil, nil, nil
  -- (the feed's and the stock's books set up -- and migrated -- with it, before any
  -- status read: review)
  Feed.init()
  Stock.init()
  Surplus.init()
  Relief.init()
  Regs.init()
end

-- Whether the burner `e` keeps the hand rescue of a dry supply line: a boiler (the
-- plant's power -- electric drills cannot restart a dead plant) or, until the electric
-- mining drill is researched, a drill mining its own fuel (a burner coal line whose belt
-- ran dry restarts only by hand). Once it is researched such a line is replaced by an
-- electric one (factorio-ai game rule 104), not restarted.
local function restarts_supply(e)
  if e.type == "boiler" then
    return true
  end
  if e.type ~= "mining-drill" then
    return false
  end
  local target = e.mining_target
  if not (target ~= nil and target.valid and target.name == "coal") then
    return false
  end
  local recipe = e.force.recipes["electric-mining-drill"]
  return not (recipe and recipe.enabled)
end

local function key_of(e)
  return string.format("%.1f,%.1f", e.position.x, e.position.y)
end

-- (the need measures live in commands/upkeep_need.lua)

local function fuel_seconds(e)
  return N.fuel_seconds(e, M.FUEL)
end

-- A burner's upkeep need -- its own slot filled (upkeep_need.burner_need); `filling`:
-- a fill that brought less than full goes on past the low mark.
function M.burner_need(e, filling)
  return N.burner_need(e, M.TARGET_S, M.FUEL, filling)
end

-- Whether another active task of the companion still waits for coal: its required
-- steps ahead need more than its own unused reservation (ledger.required_short -- a
-- build plan's fills are best effort, they do not hold the upkeep's coal back;
-- 0.16.173 reviews).
local function coal_wanted_elsewhere(cid)
  for _, t in pairs(storage.tasks) do
    if t.cid == cid and t.status == "active" and t.kind ~= "upkeep" and ledger.required_short(t, M.FUEL) then
      return true
    end
  end
  return false
end

-- Whether a task of the controller's stands at an ensure_item step for the fuel itself
-- (Python's coal rescue, a build's coal): the ledger counts that step as a SUPPLY, never a
-- need, so coal_wanted_elsewhere misses it -- yet she is short of coal. Without this the
-- upkeep put the coal she had just fetched into a fuel chest (up to 4 stacks) and her
-- rescue waited 12-17 game minutes at the start of a run (smoke 40: [COALTAKE] rounds of
-- ~36 coal, the deficit unchanged; [COALPUT] insert steps of the upkeep into one chest).
-- A SOFT block: a need that is not urgent (more than URGENT_FUEL_S of fuel left) gets no
-- coal from her meanwhile; an urgent one (a boiler about to die) still does.
local URGENT_FUEL_S = 120
local function coal_awaited_by_step(cid)
  for _, t in pairs(storage.tasks) do
    if t.cid == cid and t.status == "active" and t.kind ~= "upkeep" then
      local step = t.steps and t.steps[t.cursor]
      if step and step.type == "ensure_item" and step.item == M.FUEL then
        return true
      end
    end
  end
  return false
end

-- (the log books: commands/upkeep_logs.lua -- the feed's, the stock's and the fetch's
-- books pruned too: their LOG_BOOKS -- review: they were never pruned)
local log_once = Logs.log_once
local LOG_BOOKS = {
  underfed = UNDERFED_LOG_TICKS,
  short = SHORT_LOG_TICKS,
  blocked = SHORT_LOG_TICKS,
  noroom = SHORT_LOG_TICKS,
}
for _, part in pairs({ Feed, Stock, Surplus, Relief, Fetch }) do
  for name, every in pairs(part.LOG_BOOKS) do
    LOG_BOOKS[name] = every
  end
end

-- the error of a task that failed because she could not get to its burner
local UNREACHABLE = "could not reach"

-- Forget the ended tasks: their keys freed, removed from the pool (nothing polls
-- them); one that failed because she could not reach its burner holds that burner off
-- FAIL_BACKOFF_TICKS, doubled while it repeats -- review: otherwise the next scan sent
-- her straight back to it (another failure -- her coal taken meanwhile, the slot
-- filled by someone else -- holds nothing off: the next scan judges it afresh).
local function prune(cid, mine)
  storage.upkeep.backoff = storage.upkeep.backoff or {}
  storage.upkeep.backoff[cid] = storage.upkeep.backoff[cid] or {}
  local off = storage.upkeep.backoff[cid]
  for key, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    if not t or t.status ~= "active" then
      if t and t.status == "failed" and tostring(t.error):find(UNREACHABLE, 1, true) then
        local prev = off[key]
        local n = (prev and prev.n or 0) + 1
        local ticks = FAIL_BACKOFF_TICKS * 2 ^ math.min(n - 1, 4)
        off[key] = { until_tick = game.tick + ticks, n = n }
        -- (where she stands now: a walk that timed out is diagnosed from it -- the
        -- slow-line smoke's 28 timeouts at two furnaces could not be replayed)
        local c = u.get_companion(cid)
        local at = (c and c.entity and c.entity.valid)
            and string.format("; she is at %.1f,%.1f", c.entity.position.x, c.entity.position.y)
          or ""
        log(
          "[ai-companion] upkeep: the task at "
            .. key
            .. " failed ("
            .. tostring(t.error)
            .. ") -- held off "
            .. ticks
            .. " ticks"
            .. at
        )
      elseif t and t.status == "done" then
        off[key] = nil -- served again: the back-off ends
        Hand.note(cid, key, t) -- (the list for the controller)
      end
      mine[key] = nil
      storage.tasks[task_id] = nil
    end
  end
end

-- One companion's scan: the needs ranked, tasks kept / created / cancelled.
local function scan(cid, c)
  storage.upkeep.tasks[cid] = storage.upkeep.tasks[cid] or {}
  local mine = storage.upkeep.tasks[cid]
  prune(cid, mine)
  Logs.prune(cid, LOG_BOOKS)
  local off = storage.upkeep.backoff[cid]
  local pos = c.entity.position
  local needs = {}
  local function add(need, e)
    if need then
      need.e, need.key = e, key_of(e)
      need.dist = u.distance(pos, e.position)
      needs[#needs + 1] = need
    end
  end
  local function is_off(e)
    return off[key_of(e)] ~= nil and game.tick < off[key_of(e)].until_tick
  end
  -- a burner whose supply line delivers nothing: {[key] = {first, last scan ticks,
  -- path: "line" / "chest"}}
  storage.upkeep.down = storage.upkeep.down or {}
  storage.upkeep.down[cid] = storage.upkeep.down[cid] or {}
  local down = storage.upkeep.down[cid]
  for k, d in pairs(down) do
    if game.tick - d.last > M.SCAN_TICKS * 3 then
      down[k] = nil
    end -- left the scan
  end
  -- Whether the burner's supply (path: its "line" or its fuel "chest") was down at this
  -- scan and the one before (a record older than the scan before, or of the other
  -- path, starts afresh -- review: a burner flipping between paths).
  local function down_twice(key, path)
    local d = down[key]
    if not d or d.path ~= path or game.tick - d.last > M.SCAN_TICKS * 3 / 2 then
      down[key] = { first = game.tick, last = game.tick, path = path }
      return false
    end
    d.last = game.tick
    return game.tick - d.first >= M.SCAN_TICKS
  end
  -- the burners filled less than full, and what feeds those not urgent (module header)
  storage.upkeep.filling = storage.upkeep.filling or {}
  storage.upkeep.filling[cid] = storage.upkeep.filling[cid] or {}
  local fill = storage.upkeep.filling[cid]
  for k, tick in pairs(fill) do
    if game.tick - tick > FILLING_KEEP_TICKS then
      fill[k] = nil
    end
  end
  storage.upkeep.feeds_seen = storage.upkeep.feeds_seen or {}
  storage.upkeep.feeds_seen[cid] = storage.upkeep.feeds_seen[cid] or {}
  local seen_feeds = storage.upkeep.feeds_seen[cid]
  for k, v in pairs(seen_feeds) do
    if game.tick - (v.tick or 0) >= M.FEEDS_RECHECK_TICKS then
      seen_feeds[k] = nil
    end
  end
  -- the fuel chests she supplies (commands/upkeep_chests.lua)
  local chests = Chests.book(cid)
  local function remember_chest(chest)
    Chests.remember(chests, chest)
  end
  local function need_of(e)
    return M.burner_need(e, fill[key_of(e)] ~= nil)
  end
  -- A burner inserter's need (live: one that picks up a fuel feeds itself from what it
  -- carries and keeps ~1 item -- the 4-item rule of the other burners would flag it
  -- forever; a fully drained one never restarts by itself, even with coal at its
  -- pickup): a self-fed one is left alone until it stands without fuel at two scans in
  -- a row, then served by hand (named underfed); any other one (it moves ore, plates or
  -- nothing) has no fuel feed -- served by its fuel time like an unfed burner.
  local function inserter_need(e)
    local key = key_of(e)
    if not F.inserter_self_fed(e) then
      if not is_off(e) then
        add(need_of(e), e)
      end
    elseif e.status ~= defines.entity_status.no_fuel then
      down[key] = nil
    elseif not is_off(e) and down_twice(key, "self") then
      local need = need_of(e)
      if need then
        log_once(
          "underfed",
          cid,
          key,
          UNDERFED_LOG_TICKS,
          string.format(
            "[UNDERFED] %s at %s: it carries fuel yet stands without "
              .. "fuel (drained -- it never restarts by itself) -- served "
              .. "by hand",
            e.name,
            key
          )
        )
      end
      add(need, e)
    end
  end
  for _, e in
    pairs(c.entity.surface.find_entities_filtered {
      position = pos,
      radius = M.SCAN_RADIUS,
      force = c.entity.force,
      type = BURNER_TYPES,
    })
  do
    -- (cheap first: a burner whose fuel is not low -- more than half a stack in its slot
    -- and 5 minutes or more of it, Zdendys 2026-11-09, upkeep_need.fuel_low -- needs
    -- nothing either way unless a fill of it goes on (filling); own_t still judges a
    -- supply line's delivery)
    local own_t = e.valid and e.burner and not N.no_need(e) and fuel_seconds(e)
    local k = own_t and key_of(e)
    local share, room
    if own_t then
      share, room = N.fuel_slot_share(e, M.FUEL)
    end
    -- (a fill goes on only while a batch still fits -- review: 2 coal walked to a slot
    -- of 48; upkeep_need.MIN_ROOM)
    if share and (share >= 1 or room < N.MIN_ROOM) then
      fill[k] = nil
    end
    local low = own_t and (N.fuel_low(share, own_t) or fill[k] ~= nil)
    -- what feeds a burner whose fuel is not urgent: kept FEEDS_RECHECK_TICKS (review of
    -- 0.16.177: every line-fed burner passes the gate) -- one fed by a line is not hers
    -- then; one fed from a chest has its chest judged; one fed by nothing is filled to
    -- full. (a supplying line's burner is kept too while it has LINE_DRY_S of fuel --
    -- review: a line-fed drill holds ~133 s, a boiler ~12 s, under TARGET_S / 2 -- its
    -- line is judged only below LINE_DRY_S either way)
    local calm = own_t and own_t >= M.TARGET_S / 2
    local seen = low and seen_feeds[k]
    if seen and not (calm or (seen.kind == "other" and own_t >= M.LINE_DRY_S)) then
      seen = nil
    end
    if seen and seen.kind == "chest" and not (seen.chest and seen.chest.valid) then
      seen_feeds[k], seen = nil, nil
    end
    if seen then
      if seen.kind == "none" and not is_off(e) then
        add(need_of(e), e)
      end
      if seen.kind == "chest" then
        remember_chest(seen.chest)
      end
    elseif low and e.type == "inserter" then
      inserter_need(e)
    elseif low then
      local f = F.feeds(e)
      if calm or (f.other and f.other_ok and own_t >= M.LINE_DRY_S) then
        seen_feeds[k] = {
          tick = game.tick,
          chest = f.chests[1],
          kind = f.other and "other" or (#f.chests > 0 and "chest") or "none",
        }
      end
      if f.other then
        -- its supply line feeds it while one of its sources supplies (the insertion
        -- limit keeps only a few items in it -- a boiler's ~12 s); down at two scans in
        -- a row (a sparse belt's inserter waits now and then), it is hers like an
        -- unfed one, named underfed
        -- (a line delivering nothing while the burner still has LINE_DRY_S of fuel is a
        -- slow line, not a dead one -- the wood smoke: a sparse coal belt sent her to
        -- burners with 130 s of fuel 120 times; it is hers once its fuel runs low)
        if f.other_ok or own_t >= M.LINE_DRY_S then
          down[key_of(e)] = nil
        elseif not is_off(e) and not restarts_supply(e) and down_twice(key_of(e), "line") then
          -- (factorio-ai game rule 99 (5): a belt leads to it, so no hand feeding -- its
          -- line's supply is what is repaired)
          log_once(
            "underfed",
            cid,
            key_of(e),
            UNDERFED_LOG_TICKS,
            string.format(
              "[UNDERFED] %s at %s: its supply line delivers nothing "
                .. "(%s), %.0f s of fuel left -- not fed by hand (a belt "
                .. "leads to it): its line's supply is to be repaired",
              e.name,
              key_of(e),
              tostring(f.why),
              own_t
            )
          )
        elseif not is_off(e) and down_twice(key_of(e), "line") then
          local need = need_of(e)
          if need then
            log_once(
              "underfed",
              cid,
              key_of(e),
              UNDERFED_LOG_TICKS,
              string.format(
                "[UNDERFED] %s at %s: its supply line delivers nothing "
                  .. "(%s), %.0f s of fuel left -- served by hand",
                e.name,
                key_of(e),
                tostring(f.why),
                need.t
              )
            )
          end
          add(need, e)
        end
      elseif #f.chests > 0 then
        local chest = f.chests[1]
        local ck = key_of(chest)
        -- (its chest judged at every scan: kept at CHEST_STACKS, upkeep_need.chest_need)
        remember_chest(chest)
        -- running dry with no inserter from its chest supplying it at two scans in a row
        -- (review: one scan's blip made a task the next one cancelled): served by hand
        -- (review: the chest's need alone left it dry), named underfed when its chest
        -- has fuel to give (an inserter from a chest with fuel waits for room in it at
        -- the insertion limit -- a boiler's ~12 s: no rescue then)
        if f.chest_ok or own_t >= M.FED_DRY_S then
          down[key_of(e)] = nil
        elseif not is_off(e) and down_twice(key_of(e), "chest") then
          if F.inventory_fuel(chest.get_inventory(defines.inventory.chest)) > 0 then
            log_once(
              "underfed",
              cid,
              key_of(e),
              UNDERFED_LOG_TICKS,
              string.format(
                "[UNDERFED] %s at %s: %.0f s of fuel left though its "
                  .. "fuel chest at %s holds fuel -- its chest's inserter "
                  .. "does not deliver (%s)",
                e.name,
                key_of(e),
                own_t,
                ck,
                tostring(f.chest_why)
              )
            )
          end
          add(need_of(e), e)
        end
      elseif not is_off(e) then
        add(need_of(e), e)
      end
    end
  end
  -- each fuel chest she supplies: one need for all the burners it feeds
  -- (commands/upkeep_chests.lua)
  Chests.judge(
    chests,
    {
      pos = pos,
      radius = M.SCAN_RADIUS,
      recheck = M.FEEDS_RECHECK_TICKS,
      fuel = M.FUEL,
      wood = M.WOOD,
      target_s = M.TARGET_S,
      fill = fill,
      is_off = is_off,
      add = add,
    }
  )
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
  local active = storage.active_step and storage.active_step[cid]
  local function acting(task_id)
    return active and active.task_id == task_id
  end
  local inv = c.entity.get_main_inventory()
  local function free_coal()
    return inv.get_item_count(M.FUEL) - R.get(cid, M.FUEL) - M.COAL_FLOOR
  end
  -- another task waiting for coal comes first: no new upkeep task with coal (logged
  -- once; review: wood takes it no coal)
  local blocked = coal_wanted_elsewhere(cid)
  if blocked and #needs > 0 then
    log_once(
      "blocked",
      cid,
      "coal",
      SHORT_LOG_TICKS,
      "upkeep: another task waits for coal -- no new upkeep task with coal meanwhile"
    )
  end
  -- the fuel an upkeep task for need n takes (upkeep_batch.choose; `extra`: what a task
  -- about to be replaced would release, by item)
  local awaited = coal_awaited_by_step(cid)
  local function choose(n, extra)
    return B.choose(
      M,
      n,
      extra or {},
      inv,
      blocked or (awaited and (n.t or math.huge) > URGENT_FUEL_S),
      free_coal(),
      cid
    )
  end
  local function open_count()
    local k = 0
    for _ in pairs(mine) do
      k = k + 1
    end
    return k
  end
  -- The weakest open task that may be replaced (not being acted on): key, its p.
  local function weakest()
    local wk, wp = nil, math.huge
    for key, task_id in pairs(mine) do
      local np = by_key[key] and by_key[key].p or 0
      if not acting(task_id) and np < wp then
        wk, wp = key, np
      end
    end
    return wk, wp
  end
  local function submit(n, amount, item, swap)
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
    local r = ledger.submit_task(cid, { step }, "upkeep", n.p)
    if r.task_id then
      mine[n.key] = r.task_id
      -- (a burner given less than its room, a fuel chest less than its 4 stacks -- her
      -- coal or wood short: the fill goes on past the low mark until full -- reviews of
      -- 0.16.177)
      local want, room
      if swap then
        want, room = B.wanted_after_swap(M, n)
      else
        want, room = B.wanted(n.e, n, item)
      end
      fill[n.key] = (amount < (n.into and want or room)) and game.tick or nil
    else
      u.log_error(
        "upkeep: submit for " .. n.e.name .. " at " .. n.key .. " failed: " .. tostring(r.error),
        "upkeep"
      )
    end
  end
  -- the needs in rank order: a free slot takes the next one; with all MAX_TASKS slots
  -- open, a need replaces the weakest open task only when it is REPLACE_MARGIN higher
  -- AND can be submitted (its fuel, counting what the replaced task releases) --
  -- decided before anything is cancelled (review)
  -- the needs she has no free coal for (getting material, commands/upkeep_fetch.lua)
  local short = {}
  for _, n in ipairs(needs) do
    if not mine[n.key] then
      if open_count() < M.MAX_TASKS then
        local item, amount, coal_short, swap = choose(n)
        if amount >= 1 then
          submit(n, amount, item, swap)
        elseif coal_short then
          -- (what the fetch is to get for it: upkeep_batch.short_entry)
          local entry = B.short_entry(M, n)
          if entry then
            short[#short + 1] = entry
          end
          log_once(
            "short",
            cid,
            n.key,
            SHORT_LOG_TICKS,
            string.format(
              "upkeep: no free coal for %s at %s (%.0f s of fuel " .. "left; %d free above the floor)",
              n.e.name,
              n.key,
              n.t,
              math.max(0, free_coal())
            )
          )
        end
      else
        local wk, wp = weakest()
        if wk and n.p > wp + M.REPLACE_MARGIN then
          local old = storage.tasks[mine[wk]]
          local _, amount = choose(n, old and old.reserved)
          if amount >= 1 then
            ledger.cancel_task(mine[wk], "upkeep: replaced by a bigger need")
            storage.tasks[mine[wk]] = nil
            mine[wk] = nil
            local item, now, _, swap = choose(n) -- (what it released now free)
            if now >= 1 then
              submit(n, now, item, swap)
            end
          end
        end
      end
    end
  end
  -- the open tasks: their priority kept up to date, those no longer needed cancelled
  for key, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    if by_key[key] and t then
      t.priority = by_key[key].p
    elseif not acting(task_id) then
      ledger.cancel_task(task_id, "upkeep: no longer needed")
      storage.tasks[task_id] = nil
      mine[key] = nil
    end
  end
  -- getting the coal she lacks (not while another task waits for coal: its own
  -- ensure_item gets it, and a fetch under way is not withdrawn meanwhile)
  local urgent = false
  for _, n in ipairs(needs) do
    if (n.t or math.huge) <= URGENT_FUEL_S then
      urgent = true
      break
    end
  end
  if not blocked and not (awaited and not urgent) then
    local fills = {}
    for _, n in ipairs(needs) do
      if n.into then
        fills[n.key] = true
      end
    end
    Fetch.update(cid, c, M.FUEL, short, free_coal(), fills, acting, log_once, M.TARGET_S)
  else
    Fetch.clear_short(cid)
  end
  -- feeding the productions no belt feeds, keeping her stock and putting her surplus
  -- into the stores (commands/upkeep_feed.lua, upkeep_stock.lua, upkeep_surplus.lua)
  Feed.scan(cid, c, acting, log_once)
  Stock.scan(cid, c, acting, log_once)
  Surplus.scan(cid, c, acting, log_once)
  Relief.scan(cid, c, acting, log_once)
end

-- the upkeep's parts with task records of their own, by their storage.upkeep book
local PARTS = { feed = Feed, stock = Stock, surplus = Surplus, relief = Relief }

-- The tick handler (control.lua's on_nth_tick(5), after the task pool's own tick so
-- its reservations come first): each enabled companion's scan every SCAN_TICKS.
-- Reads game.tick itself (guard_tick calls it with no argument).
function M.tick()
  if not storage.upkeep then
    return
  end
  local now = game.tick
  -- switched off while one of its tasks was being acted on: that task's record is
  -- cleared once it ended (review: it stayed until upkeep came on again)
  for cid, mine in pairs(storage.upkeep.tasks) do
    if not storage.upkeep.enabled[cid] and next(mine) then
      prune(cid, mine)
    end
  end
  -- (the feed's and the stock's records likewise -- review)
  for name, part in pairs(PARTS) do
    local book = storage.upkeep[name]
    for cid in pairs((book and book.tasks) or {}) do
      if not storage.upkeep.enabled[cid] and part.has_tasks(cid) then
        local active = storage.active_step and storage.active_step[cid]
        part.stop(cid, function(task_id)
          return active and active.task_id == task_id
        end)
      end
    end
  end
  for cid, b in pairs(storage.upkeep.fetch or {}) do
    if not storage.upkeep.enabled[cid] and b.task_id then
      local active = storage.active_step and storage.active_step[cid]
      Fetch.cancel(cid, function(task_id)
        return active and active.task_id == task_id
      end)
    end
  end
  for cid, on in pairs(storage.upkeep.enabled) do
    if on then
      local c = u.get_companion(cid)
      if c and c.entity and c.entity.valid then
        local last = storage.upkeep.last_scan[cid] or -M.SCAN_TICKS
        if now - last >= M.SCAN_TICKS then
          storage.upkeep.last_scan[cid] = now
          scan(cid, c)
        end
      end
    end
  end
end

-- Switch a companion's upkeep on or off (off cancels its open upkeep tasks not being
-- acted on and forgets the ended ones).
function M.set_enabled(cid, on)
  M.init()
  storage.upkeep.enabled[cid] = on or nil
  -- (a loop of the controller's that loaded furnaces itself never outlives a run --
  -- upkeep_feed_regs.lua "loading", hers only)
  Regs.drop_loading(cid)
  if not on then
    -- (its books are not left to grow while it is off -- review)
    if storage.upkeep.down then
      storage.upkeep.down[cid] = nil
    end
    Logs.prune(cid, LOG_BOOKS)
    local active = storage.active_step and storage.active_step[cid]
    Fetch.cancel(cid, function(task_id)
      return active and active.task_id == task_id
    end)
    Feed.stop(cid, function(task_id)
      return active and active.task_id == task_id
    end)
    Stock.stop(cid, function(task_id)
      return active and active.task_id == task_id
    end)
    Surplus.stop(cid, function(task_id)
      return active and active.task_id == task_id
    end)
    Relief.stop(cid, function(task_id)
      return active and active.task_id == task_id
    end)
    for key, task_id in pairs(storage.upkeep.tasks[cid] or {}) do
      local t = storage.tasks[task_id]
      if t and t.status == "active" and not (active and active.task_id == task_id) then
        ledger.cancel_task(task_id, "upkeep switched off")
        storage.tasks[task_id] = nil
        storage.upkeep.tasks[cid][key] = nil
      elseif not t or t.status ~= "active" then
        storage.tasks[task_id] = nil
        storage.upkeep.tasks[cid][key] = nil
      end
    end
  end
end

-- (its state for a reply: commands/upkeep_status.lua)
return M
