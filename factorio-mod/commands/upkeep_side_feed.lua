-- The mall's side-feed chests kept topped up by her (factorio-ai docs/game_principles.md P27:
-- the steel furnace's bricks and the modules' advanced circuits come "from the side, as the
-- small pole's wood is"; P4 and the rule that procurement and hand feeding are the mod's, not
-- Python's). Called by the upkeep's scan (commands/upkeep.lua) every SCAN_TICKS for a
-- companion with upkeep on.
--
-- Why: a side-feed chest is a consumer's surplus chest (chest_roles "surplus" at "consumer"):
-- her put-away (upkeep_surplus.lua) fills it with what she holds above her keep -- the pole's
-- wood that way. A chest Python registers here as a side feed is kept topped up from the
-- stores too, by the same put-away kind of task, so no Python trip fills it.
-- What:
-- - /fac_side_feed <x> <y> <item>: the chest at (x, y) registered as the side feed of `item`
--   (idempotent: one entry a chest, a new item replacing the old; Python: the mall's builds and
--   once a run for the standing mall) -> {item, unit} or {error}; with "-" for the item the
--   chest is dropped -> {dropped, unit}: Python registers a side chest only while no line makes
--   its material (P27, his answer 5) -- once one does, the chest is emptied and taken down and a
--   belt from the side feeds the cell, so it is no side feed of hers any more;
-- - scan(cid, c, acting, log_once): at most once per JUDGE_TICKS, the registered chests of
--   her surface holding under LOW, the nearest to her first: the first whose item a store gives
--   (chest_roles' chests by upkeep_feeds.store_share) gets one task -- a take_out from the store
--   of it nearest the chest and an insert into the chest (never crafted, never mined: P3) -- of
--   at most FILL less what it holds, what that store gives and what fits the chest and her
--   inventory. The small pole cell's wood chest is no store's (Zdendys's answer B, P8): the wood
--   she clears while building comes into it by her put-away (surplus_target.wood_rank), and it
--   is filled on purpose only while it holds under one stack -- then she fells the nearest
--   trees (an ensure_item step with no_pull, bounded in trees by task_pool_ensure_item and in
--   time by FELL_MAX_TICKS) for what it lacks of FELL_STACKS stacks (one trip per stack used),
--   less her own free wood above her keep (the put-away brings that; what her tasks reserve --
--   a build step's felled wood too -- is not hers to give), and inserts it; a felling that
--   ended short holds the chest off like any failure (the wood it brought goes in by the
--   put-away), only one that reached its target ends the back-off; one task
--   per companion at a time, a chest under another companion's task left to her; a failed or
--   refused task holds its chest off FAIL_BACKOFF_TICKS, doubled while it repeats (at most
--   x16), logged; why every other low
--   chest waits (no store, her inventory full, her own wood on its way) is logged and kept
--   for the upkeep status (status(cid), read by Python: B1);
-- - stop(cid, acting), has_tasks(cid): the upkeep's switch-off of a part.
-- A registered chest gone is dropped at its next read (a save without the book starts empty).
local u = require("commands.init")
local base_map = require("commands.base_map")
local ledger = require("commands.task_pool_ledger")
local R = require("commands.reservations")
local roles = require("commands.chest_roles")
local F = require("commands.upkeep_feeds")
local FuelKeep = require("commands.upkeep_fuel_keep")
local Book = require("commands.side_feed_book")

local M = {}

M.LOW = 50 -- a side-feed chest holding fewer is topped up
M.FILL = 100 -- what a top-up fills it to
-- the pole cell's wood chest: a deliberate felling fills it to this many stacks (its trigger stays
-- under one stack, his answer B: one trip for each stack the poles use), within this many ticks
M.FELL_STACKS = 2
M.FELL_MAX_TICKS = 18000
M.JUDGE_TICKS = 3600 -- a game minute between two judgements of her side feeds
M.PRIORITY = 1.01 -- an upkeep task's lowest need (upkeep_need.MIN_P)
local FAIL_BACKOFF_TICKS = 3600
local MAX_BACKOFF_DOUBLINGS = 4 -- x16
local WAIT_LOG_TICKS = 18000
M.LOG_BOOKS = { side_wait = WAIT_LOG_TICKS }
local CHEST_TYPES = { "container", "logistic-container" }
M.WOOD = Book.WOOD

function M.init()
  -- storage.upkeep.side_feed = {chests = {[unit] = {entity, item}}, felled_from = {[cid] = her
  --   wood when her felling was submitted}, tasks = {[cid] =
  --   task_id}, into = {[cid] = unit}, backoff = {[unit] = {until_tick, n}}, judged =
  --   {[cid] = the tick of her last judgement}, waits = {[cid] = {[item] = why}}}
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.side_feed or {}
  for _, k in ipairs({ "chests", "tasks", "into", "backoff", "judged", "waits", "felled_from" }) do
    s[k] = s[k] or {}
  end
  storage.upkeep.side_feed = s
  return s
end

-- Register `chest` as the side feed of `item`. Returns the reply table or nil, error.
function M.register(chest, item)
  if not (chest and chest.valid and chest.unit_number) then
    return nil, "no chest"
  end
  if chest.type ~= "container" and chest.type ~= "logistic-container" then
    return nil, "not a chest: " .. chest.name
  end
  if not (item and prototypes.item[item]) then
    return nil, "unknown item: " .. tostring(item)
  end
  M.init().chests[chest.unit_number] = { entity = chest, item = item }
  return { item = item, unit = chest.unit_number }
end

-- Drop `chest` from the side feeds (her open top-up of it is cancelled at her next scan unless
-- being acted on). Returns the reply table.
function M.unregister(chest)
  local s = M.init()
  local unit = chest.unit_number
  s.chests[unit], s.backoff[unit] = nil, nil
  return { dropped = true, unit = unit }
end

-- The count under which a side-feed chest of `item` is filled: one stack of wood (his answer
-- B), else LOW.
local function low_mark(item)
  return item == M.WOOD and prototypes.item[M.WOOD].stack_size or M.LOW
end

-- The store of `item` nearest to `near` that gives some (chest_roles' chests of it by their
-- store share: a consumer's surplus chest -- a side feed itself -- gives nothing) and its share;
-- nil when none does.
local function nearest_store(c, item, near)
  local best, best_share, best_d = nil, 0, math.huge
  for _, chest in ipairs(roles.chests_of(c.entity.surface, c.entity.force, item)) do
    local share = F.store_share(chest, item)
    local d = share > 0 and u.distance(near, chest.position) or math.huge
    if d < best_d then
      best, best_share, best_d = chest, share, d
    end
  end
  return best, best_share
end

-- The chest `unit` held off after a failure (doubled while it repeats, logged with `why`).
local function hold_off(s, unit, why)
  local off = s.backoff[unit] or { n = 0 }
  off.n = math.min(off.n + 1, MAX_BACKOFF_DOUBLINGS)
  off.until_tick = game.tick + FAIL_BACKOFF_TICKS * 2 ^ (off.n - 1)
  s.backoff[unit] = off
  log(
    string.format(
      "[ai-companion] upkeep side feed: the top-up of chest %d failed (%s) -- held off %d ticks",
      unit,
      tostring(why),
      off.until_tick - game.tick
    )
  )
end

-- The wood her failed felling still brought (she holds more than when it was submitted; the
-- put-away takes it to the chest), or 0.
local function felled_some(s, cid, c)
  local before = s.felled_from[cid]
  return before and math.max(0, c.entity.get_main_inventory().get_item_count(M.WOOD) - before) or 0
end

-- Her own task's end: a failure holds its chest off (doubled while it repeats, logged) -- a
-- felling that ended short too, though the wood it brought goes in by the put-away (logged with
-- it): only a task that reached its target ends the back-off; the record forgotten. Returns the
-- open task or nil.
local function prune(s, cid, c)
  local task_id = s.tasks[cid]
  local t = task_id and storage.tasks[task_id]
  if t and t.status == "active" then
    return t
  end
  local unit = s.into[cid]
  if t and t.status == "failed" and unit then
    local got = felled_some(s, cid, c)
    hold_off(s, unit, got > 0 and (tostring(t.error) .. "; short, " .. got .. " wood brought") or t.error)
  elseif t and t.status == "done" and unit then
    s.backoff[unit] = nil
  end
  if task_id then
    storage.tasks[task_id] = nil
  end
  s.tasks[cid], s.into[cid], s.felled_from[cid] = nil, nil, nil
  return nil
end

-- The registered chests of her surface under LOW, not held off and not under another
-- companion's open top-up, the nearest to her first: [{unit, entity, item, count}]; an entry
-- whose chest is gone dropped.
local function low_chests(s, c)
  local out, pos, taken = {}, c.entity.position, {}
  for _, unit in pairs(s.into) do
    taken[unit] = true
  end
  for unit, r in pairs(s.chests) do
    local e = r.entity
    if not (e and e.valid) then
      s.chests[unit], s.backoff[unit] = nil, nil
    elseif e.surface == c.entity.surface and not taken[unit] then
      local count = e.get_item_count(r.item)
      local off = s.backoff[unit]
      if count < low_mark(r.item) and not (off and game.tick < off.until_tick) then
        local d = u.distance(pos, e.position)
        out[#out + 1] = { unit = unit, entity = e, item = r.item, count = count, d = d }
      end
    end
  end
  table.sort(out, function(a, b)
    return a.d < b.d
  end)
  return out
end

-- How many of the low chest `low`'s item one task brings from `share` of a store: its room to
-- FILL, what the store gives, what fits the chest and her inventory.
local function amount_for(c, low, share)
  local chest_room = low.entity.get_inventory(defines.inventory.chest).get_insertable_count(low.item)
  local her_room = c.entity.get_main_inventory().get_insertable_count(low.item)
  return math.min(M.FILL - low.count, share, chest_room, her_room), her_room
end

-- The top-up steps of `low`: `count` taken out of the store `store` (never crafted, never
-- mined: P3) and put into the chest.
local function store_steps(low, store, count)
  local e = low.entity
  return {
    { type = "take_out", x = store.position.x, y = store.position.y, item = low.item, count = count },
    { type = "insert", x = e.position.x, y = e.position.y, entity = e.name, item = low.item, count = count },
  }
end

-- The top-up task of `low` (its `steps`); a refused submit holds the chest off (logged). A
-- felling books her wood at its start (felled_some).
local function submit(s, cid, c, low, steps)
  local r = ledger.submit_task(cid, steps, "upkeep", M.PRIORITY)
  if not r.task_id then
    hold_off(s, low.unit, "submit refused: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.into[cid] = r.task_id, low.unit
  if low.item == M.WOOD then
    s.felled_from[cid] = c.entity.get_main_inventory().get_item_count(M.WOOD)
  end
end

-- Why the pole cell's low wood chest `low` gets no felling now, or nil with its steps (module
-- header): the nearest trees felled for what it lacks of a stack, less her own free wood above
-- her keep, and that put in.
local function fell_plan(cid, c, low)
  local inv = c.entity.get_main_inventory()
  -- (her free wood: what her tasks reserve -- a build step's felled wood too -- is theirs)
  local have = math.max(0, inv.get_item_count(M.WOOD) - R.get(cid, M.WOOD))
  local above_keep = math.max(0, have - FuelKeep.wood_keep(c))
  local chest_room = low.entity.get_inventory(defines.inventory.chest).get_insertable_count(M.WOOD)
  local her_room = inv.get_insertable_count(M.WOOD)
  local fill = M.FELL_STACKS * prototypes.item[M.WOOD].stack_size
  local want = math.min(fill - low.count - above_keep, chest_room, her_room)
  if above_keep > 0 and want <= 0 then
    return "her own wood above her keep goes in by the put-away"
  end
  if her_room <= 0 then
    return "her inventory has no room for it -- the felling skipped"
  end
  if want <= 0 then
    return "its chest takes no more"
  end
  local e = low.entity
  return nil, {
    {
      type = "ensure_item",
      item = M.WOOD,
      count = have + want,
      no_pull = true,
      max_ticks = M.FELL_MAX_TICKS,
    },
    { type = "insert", x = e.position.x, y = e.position.y, entity = e.name, item = M.WOOD, count = want },
  }
end

-- Why the low chest `low` gets no task now, or nil with its steps.
local function plan_for(cid, c, low)
  if low.item == M.WOOD then
    return fell_plan(cid, c, low)
  end
  local store, share = nearest_store(c, low.item, low.entity.position)
  if not store then
    return "no store holds any -- it waits for its production (never crafted by hand)"
  end
  local count, her_room = amount_for(c, low, share)
  if her_room <= 0 then
    return "her inventory has no room for it -- the fill skipped"
  end
  if count <= 0 then
    return "its chest takes no more"
  end
  return nil, store_steps(low, store, count)
end

-- One judgement: the nearest low chest with a store gets its task; the reason every other low
-- chest's item waits is kept for the status (M.status) and logged.
local function judge(s, cid, c, log_once)
  local waits, chosen = {}, false
  for _, low in ipairs(low_chests(s, c)) do
    local why, steps = plan_for(cid, c, low)
    if why then
      waits[low.item] = waits[low.item] or why
    elseif not chosen then
      chosen = true
      submit(s, cid, c, low, steps)
    end
  end
  s.waits[cid] = waits
  for item, why in pairs(waits) do
    log_once("side_wait", cid, item, WAIT_LOG_TICKS, "upkeep side feed: a side-feed chest of " .. item .. ": "
      .. why)
  end
end

-- The side-feed scan of one companion (module header).
function M.scan(cid, c, acting, log_once)
  local s = M.init()
  local open = prune(s, cid, c)
  if open then
    -- (a chest gone under an open task: the task cancelled unless being acted on)
    local r = s.chests[s.into[cid]]
    if not (r and r.entity and r.entity.valid) and not acting(s.tasks[cid]) then
      ledger.cancel_task(s.tasks[cid], "upkeep side feed: its chest is gone")
      storage.tasks[s.tasks[cid]] = nil
      s.tasks[cid], s.into[cid], s.felled_from[cid] = nil, nil, nil
    end
    return
  end
  if game.tick - (s.judged[cid] or -M.JUDGE_TICKS) < M.JUDGE_TICKS then
    return
  end
  s.judged[cid] = game.tick
  judge(s, cid, c, log_once)
end

-- Her side feeds' waits for the upkeep status: {[item] = why} of her last judgement (Python
-- notes them on its [WHY] record, B1).
function M.status(cid)
  local s = storage.upkeep and storage.upkeep.side_feed
  return (s and s.waits and s.waits[cid]) or {}
end

-- Whether the companion has a side-feed task record (upkeep.tick: cleaned up while off).
function M.has_tasks(cid)
  local s = storage.upkeep and storage.upkeep.side_feed
  return s ~= nil and s.tasks[cid] ~= nil
end

-- Upkeep switched off: her open task cancelled unless being acted on (its record then kept
-- until it ended); her judgement time dropped.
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
  s.tasks[cid], s.into[cid], s.judged[cid], s.waits[cid] = nil, nil, nil, nil
  s.felled_from[cid] = nil
end

-- The chest nearest to (x, y) within half a tile, or nil (the base map's).
local function chest_at(x, y)
  return base_map.nearest(game.surfaces[1], { x = x, y = y }, 0.5, CHEST_TYPES)
end

commands.add_command("fac_side_feed", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)%s+(%S+)$", cmd.parameter)
    local x, y = tonumber(args[1]), tonumber(args[2])
    local chest = chest_at(x, y)
    if not chest then
      u.json_response({ error = "no chest at " .. x .. "," .. y })
      return
    end
    if args[3] == "-" then
      u.json_response(M.unregister(chest))
      return
    end
    local r, err = M.register(chest, args[3])
    u.json_response(r or { error = err })
  end)
end)

return M
