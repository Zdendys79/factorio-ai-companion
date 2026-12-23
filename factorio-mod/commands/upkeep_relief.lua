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
-- Not while a build / relocate / dismantle task of hers is ready (upkeep_stock.building);
-- one open task at a time; a failed one holds its output off (upkeep_part.hold_off), logged.
local u = require("commands.init")
local ledger = require("commands.task_pool_ledger")
local Part = require("commands.upkeep_part")
local BackOff = require("commands.back_off")
local Sources = require("commands.item_sources")
local Stock = require("commands.upkeep_stock")
local base_map = require("commands.base_map")
local Surplus = require("commands.upkeep_surplus")
local Chests = require("commands.upkeep_relief_chests")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.RELIEF_SHARE = 0.8 -- an output at or above this share of a stack is full enough
M.MIN_TAKE = 10 -- not worth a walk below this many plates (her room or the chest's)
M.MAX_TRIES = 3 -- full outputs tried a scan (each a search for a chest)
M.PRIORITY = 0.6 -- above the surplus band (0.5), below every need of the upkeep

function M.init()
  -- storage.upkeep.relief = {tasks = {[cid] = task_id}, from = {[cid] = "x,y|item"},
  --   backoff = {[cid] = {["x,y|item"] = its hold (upkeep_part.hold_off)}}}
  return Part.record("relief", { "tasks", "from", "backoff" })
end

local MACHINES = { "furnace", "assembling-machine" }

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
  if BackOff.held(off, pos_key(e.position) .. "|" .. item) then
    return nil
  end
  return item, n
end

-- The full outputs (module header) -- the machines' and the units' output chests (a chest's
-- entry marked `chest`) --, not held off, nearest first: [{e, item, n, d, chest}].
local function full_outputs(c, machines, off)
  local pos = c.entity.position
  local out = Chests.full_chests(c, off)
  for _, full in ipairs(out) do
    full.chest = true
  end
  for _, e in ipairs(machines) do
    local item, n = output_to_empty(e, off)
    if item then
      out[#out + 1] = { e = e, item = item, n = n, d = u.distance(pos, e.position) }
    end
  end
  table.sort(out, function(a, b)
    return a.d < b.d
  end)
  return out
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

-- The two-step task emptying a full output (`full`: {e, item, n, chest}) into a chest that
-- takes it (none with room anywhere: Python is asked for a surplus chest,
-- upkeep_surplus.relief_chest); whether it was submitted.
local function submit_relief(cid, c, s, full)
  local src, item, n = full.e, full.item, full.n
  if full.chest then
    n = math.min(n, Chests.take_bound(item))
  end
  local box = Surplus.relief_chest(cid, c, item, n, src.position)
  if not box then
    return false
  end
  -- (what the chest takes and what fits her inventory beyond her own stock: the take may
  -- bring less, the insert step is optional and puts in what she holds)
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
      optional = true,
    },
  }, "upkeep", M.PRIORITY)
  if r.task_id then
    s.tasks[cid], s.from[cid] = r.task_id, pos_key(src.position) .. "|" .. item
    return true
  end
  u.log_error("upkeep relief: submit for " .. item .. " failed: " .. tostring(r.error), "upkeep")
  return false
end

-- The relief scan of one companion (module header). `acting(task_id)`: whether that task
-- is her current step; `log_once` is the upkeep's log books (unused: nothing here repeats).
function M.scan(cid, c, acting, _log_once)
  local s = M.init()
  local off = Part.per(s.backoff, cid)
  local open = prune(s, cid, c, off)
  if Stock.building(cid) then
    if Part.cancel_or_forget(s.tasks, cid, acting, "upkeep relief: a build is ready") then
      s.from[cid] = nil
    end
    return
  end
  if open then
    return
  end
  local machines = base_map.find { surface = c.entity.surface, force = c.entity.force, type = MACHINES }
  -- (the nearest first; one whose item no chest takes is passed for the next, MAX_TRIES at
  -- most: each try searches the chests)
  for i, full in ipairs(full_outputs(c, machines, off)) do
    if i > M.MAX_TRIES or submit_relief(cid, c, s, full) then
      return
    end
  end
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
