-- Feeding a production that has no belt (factorio-ai docs/mod_upkeep_supply.md A; game
-- rules 6 and 32 -- Zdendys: the mod does it, Python does not watch what is missing
-- where). Stage 1: furnaces. Called by the upkeep's scan (commands/upkeep.lua) every
-- SCAN_TICKS for a companion with upkeep on.
--
-- Every furnace of her force on her surface (no recycler -- not a radius round her: a
-- hand-fed unit far away was left to nobody), per its input item (its recipe's
-- ingredient), except one the controller marked its own (commands/upkeep_feed_regs.lua
-- -- it loads it itself):
-- - what it smelts: get_recipe(), else previous_recipe (live 2.1: a furnace that ran
--   keeps it -- {name, quality}), else the controller's registration (a fresh hand-fed
--   furnace); unknown: not served, listed;
-- - Zdendys 2026-11-09 (factorio-ai docs/architecture_roles.md Decided 5): a furnace
--   whose input holds more than FEED_SKIP_SHARE (half) of a stack is not fed; below it,
--   it is fed to full. t = held / amount per craft x energy per craft / crafting speed
--   (its seconds of input); target = min(TARGET_S, what a full input stack lasts);
--   p = log2(target / max(1, t)), lowered by its output's fill as the fuel need is
--   (1 + (p-1)(1-0.9 fill)), at least MIN_P (a slow recipe's half stack may last longer
--   than the target: a task still, the lowest); no need with an output
--   OUTPUT_STOP_SHARE full (nobody takes its product -- review: furnaces left behind
--   were fed by hand for good), or (an electric one) no power. A burner one without fuel
--   is fed too: the fuel upkeep fuels every burner of her surface (live: a fresh one is
--   no_fuel);
-- - then a line that delivers the item (upkeep_lines.input_line) makes it not hers --
--   that verdict kept LINE_RECHECK_TICKS (review: a line check per inserter-fed furnace
--   every scan); one delivering nothing at two scans in a row makes it hers once its
--   input lasts under LINE_DRY_S, logged as underfed; a furnace whose only source is
--   a drill with its resource gone (and no source proven dry beside it) is not hers
--   (Zdendys 2026-11-09: no hand supply once drills exist -- the controller's to
--   replace), logged once;
-- - no bound on how many furnaces she feeds by hand (Zdendys: "always to full" -- the
--   earlier cap of 4 per input item, the stop while she held 70 % of the product and
--   the half stack a smelted input kept back for her are gone): the list of the
--   furnaces she feeds by hand goes to the controller, which plans their lines;
-- - a feed task (kind "upkeep", priority p): an "insert" of the item to full (capped by
--   the room) -- a need of the task, so it reserves what it carries. A raw input (a
--   resource's product: ore) she does not stock is got first by an ensure_item step --
--   from the stores (Zdendys 2026-11-09: no hand mining once a drill of it with a
--   chest can be had; an ore chest an inserter picks from feeds a line -- never one:
--   upkeep_feeds.store_share), else mined -- only while no drill of it works within
--   supply_stores.RADIUS (P4: no hand-mined ore once it is being made; then, with no place
--   holding it, only what she holds free goes in -- none: no task, the shortage reported) --,
--   at most MINE_CHUNK at a time (a whole slot
--   took longer than the task pool's give-up); a
--   smelted input (a steel furnace's plates) comes from her free stock (an open one
--   keeps what it reserved: review -- its own reservation made it "no longer needed"
--   every other scan). A task that brings less than full (a chunk of ore, the plates
--   she has) marks the furnace filling: its next feeds go on past half a stack until
--   it is full (review: chunks of 20 left an ore furnace at ~40 of 50 for good);
-- - a furnace in a seen nest's or a camp's danger (task_pool_hold_refusal.place_danger) is not
--   fed: every walk there is a flight (P4), its open task cancelled -- the clearing frees it;
-- - a wrong item in its output (one its recipe does not make: the furnace is stuck): a
--   clear task -- a take_out of it when her inventory has room, priority log2(target)
--   (a stuck furnace makes nothing: as one with no input left).
-- At most MAX_TASKS feed tasks per companion, the highest p; an open task's priority is
-- kept up to date, one no longer needed (and not being acted on) cancelled; one that
-- failed holds that furnace off FAIL_BACKOFF_TICKS, doubled while it repeats (at most
-- x16), every failure logged. Every furnace fed by hand is listed once its feed is done
-- (rule 6: an emergency until a belt feeds it -- the controller plans one).
-- (what a furnace needs -- its recipe, seconds left, line, wrong item: the constants
-- FEED_SKIP_SHARE, LINE_RECHECK_TICKS, OUTPUT_STOP_SHARE -- is upkeep_feed_need.lua; TARGET_S
-- and MIN_P, the fuel upkeep's too, are upkeep_need.lua's)
local u = require("commands.init")
local base_map = require("commands.base_map")
local ledger = require("commands.task_pool_ledger")
local task_pool = require("commands.task_pool")
local lines = require("commands.upkeep_lines")
local N = require("commands.upkeep_need")
local Need = require("commands.upkeep_feed_need")
local Regs = require("commands.upkeep_feed_regs")
local Stores = require("commands.supply_stores")
local Fetch = require("commands.task_pool_fetch")
local hold_refusal = require("commands.task_pool_hold_refusal")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.MAX_TASKS = 2
M.MINE_CHUNK = 20
local FAIL_BACKOFF_TICKS = 3600
local HAND_KEEP_TICKS = 18000 -- a furnace fed by hand stays listed this long
-- its log books (pruned by the upkeep with its own: commands/upkeep.lua LOG_BOOKS;
-- "underfed" is the fuel upkeep's book, shared)
M.LOG_BOOKS = { noline = HAND_KEEP_TICKS }

-- her books kept per surface (review: a visit to another surface wiped them -- the
-- hand-fed list and the back-off doubling were lost)
local SURFACE_BOOKS = { "down", "lines", "backoff", "hand", "filling", "mined", "foreign" }

function M.init()
  -- storage.upkeep.feed = {tasks = {[cid] = {[key] = task_id}}; per surface index s:
  --   down = {[cid] = {[s] = {[key] = first tick its line delivered nothing}}}, lines =
  --   {[cid] = {[s] = {[key] = tick a line was seen}}}, backoff = {[cid] = {[s] = {[key] =
  --   {until_tick, n}}}}, hand = {[cid] = {[s] = {["x,y|item"] = {item, tick, supply}}}}, filling =
  --   {[cid] = {[s] = {[key] = true: a fill in chunks goes on to full}}}, mined = {[cid]
  --   = {[s] = {[key] = true: its drill mined out, logged}}}, foreign = {[cid] = {[s] =
  --   {[key] = true: a drill of another ore drops into it, logged}}}; unknown =
  --   {[cid] = {[pos] = tick}} (rebuilt each scan; scanned = {[cid] = the surface index
  --   of her last scan}), picks = {[unit number]
  --   = {tick, items}: what an inserter's pickup last held -- upkeep_lines},
  --   books_version}; the registrations: upkeep_feed_regs.lua
  storage.upkeep = storage.upkeep or {}
  local f = storage.upkeep.feed or {}
  for _, k in ipairs({
    "tasks",
    "down",
    "lines",
    "backoff",
    "hand",
    "filling",
    "mined",
    "foreign",
    "unknown",
    "scanned",
    "picks",
  }) do
    f[k] = f[k] or {}
  end
  -- (the hand cap's list of furnaces left unfed and its log book -- before 0.16.176:
  -- gone with the cap)
  f.unfed = nil
  if storage.upkeep.logs then
    storage.upkeep.logs.handcap = nil
  end
  -- (the first drafts kept these books without the surface level -- only in test saves;
  -- they are transient, started afresh)
  if f.books_version ~= 2 then
    for _, k in ipairs(SURFACE_BOOKS) do
      f[k] = {}
    end
    f.books_version = 2
  end
  -- (the first draft's per-companion registrations -- only in test saves: gone,
  -- upkeep_feed_regs.lua keeps them now; dropped with a log line)
  if f.regs then
    local n = 0
    for _, book in pairs(f.regs) do
      for _ in pairs(type(book) == "table" and book or {}) do
        n = n + 1
      end
    end
    log(
      "[ai-companion] upkeep feed: "
        .. n
        .. " registrations of the first draft "
        .. "dropped (register those furnaces again)"
    )
    f.regs = nil
  end
  storage.upkeep.feed = f
  return f
end

local function per(f, cid)
  f[cid] = f[cid] or {}
  return f[cid]
end

-- The book `f`'s entries of the companion `cid` on the surface `s`.
local function per_surface(f, cid, s)
  local mine = per(f, cid)
  mine[s] = mine[s] or {}
  return mine[s]
end

-- Forget ended tasks: a feed done lists its furnace as fed by hand (0.16.189: with its own
-- supply "broken" -- a line delivering nothing, `down` -- or "none"); one that failed
-- holds its furnace off (doubled while it repeats, at most x16), every failure logged
-- (the back-off spaces them -- review: a log book keyed by the doubled wait swallowed
-- the repeats).
local function prune(mine, off, hand, down)
  for key, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    if not t or t.status ~= "active" then
      local item = key:match("^.-|(.+)$")
      if t and t.status == "done" then
        off[key] = nil
        if item ~= "clear" then
          hand[key] = { item = item, tick = game.tick, supply = (down and down[key]) and "broken" or "none" }
        end
      elseif t and t.status == "failed" then
        local n = ((off[key] and off[key][2]) or 0) + 1
        local wait = FAIL_BACKOFF_TICKS * 2 ^ math.min(n - 1, 4)
        off[key] = { game.tick + wait, n }
        log(
          string.format(
            "[ai-companion] upkeep feed: the task at %s failed (%s) -- " .. "held off %d ticks",
            key,
            tostring(t.error),
            wait
          )
        )
      end
      storage.tasks[task_id] = nil
      mine[key] = nil
    end
  end
end

-- Why the feed need `n` is hers, logged (once per its book's interval): no line into
-- the machine, or one that delivers nothing -- only when its feed task goes out
-- (review: a held-off one logged "fed by hand" while nothing fed it).
local function log_why(cid, n, log_once)
  if n.clear then
    return
  end
  local at = pos_key(n.e.position)
  if n.line == nil then
    -- (what it found round the machine: why it is hers)
    log_once(
      "noline",
      cid,
      n.key,
      HAND_KEEP_TICKS,
      string.format(
        "upkeep: no %s line into the %s at %s (%s) -- fed by hand",
        n.item,
        n.e.name,
        at,
        n.why ~= "" and n.why or "no source round it"
      )
    )
  elseif n.line == "dry" then
    log_once(
      "underfed",
      cid,
      n.key,
      N.UNDERFED_LOG_TICKS,
      string.format(
        "upkeep: the %s line into the %s at %s delivers nothing (%s; %.0f s of input "
          .. "left) -- fed by hand",
        n.item,
        n.e.name,
        at,
        n.why,
        n.t
      )
    )
  end
end

-- The steps of a feed or clear task for the need `n`, and the count it puts in; nil when she can
-- put in nothing (a raw input a drill mines, no place holding it and none free with her).
local function steps_of(cid, c, n)
  local x, y = n.e.position.x, n.e.position.y
  if n.clear then
    return { { type = "take_out", x = x, y = y, item = n.item, count = n.want } }, n.want
  end
  local steps, count = {}, n.want
  local free = math.max(0, Need.free_of(c, n.item))
  if n.raw and free < count then
    -- (mined by hand only while no drill of it works anywhere near -- the start kit's
    -- furnace; once one does, from the stores or not at all: P4. No store holding it then:
    -- only what she holds free goes in, no step that could only fail -- the shortage reported)
    local mined = Stores.drill_mines(cid, c, n.item)
    if mined and not Fetch.held_by_place(c, n.item, count - free) then
      Stores.report(cid, n.item, count - free, false)
      count = free
    else
      -- (got in a chunk -- from a store, else mined: at most MINE_CHUNK more than she has free)
      count = math.min(count, free + M.MINE_CHUNK)
      steps[1] = { type = "ensure_item", item = n.item, count = count, no_mine = mined and "never" or nil }
    end
  end
  if count <= 0 then
    return nil, 0
  end
  steps[#steps + 1] = { type = "insert", x = x, y = y, entity = n.e.name, item = n.item, count = count }
  return steps, count
end

-- Every furnace of her force on the surface judged (Need.need_of): the needs found, by
-- key too; the units and positions present.
local function collect(k)
  local needs, by_key, present, seen_pos = {}, {}, {}, {}
  for _, e in
    pairs(base_map.find {
      surface = k.surface,
      type = "furnace",
      force = k.c.entity.force,
    })
  do
    if e.valid and e.name ~= "recycler" then
      if e.unit_number then
        present[e.unit_number] = true
      end
      seen_pos[pos_key(e.position)] = true
      local need = Need.need_of(e, k.b, k.seen, k.c, k.inv, k.unknown, k.owned)
      local danger = need and hold_refusal.place_danger(k.surface.index, e.position)
      if danger then -- (P4: no feed walks her into a danger; its open task is cancelled)
        k.log_once("noline", k.cid, need.key .. "|danger", HAND_KEEP_TICKS,
          string.format("upkeep feed: the %s at %s is not fed: it lies in %s", e.name, need.key, danger))
      elseif need then
        by_key[need.key] = need
        needs[#needs + 1] = need
      end
    end
  end
  return needs, by_key, present, seen_pos
end

-- (book entries of furnaces gone are dropped -- a line fed again was dropped by
-- feed_need; a registration only by its own surface's scan: review -- a visit to
-- another surface wiped every registration)
local function drop_gone(k, present, seen_pos)
  local b = k.b
  for _, book in pairs({ b.down, b.lines, k.off, b.filling, b.mined, b.foreign }) do
    for key in pairs(book) do
      if not k.seen[key] then
        book[key] = nil
      end
    end
  end
  Regs.prune(k.surface.index, present)
  -- (a furnace gone leaves the hand-fed list -- review; keyed "x,y|item", an older
  -- entry by its position alone)
  for key in pairs(k.hand) do
    if not seen_pos[key:match("^(.-)|") or key] then
      k.hand[key] = nil
    end
  end
end

-- A feed or clear task for the need `n` submitted; true when it was.
local function submit(k, n)
  local steps, count = steps_of(k.cid, k.c, n)
  if not steps then
    return false
  end
  local r = ledger.submit_task(k.cid, steps, "upkeep", n.p)
  if not r.task_id then
    u.log_error(
      "upkeep feed: submit for the " .. n.e.name .. " at " .. n.key .. " failed: " .. tostring(r.error),
      "upkeep"
    )
    return false
  end
  -- (less than full this time -- ore mined in a chunk, plates she has: the fill
  -- goes on past half a stack until it is full)
  if not n.clear then
    k.b.filling[n.key] = count < n.gap or nil
  end
  -- (why it is hers -- logged only for a feed that goes out: review)
  log_why(k.cid, n, k.log_once)
  k.mine[n.key] = r.task_id
  return true
end

-- the task slots by priority
-- The feed keys ("x,y|item") another companion's open feed task serves: a furnace and
-- item served once, not by two walks.
local function served_by_others(f, cid)
  local keys = {}
  for other, mine in pairs(f.tasks) do
    if other ~= cid then
      for key, task_id in pairs(mine) do
        local t = storage.tasks[task_id]
        if t and t.status == "active" then
          keys[key] = true
        end
      end
    end
  end
  return keys
end

local function fill_slots(k, needs)
  table.sort(needs, function(a, b2)
    return a.p > b2.p
  end)
  local open = 0
  for _ in pairs(k.mine) do
    open = open + 1
  end
  for _, n in ipairs(needs) do
    local held_off = (k.off[n.key] and game.tick < k.off[n.key][1]) or k.others[n.key]
    if not k.mine[n.key] and not held_off and open < M.MAX_TASKS and submit(k, n) then
      open = open + 1
    end
  end
end

-- the open tasks: priority kept up to date, those no longer needed cancelled -- one
-- for a furnace the controller now loads itself even while she acts on it (review:
-- she kept mining and inserting for it while the controller's loop filled it;
-- task_pool.cancel_task stops her step cleanly)
local function refresh_open(k, by_key, acting)
  local mine = k.mine
  for key, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    local pos = key:match("^(.-)|")
    if by_key[key] and t then
      t.priority = by_key[key].p
    elseif t and k.owned[pos] then
      task_pool.cancel_task(task_id)
      log(
        "[ai-companion] upkeep feed: the task at "
          .. key
          .. " cancelled -- the "
          .. "controller loads that furnace itself now"
      )
      storage.tasks[task_id] = nil
      mine[key] = nil
    elseif t and not acting(task_id) then
      ledger.cancel_task(task_id, "upkeep feed: no longer needed")
      storage.tasks[task_id] = nil
      mine[key] = nil
    end
  end
end

-- The hand-fed list and the line picks forgotten once old.
local function forget_old(f, hand)
  for key, v in pairs(hand) do
    if game.tick - v.tick >= HAND_KEEP_TICKS then
      hand[key] = nil
    end
  end
  for unit, v in pairs(f.picks) do
    if game.tick - v.tick >= lines.MEMORY_TICKS then
      f.picks[unit] = nil
    end
  end
end

-- The feed scan of one companion (module header). `acting(task_id)`: whether that task
-- is her current step; `log_once(book, cid, key, every, msg)`: the upkeep's log books.
function M.scan(cid, c, acting, log_once)
  local f = M.init()
  local surface = c.entity.surface
  local s = surface.index
  local mine = per(f.tasks, cid)
  local b = {
    down = per_surface(f.down, cid, s),
    lines = per_surface(f.lines, cid, s),
    mine = mine,
    picks = f.picks,
    filling = per_surface(f.filling, cid, s),
    mined = per_surface(f.mined, cid, s),
    foreign = per_surface(f.foreign, cid, s),
  }
  local off, hand = per_surface(f.backoff, cid, s), per_surface(f.hand, cid, s)
  -- (rebuilt every scan: a furnace gone leaves no entry behind; the status shows them
  -- only for the surface they were made on -- review)
  f.unknown[cid] = {}
  f.scanned[cid] = s
  prune(mine, off, hand, b.down)
  local k = {
    cid = cid,
    c = c,
    surface = surface,
    b = b,
    mine = mine,
    off = off,
    hand = hand,
    others = served_by_others(f, cid),
    unknown = f.unknown[cid],
    seen = {},
    owned = {},
    inv = c.entity.get_main_inventory(),
    log_once = log_once,
  }
  local needs, by_key, present, seen_pos = collect(k)
  drop_gone(k, present, seen_pos)
  fill_slots(k, needs)
  refresh_open(k, by_key, acting)
  forget_old(f, hand)
end

-- The surface index of the companion `cid` (u.get_companion: only one whose entity is
-- valid), or nil; the book `f`'s entries of hers on that surface ({} when she or it is
-- not there).
local function her_surface(cid)
  local c = u.get_companion(cid)
  return c and c.entity.surface.index or nil
end

local function on_her_surface(f, cid)
  local s = her_surface(cid)
  local book = s and f and f[cid] and f[cid][s]
  return type(book) == "table" and book or {}
end

-- the feeds held off after failures, on her surface: [{at, item, until_tick}]
local function held_off(f, cid)
  local out = {}
  for key, v in pairs(on_her_surface(f.backoff, cid)) do
    local pos, item
    if type(key) == "string" then
      pos, item = key:match("^(.-)|(.+)$")
    end
    if pos and type(v) == "table" and game.tick < (v[1] or 0) then
      out[#out + 1] = { at = pos, item = item, until_tick = v[1] }
    end
  end
  return out
end

-- her open feed tasks: [{key, task_id, priority}]
local function open_tasks(f, cid)
  local out = {}
  for key, task_id in pairs((f.tasks and f.tasks[cid]) or {}) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" then
      out[#out + 1] = { key = key, task_id = task_id, priority = t.priority }
    end
  end
  return out
end

-- the furnaces fed by hand lately, on her surface: [{at, item, tick, supply}] (one entry
-- per furnace and item)
local function hand_fed(f, cid)
  local out = {}
  for key, v in pairs(on_her_surface(f.hand, cid)) do
    if type(v) == "table" then
      out[#out + 1] = {
        at = key:match("^(.-)|") or key,
        item = v.item,
        tick = v.tick,
        supply = v.supply or "none",
      }
    end
  end
  return out
end

-- (her last scan's lists, only while she is still on its surface)
local function unknown_inputs(f, cid)
  local out = {}
  local here = f.scanned and f.scanned[cid] ~= nil and f.scanned[cid] == her_surface(cid)
  for pos in pairs((here and f.unknown and f.unknown[cid]) or {}) do
    out[#out + 1] = pos
  end
  return out
end

-- The feed upkeep's part of the status -- her current surface's: its open tasks, the
-- furnaces fed by hand lately (rule 6; hand_fed: [{at, item, tick, supply}] -- the tick of the
-- last feed), the furnaces whose input it cannot tell, the feeds held off after
-- failures (held_off: [{at, item, until_tick}] -- the controller's own feeding steps in
-- for its furnaces meanwhile; review: another surface's entries matched furnaces here
-- by their position).
function M.status(cid)
  local f = (storage.upkeep and storage.upkeep.feed) or {}
  return {
    tasks = open_tasks(f, cid),
    hand_fed = hand_fed(f, cid),
    unknown = unknown_inputs(f, cid),
    held_off = held_off(f, cid),
  }
end

-- Upkeep switched off: its open feed tasks not being acted on cancelled (the record of
-- one being acted on is cleared by a later call once it ended -- upkeep.tick calls it
-- while the upkeep is off and a record is left), and its books of her dropped (review:
-- a stale unknown list stayed in the status); the registrations stay (the controller's
-- word on its furnaces holds for the next run).
function M.stop(cid, acting)
  local f = M.init()
  for key, task_id in pairs(per(f.tasks, cid)) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" and not acting(task_id) then
      ledger.cancel_task(task_id, "upkeep switched off")
    end
    if not (t and t.status == "active" and acting(task_id)) then
      storage.tasks[task_id] = nil
      f.tasks[cid][key] = nil
    end
  end
  for _, k in ipairs({
    "down",
    "lines",
    "backoff",
    "hand",
    "filling",
    "mined",
    "unknown",
    "scanned",
  }) do
    f[k][cid] = nil
  end
end

-- Whether the companion has feed task records left (upkeep.tick: clean them up while off).
function M.has_tasks(cid)
  local f = storage.upkeep and storage.upkeep.feed
  return f ~= nil and f.tasks[cid] ~= nil and next(f.tasks[cid]) ~= nil
end

return M
