-- A full output emptied by the mod (factorio-ai docs/furnace_output_relief.md, P4: collecting
-- outputs is her upkeep; P9: a full furnace never jams the production; Zdendys: Python is the
-- designer and site manager -- when, from where, to where, never how). Two kinds of full output,
-- on the upkeep's scan, from the base map (commands/base_map.lua) and the chest roles:
-- - a furnace or an assembler whose output holds RELIEF_SHARE of a stack of its product is about
--   to stop (a furnace's drill with it); the stock band does not help while her stock is above
--   half a stack -- not one she may not take from (item_sources.share_of: an inserter picks from
--   it for a line, a stock task is about to take from it);
-- - a smelting unit's output chest (its plates' store, filled by an inserter from its furnace)
--   holding upkeep_relief_chests.FILL_SHARE of what it may hold -- not one an inserter takes
--   from (it feeds a belt or a machine: those plates are the line's); one trip takes
--   upkeep_relief_chests.take_bound at most.
-- An output closed to her (item_sources.open_place) is none of them.
-- The nearest such output is emptied: one task of two steps, "take_out" there and "insert" into
-- the nearest chest of the item that gives what it holds -- a store, a supply chest, a central
-- surplus chest: the builds fetch from it -- or a consumer's or a belt's surplus chest that is
-- short; any other surplus chest of it only when none of those has room (upkeep_surplus.
-- relief_chest, surplus_target.relief_rank: within upkeep_surplus.RADIUS of the output first,
-- a better rank anywhere before a worse one near); never a unit's output chest -- that only
-- moves the stop to that unit. With no such chest with
-- room anywhere Python is asked for a surplus chest (upkeep_surplus_ask: a state) and nothing is
-- taken -- never plates she cannot put away.
-- One open task at a time, also while a build of hers is ready, at the fixed PRIORITY, which never
-- ages: below every build and every need of the upkeep, near or far, so it goes when none of them
-- can. Once she carries what she took it ages as every other task: those plates are no build's
-- while she holds them.
-- What empties these outputs for good is the belt a build lays to the plates' consumers, so no
-- trip of theirs holds a build up (P13, P2), and a build short of plates takes them from these very
-- outputs (item_sources). What the task is to take is no reservation of it before
-- she holds it (task_pool_ledger), so the plates a build's step fetches meanwhile are the build's.
-- An output another companion's relief is about to empty is left to her, one whose machine a task is
-- about to pick up (open_fills) to that task, which brings what it holds; a failed task holds its
-- output off (upkeep_part.hold_off), logged.
local u = require("commands.init")
local ledger = require("commands.task_pool_ledger")
local Part = require("commands.upkeep_part")
local Served = require("commands.upkeep_served")
local BackOff = require("commands.back_off")
local open_fills = require("commands.open_fills")
local Sources = require("commands.item_sources")
local base_map = require("commands.base_map")
local Surplus = require("commands.upkeep_surplus")
local Chests = require("commands.upkeep_relief_chests")
local pos_key = require("commands.map_keys").pos_key
local kinds = require("commands.entity_kinds")

local M = {}

M.RELIEF_SHARE = 0.8 -- an output at or above this share of a stack is full enough
M.MIN_TAKE = 10 -- not worth a walk below this many plates (her room or the chest's)
M.MAX_TRIES = 3 -- searches for a chest a scan
M.PRIORITY = 0.6 -- counts as 1, the least of all, from everywhere (priority.effective)

function M.init()
  -- storage.upkeep.relief = {tasks = {[cid] = task_id}, from = {[cid] = "x,y|item"},
  --   backoff = {[cid] = {["x,y|item"] = its hold (upkeep_part.hold_off)}}}
  return Part.record("relief", { "tasks", "from", "backoff" })
end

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
  if not item or BackOff.held(off, key_of(e, item)) then
    return nil
  end
  if not Sources.open_place(e) or Sources.share_of(e, item) == 0 then
    return nil
  end
  return item, n
end

-- The full outputs (module header) -- the machines' and the units' output chests (a chest's
-- entry marked `chest`) --, not held off, nearest first: [{e, item, n, d, key, chest}].
local function full_outputs(c, off)
  local pos = c.entity.position
  local machines = base_map.find { surface = c.entity.surface, force = c.entity.force, type = kinds.MAKERS }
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

-- The open task `t` at the relief's fixed priority until its take is done, aged from then on
-- (module header).
local function never_aged(t)
  if t.cursor <= 1 then
    local now = game.tick
    t.aged_from, t.given_tick, t.priority = now, now, M.PRIORITY
  else
    t.aged_from = nil
  end
end

-- Her own task's end: a failure holds its output off (logged), a success ends the back-off; the
-- record forgotten. Returns the open task or nil.
local function prune(s, cid, c, off)
  local key = s.from[cid]
  local open = Part.ended(s.tasks, cid, function(t)
    if key and t.status == "failed" then
      local ticks = Part.hold_off(off, key, t.cause, c.entity)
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
    never_aged(storage.tasks[r.task_id])
    return true
  end
  u.log_error("upkeep relief: submit for " .. item .. " failed: " .. tostring(r.error), "upkeep")
  return false
end

-- The nearest of the full outputs `fulls` no other companion's relief is about to empty relieved into
-- a chest with room for its item; with none anywhere (Python is then asked for a surplus chest,
-- upkeep_surplus.relief_chest) the outputs of that item are passed for the next. MAX_TRIES searches.
local function relieve_nearest(cid, c, s, fulls)
  local others = Served.by_others(s.tasks, cid, function(other)
    return s.from[other]
  end)
  local no_chest, tries = {}, 0
  local removals = open_fills.removals()
  for _, full in ipairs(fulls) do
    if tries >= M.MAX_TRIES then
      return
    end
    local passed = others[full.key] or no_chest[full.item] or open_fills.goes(removals, full.e)
    if not passed then
      tries = tries + 1
      local trip = trip_of(full)
      local box = Surplus.relief_chest(cid, c, full.item, trip, full.e.position, math.min(trip, M.MIN_TAKE))
      if box and submit_relief(cid, c, s, full, box) then
        return
      end
      no_chest[full.item] = box == nil
    end
  end
end

-- The relief scan of one companion (module header; the upkeep's `acting` and `log_once` unused:
-- nothing here is cancelled or repeats).
function M.scan(cid, c, _acting, _log_once)
  local s = M.init()
  local off = Part.per(s.backoff, cid)
  local open = prune(s, cid, c, off)
  if open then
    never_aged(open)
    return
  end
  relieve_nearest(cid, c, s, full_outputs(c, off))
end

-- Whether the companion has a relief task record left (upkeep.tick: cleaned up while off).
function M.has_tasks(cid)
  return Part.has_tasks("relief", cid)
end

-- Upkeep switched off: its open task not being acted on cancelled, its record cleared once
-- it ended, its back-offs dropped.
function M.stop(cid, acting)
  local s = M.init()
  if Part.cancel_or_forget(s.tasks, cid, acting, Part.SWITCHED_OFF) then
    s.from[cid] = nil
  end
  s.backoff[cid] = nil
end

return M
