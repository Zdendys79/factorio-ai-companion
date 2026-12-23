-- A full output emptied by the mod (factorio-ai docs/furnace_output_relief.md, P4: collecting
-- outputs is her upkeep; P9: a full furnace never jams the production; Zdendys: Python is the
-- designer and site manager -- when, from where, to where, never how). Two kinds of full output,
-- on the upkeep's scan, from the base map (commands/base_map.lua) and the chest roles:
-- - a furnace or an assembler whose output holds RELIEF_SHARE of a stack of its product is about
--   to stop (a furnace's drill with it); the stock band does not help while her stock is above
--   half a stack -- not one she may not take from (item_sources.share_of: an inserter picks from
--   it for a line, the controller loads it, a stock task is about to take from it);
-- - a smelting unit's output chest (its plates' store, filled by an inserter from its furnace)
--   holding upkeep_relief_chests.FILL_SHARE of what it may hold -- not one an inserter takes
--   from (it feeds a belt or a machine: those plates are the line's), not a controller-owned
--   one; one trip takes upkeep_relief_chests.take_bound at most.
-- An output closed to her (item_sources.open_place) is none of them.
-- The nearest such output is emptied: one task of two steps, "take_out" there and "insert" into
-- the nearest chest of the item that gives what it holds -- a store, a supply chest, a central
-- surplus chest: the builds fetch from it -- or a consumer's or a belt's surplus chest that is
-- short; any other surplus chest of it only when none of those has room (upkeep_surplus.
-- relief_chest, surplus_target.relief_rank: within upkeep_surplus.RADIUS of the output first,
-- a better rank anywhere before a worse one near); never a unit's output chest -- that only
-- moves the stop to that unit. With no such chest with
-- room anywhere Python is asked for a surplus chest (the "surplus" job-end event) and nothing is
-- taken -- never plates she cannot put away.
-- One open task at a time, also while a build of hers is ready: the task's priority doubles as the
-- put-away's does (upkeep_surplus.DOUBLING_TICKS), counted from the tick the output was first seen
-- full and kept up to date on every scan, so between a build's steps every full output's turn comes.
-- Only the time she could have emptied it counts: it starts anew after a failed task's hold and while
-- no chest has room for its item (else the first trip possible again would outrank the arms and the
-- starving burners); and while a wave hits her surface (attack_book.hot) the priority stays at
-- PRIORITY: the base is defended first (P28). What the task is to take is no reservation of it before
-- she holds it (task_pool_ledger), so the plates a build's step fetches meanwhile are the build's.
-- An output another companion's relief is about to empty is left to her; a failed task holds its
-- output off (upkeep_part.hold_off), logged.
local u = require("commands.init")
local ledger = require("commands.task_pool_ledger")
local Part = require("commands.upkeep_part")
local Served = require("commands.upkeep_served")
local BackOff = require("commands.back_off")
local Sources = require("commands.item_sources")
local base_map = require("commands.base_map")
local Surplus = require("commands.upkeep_surplus")
local Chests = require("commands.upkeep_relief_chests")
local pos_key = require("commands.map_keys").pos_key
local attack_book = require("commands.attack_book")
local priority = require("commands.priority")

local M = {}

M.RELIEF_SHARE = 0.8 -- an output at or above this share of a stack is full enough
M.MIN_TAKE = 10 -- not worth a walk below this many plates (her room or the chest's)
M.MAX_TRIES = 3 -- searches for a chest a scan
M.PRIORITY = 0.6 -- when the output fills: above the surplus band (0.5), below every need of the upkeep

function M.init()
  -- storage.upkeep.relief = {tasks = {[cid] = task_id}, from = {[cid] = "x,y|item"},
  --   backoff = {[cid] = {["x,y|item"] = its hold (upkeep_part.hold_off)}},
  --   since = {[cid] = {["x,y|item"] = the tick that output's age counts from}}}
  return Part.record("relief", { "tasks", "from", "backoff", "since" })
end

local MACHINES = { "furnace", "assembling-machine" }

local function key_of(e, item)
  return pos_key(e.position) .. "|" .. item
end

-- The item of `inv` that fills RELIEF_SHARE of its stack (the largest share), and its count.
local function full_item(inv)
  local best, best_share, best_n = nil, 0, 0
  for _, it in pairs(inv.get_contents()) do
    local share = it.count / prototypes.item[it.name].stack_size
    if share >= M.RELIEF_SHARE and share > best_share then
      best, best_share, best_n = it.name, share, it.count
    end
  end
  return best, best_n
end

-- The full output of `e` she may empty (module header): its item and count, or nil.
local function output_to_empty(e, off)
  local inv = e.valid and e.get_inventory(defines.inventory.crafter_output)
  if not inv or inv.is_empty() then
    return nil
  end
  local item, n = full_item(inv)
  if not item or not Sources.open_place(e) or Sources.share_of(e, item) == 0 then
    return nil
  end
  if BackOff.held(off, key_of(e, item)) then
    return nil
  end
  return item, n
end

-- The full outputs (module header) -- the machines' and the units' output chests (a chest's
-- entry marked `chest`) --, not held off, nearest first: [{e, item, n, d, key, chest}].
local function full_outputs(c, off)
  local pos = c.entity.position
  local machines = base_map.find { surface = c.entity.surface, force = c.entity.force, type = MACHINES }
  local out = Chests.full_chests(c, off)
  for _, full in ipairs(out) do
    full.chest, full.key = true, key_of(full.e, full.item)
  end
  for _, e in ipairs(machines) do
    local item, n = output_to_empty(e, off)
    if item then
      out[#out + 1] = { e = e, item = item, n = n, d = u.distance(pos, e.position), key = key_of(e, item) }
    end
  end
  table.sort(out, function(a, b)
    return a.d < b.d
  end)
  return out
end

-- The tick each of the full outputs `fulls` was first seen full noted in `since`; one no longer full
-- or held off forgotten.
local function note_since(since, fulls)
  local full_now = {}
  for _, full in ipairs(fulls) do
    full_now[full.key] = true
    since[full.key] = since[full.key] or game.tick
  end
  for key in pairs(since) do
    if not full_now[key] then
      since[key] = nil
    end
  end
end

-- The open task `t` of companion `c` for an output full since tick `since` aged (module header).
local function age(t, since, c)
  t.aged_from = since
  t.priority = attack_book.hot(c.entity.surface.index) and M.PRIORITY
    or priority.doubled(M.PRIORITY, since, Surplus.DOUBLING_TICKS)
end

-- Her own task's end: a failure holds its output off (logged), a success ends the back-off; the
-- record forgotten. Returns the open task or nil.
local function prune(s, cid, c, off)
  local key = s.from[cid]
  local open = Part.ended(s.tasks, cid, function(t)
    if key and t.status == "failed" then
      local ticks = Part.hold_off(off, key, t.error, c.entity)
      local text = "[ai-companion] upkeep relief: emptying %s failed (%s) -- held off %d ticks"
      log(string.format(text, key, tostring(t.error), ticks))
    elseif key and t.status == "done" then
      off[key] = nil
    end
  end)
  if not open then
    s.from[cid] = nil
  end
  return open
end

-- What one trip takes of the full output `full` (full_outputs' entry) at most.
local function trip_of(full)
  return full.chest and math.min(full.n, Chests.take_bound(full.item)) or full.n
end

-- The two-step task emptying the full output `full` into the chest `box`; whether it was submitted.
local function submit_relief(cid, c, s, full, box)
  local src, item, n = full.e, full.item, trip_of(full)
  -- (what the chest takes and what fits her inventory beyond her own stock: the take may
  -- bring less, the insert step is optional and puts in what it brought)
  local count = math.min(
    n,
    box.get_inventory(defines.inventory.chest).get_insertable_count(item),
    c.entity.get_main_inventory().get_insertable_count(item)
  )
  if count < M.MIN_TAKE then
    return false
  end
  local r = ledger.submit_task(cid, {
    {
      type = "take_out",
      x = src.position.x,
      y = src.position.y,
      entity = src.name,
      item = item,
      count = count,
    },
    {
      type = "insert",
      x = box.position.x,
      y = box.position.y,
      entity = box.name,
      item = item,
      count = count,
      brought = true,
      optional = true,
    },
  }, "upkeep", M.PRIORITY)
  if r.task_id then
    s.tasks[cid], s.from[cid] = r.task_id, full.key
    age(storage.tasks[r.task_id], s.since[cid][full.key], c)
    return true
  end
  u.log_error("upkeep relief: submit for " .. item .. " failed: " .. tostring(r.error), "upkeep")
  return false
end

-- The age of every one of `fulls` holding `item` started anew: no chest takes it now.
local function restart_age(since, fulls, item)
  for _, full in ipairs(fulls) do
    if full.item == item then
      since[full.key] = game.tick
    end
  end
end

-- The nearest of the full outputs `fulls` no other companion's relief is about to empty relieved into
-- a chest with room for its item; with none anywhere (Python is then asked for a surplus chest,
-- upkeep_surplus.relief_chest) the outputs of that item are passed for the next. MAX_TRIES searches.
local function relieve_nearest(cid, c, s, fulls)
  local others = Served.by_others(s.tasks, cid, function(other)
    return s.from[other]
  end)
  local since, no_chest, tries = s.since[cid], {}, 0
  for _, full in ipairs(fulls) do
    if tries >= M.MAX_TRIES then
      return
    end
    if not others[full.key] and not no_chest[full.item] then
      tries = tries + 1
      local box = Surplus.relief_chest(cid, c, full.item, trip_of(full), full.e.position)
      if box and submit_relief(cid, c, s, full, box) then
        return
      end
      if box then
        since[full.key] = game.tick -- (no room worth a walk, hers or the chest's: as with no chest)
      else
        no_chest[full.item] = true
        restart_age(since, fulls, full.item)
      end
    end
  end
end

-- The relief scan of one companion (module header; the upkeep's `acting` and `log_once` unused:
-- nothing here is cancelled or repeats).
function M.scan(cid, c, _acting, _log_once)
  local s = M.init()
  local off = Part.per(s.backoff, cid)
  local open = prune(s, cid, c, off)
  local fulls = full_outputs(c, off)
  note_since(Part.per(s.since, cid), fulls)
  if open then
    age(open, open.aged_from or game.tick, c)
    return
  end
  relieve_nearest(cid, c, s, fulls)
end

-- Whether the companion has a relief task record left (upkeep.tick: cleaned up while off).
function M.has_tasks(cid)
  return Part.has_tasks("relief", cid)
end

-- Upkeep switched off: its open task not being acted on cancelled, its record cleared once
-- it ended, its back-offs and its outputs' ticks dropped.
function M.stop(cid, acting)
  local s = M.init()
  if Part.cancel_or_forget(s.tasks, cid, acting, Part.SWITCHED_OFF) then
    s.from[cid] = nil
  end
  s.backoff[cid], s.since[cid] = nil, nil
end

-- Why: a companion that comes under a used id could not have emptied what was full before she came.
-- What: the outputs' ticks and back-offs of a gone companion dropped, and which output her task was
-- for: her failed task then holds no output off for the next one.
function M.forget(cid)
  local s = M.init()
  s.from[cid], s.backoff[cid], s.since[cid] = nil, nil, nil
end

return M
