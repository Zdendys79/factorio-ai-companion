-- Room made in her inventory on request (factorio-ai docs/game_principles.md P8: what she
-- carries is the mod's business). A job that cannot go on with her inventory full asks
-- for empty slots by a deadline: an ensure_item step waiting for room for its item
-- (task_pool_ensure_waits.room_wait), her walk passing an obstacle whose yield finds no
-- slot (walk_obstacles), the controller before a fetch or the lift of a store chest
-- (/fac_make_room). The surplus scan (upkeep_surplus.lua) then puts away, one deposit at a
-- time, the item she holds most stacks of beyond what tasks reserved, the controller holds
-- and its floor (a stock item's keep: the stock band would fetch it back) -- into its
-- store, surplus chest or (an ore) its furnace -- also while a build of hers is ready (the
-- surplus band waits then; the build may be the one waiting for room). Never what a task
-- in an ensure_item step still needs (the items of its ensure stack and of its ensure_item
-- steps ahead, and every ingredient of their recipes: what it crafts from), nor the
-- upkeep's own fuels. A request ends once her empty slots reach it, at its deadline, or at
-- once when nothing may go (logged each way).
--
-- storage.upkeep.room = {[cid] = {slots, until, why, next_try}}: one request a companion;
-- a second one keeps the larger slot count and the later deadline.
local u = require("commands.init")
local base_map = require("commands.base_map")
local task_book = require("commands.task_book")
local Fit = require("commands.recipe_fit")

local M = {}

M.MAX_TICKS = 36000 -- the longest deadline a request may carry (10 game minutes)
-- not put away for room: the upkeep's own fuels (their own keeps: upkeep_fuel_keep) --
-- coal she carries for hand fuelling, wood for the fuel belts
M.NOT_FOR_ROOM = { coal = true, wood = true }

local function book()
  storage.upkeep = storage.upkeep or {}
  storage.upkeep.room = storage.upkeep.room or {}
  return storage.upkeep.room
end

-- Whether her inventory takes what mining `o` yields (an ore tile, a tree, a rock): the one test of
-- every job that mines -- the gather, the harvest, the walk's and a build's clearing. Each item
-- product's amount (its most) fits -- the room left in its part stacks first, the rest in empty
-- slots counted across all the products (a huge rock's stone and coal do not both fit in one slot).
-- can_insert would answer whether SOME fit: a stack of 99 wood takes 1 of a tree's 4, and the tree
-- then never comes down.
function M.room_for(inv, o)
  local empty, slots = inv.count_empty_stacks(), 0
  for _, p in ipairs(o.prototype.mineable_properties.products or {}) do
    if p.type == "item" then
      local n = p.amount or p.amount_max or 1
      local stack = prototypes.item[p.name].stack_size
      local in_parts = math.max(0, inv.get_insertable_count(p.name) - empty * stack)
      if n > in_parts then
        slots = slots + math.ceil((n - in_parts) / stack)
      end
    end
  end
  return slots <= empty
end

-- The reason every job that ends or fails for want of room gives (its start is
-- factorio-ai's companion_tasks.NO_ROOM_REASON).
function M.no_room_for(item)
  return "no room in her inventory for " .. item
end

-- Ask for `slots` empty slots in companion `cid`'s inventory within `ticks` ticks (capped
-- at MAX_TICKS); `why`: for the log. Returns the request {slots, until}.
function M.request(cid, slots, ticks, why)
  local rooms = book()
  local deadline = game.tick + math.min(math.max(1, ticks), M.MAX_TICKS)
  local old = rooms[cid]
  if old then
    old.slots = math.max(old.slots, slots)
    old["until"] = math.max(old["until"], deadline)
    return { slots = old.slots, ["until"] = old["until"] }
  end
  rooms[cid] = { slots = slots, ["until"] = deadline, why = why }
  log(
    string.format(
      "[ai-companion] room: %d empty slot(s) asked for companion %s by tick %d (%s)",
      slots,
      tostring(cid),
      deadline,
      tostring(why)
    )
  )
  return { slots = slots, ["until"] = deadline }
end

-- The same request for the companion owning character `entity` (a walk knows only her
-- body); nothing when she is no companion.
function M.request_of(entity, slots, ticks, why)
  for cid, c in pairs(storage.companions or {}) do
    if c.entity == entity then
      return M.request(cid, slots, ticks, why)
    end
  end
  return nil
end

-- Companion `cid`'s request ended now (`why` logged).
function M.drop(cid, why)
  local rooms = book()
  local r = rooms[cid]
  if not r then
    return
  end
  rooms[cid] = nil
  u.log_error(
    string.format(
      "room: the request for companion %s (%s) dropped -- %s",
      tostring(cid),
      tostring(r.why),
      why
    ),
    "upkeep"
  )
end

-- Companion `cid`'s open request, or nil -- one met (her empty slots reach it) or past its
-- deadline dropped (logged). `inv`: her main inventory.
function M.open(cid, inv)
  local r = book()[cid]
  if not r then
    return nil
  end
  local empty = inv.count_empty_stacks()
  if empty >= r.slots then
    book()[cid] = nil
    log(string.format("[ai-companion] room: %d empty slot(s) for companion %s -- met", empty, tostring(cid)))
    return nil
  end
  if game.tick >= r["until"] then
    M.drop(cid, string.format("%d of %d empty slot(s) by its deadline", empty, r.slots))
    return nil
  end
  return r
end

-- The items no room put-away of companion `cid` takes: of each of her active tasks in an
-- ensure_item step (its ensure stack stands) the items of that stack and of its
-- ensure_item steps from the cursor on, with their recipe trees.
function M.protected(cid)
  local out = {}
  for _, t in task_book.open_of(cid) do
    local stack = t.ctx and t.ctx.ensure_stack
    if stack then
      for _, need in ipairs(stack) do
        Fit.parts_of(need.item, nil, out)
      end
      for i = t.cursor, #t.steps do
        local step = t.steps[i]
        if step.type == "ensure_item" and step.item then
          Fit.parts_of(step.item, nil, out)
        end
      end
    end
  end
  return out
end

-- The used slots of the chest nearest (x, y) within half a tile on `surface` -- what its
-- lift puts into her inventory -- and whether a chest stands there.
function M.chest_slots(surface, x, y)
  local best = base_map.nearest(surface, { x = x, y = y }, 0.5, { "container", "logistic-container" })
  local inv = best and best.get_inventory(defines.inventory.chest)
  return inv and (#inv - inv.count_empty_stacks()) or 0, best ~= nil
end

-- What may go for a room request: [{item, free, stacks}] most stacks first (then by name)
-- -- every item she holds but the fuels and the `protected` set, with what is above its
-- floor: `free_of(item)` (beyond reservations and holds) less `floor_of(item)`.
function M.candidates(inv, protected, free_of, floor_of)
  local out, seen = {}, {}
  for _, it in pairs(inv.get_contents()) do
    local proto = prototypes.item[it.name]
    if proto and not seen[it.name] and not M.NOT_FOR_ROOM[it.name] and not protected[it.name] then
      seen[it.name] = true
      local free = math.min(free_of(it.name), inv.get_item_count(it.name)) - floor_of(it.name)
      if free > 0 then
        out[#out + 1] = { item = it.name, free = free, stacks = free / proto.stack_size }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.stacks ~= b.stacks then
      return a.stacks > b.stacks
    end
    return a.item < b.item
  end)
  return out
end

-- How many of a candidate go for the request: enough whole stacks for the slots still
-- missing, at most what may go of it.
function M.amount(cand, r, inv)
  local missing = math.max(1, r.slots - inv.count_empty_stacks())
  return math.min(cand.free, missing * prototypes.item[cand.item].stack_size)
end

return M
