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
--   inventory; one task per companion at a time, a chest under another companion's task left to
--   her; a failed or refused task holds its chest off FAIL_BACKOFF_TICKS, doubled while it
--   repeats (at most x16), logged; why every other low chest waits (no store, her inventory full)
--   is logged and kept for the upkeep status (status(cid), read by Python: B1);
-- - stop(cid, acting), has_tasks(cid): the upkeep's switch-off of a part.
-- A registered chest gone is dropped at its next read (a save without the book starts empty).
local u = require("commands.init")
local base_map = require("commands.base_map")
local ledger = require("commands.task_pool_ledger")
local roles = require("commands.chest_roles")
local F = require("commands.upkeep_feeds")

local M = {}

M.LOW = 50 -- a side-feed chest holding fewer is topped up
M.FILL = 100 -- what a top-up fills it to
M.JUDGE_TICKS = 3600 -- a game minute between two judgements of her side feeds
M.PRIORITY = 1.01 -- an upkeep task's lowest need (upkeep_need.MIN_P)
local FAIL_BACKOFF_TICKS = 3600
local MAX_BACKOFF_DOUBLINGS = 4 -- x16
local WAIT_LOG_TICKS = 18000
M.LOG_BOOKS = { side_wait = WAIT_LOG_TICKS }
local CHEST_TYPES = { "container", "logistic-container" }

function M.init()
  -- storage.upkeep.side_feed = {chests = {[unit] = {entity, item}}, tasks = {[cid] =
  --   task_id}, into = {[cid] = unit}, backoff = {[unit] = {until_tick, n}}, judged =
  --   {[cid] = the tick of her last judgement}, waits = {[cid] = {[item] = why}}}
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.side_feed or {}
  for _, k in ipairs({ "chests", "tasks", "into", "backoff", "judged", "waits" }) do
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

-- Her own task's end: a failure holds its chest off (doubled while it repeats, logged), a
-- success ends the back-off; the record forgotten. Returns the open task or nil.
local function prune(s, cid)
  local task_id = s.tasks[cid]
  local t = task_id and storage.tasks[task_id]
  if t and t.status == "active" then
    return t
  end
  local unit = s.into[cid]
  if t and t.status == "failed" and unit then
    hold_off(s, unit, t.error)
  elseif t and t.status == "done" and unit then
    s.backoff[unit] = nil
  end
  if task_id then
    storage.tasks[task_id] = nil
  end
  s.tasks[cid], s.into[cid] = nil, nil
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
      if count < M.LOW and not (off and game.tick < off.until_tick) then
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

-- The top-up task of `low`: `count` taken out of the store `store` (never crafted, never mined:
-- P3) and put into the chest; a refused submit holds the chest off (logged).
local function submit(s, cid, low, store, count)
  local e = low.entity
  local r = ledger.submit_task(cid, {
    { type = "take_out", x = store.position.x, y = store.position.y, item = low.item, count = count },
    { type = "insert", x = e.position.x, y = e.position.y, entity = e.name, item = low.item, count = count },
  }, "upkeep", M.PRIORITY)
  if not r.task_id then
    hold_off(s, low.unit, "submit refused: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.into[cid] = r.task_id, low.unit
end

-- Why the low chest `low` gets no task now, or nil with the store and the count it gets.
local function plan_for(c, low)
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
  return nil, store, count
end

-- One judgement: the nearest low chest with a store gets its task; the reason every other low
-- chest's item waits is kept for the status (M.status) and logged.
local function judge(s, cid, c, log_once)
  local waits, chosen = {}, false
  for _, low in ipairs(low_chests(s, c)) do
    local why, store, count = plan_for(c, low)
    if why then
      waits[low.item] = waits[low.item] or why
    elseif not chosen then
      chosen = true
      submit(s, cid, low, store, count)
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
  local open = prune(s, cid)
  if open then
    -- (a chest gone under an open task: the task cancelled unless being acted on)
    local r = s.chests[s.into[cid]]
    if not (r and r.entity and r.entity.valid) and not acting(s.tasks[cid]) then
      ledger.cancel_task(s.tasks[cid], "upkeep side feed: its chest is gone")
      storage.tasks[s.tasks[cid]] = nil
      s.tasks[cid], s.into[cid] = nil, nil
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
