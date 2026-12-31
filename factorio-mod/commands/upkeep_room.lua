-- Room made in her inventory on request (factorio-ai docs/game_principles.md P8: what she
-- carries is the mod's business). A job that cannot go on with her inventory full asks
-- for empty slots by a deadline: an ensure_item step waiting for room for its item
-- (task_pool_ensure_waits.room_wait), her walk passing an obstacle whose yield finds no
-- slot (walk_obstacles), the controller before a fetch or the lift of a store chest
-- (/fac_make_room). The surplus scan (upkeep_surplus.lua) then puts away, one deposit at a
-- time, the item she holds most stacks of of what may go (upkeep_surplus.spare_for_room): beyond what
-- tasks reserved, the controller holds, her ready builds still need and a clearing asks her to carry,
-- and beyond its floor (of a stock item her working stock, upkeep_need.WORKING_STACKS) -- into its
-- store, surplus chest or (an ore) its furnace -- also while a build of hers is ready (the
-- surplus band waits then; the build may be the one waiting for room). Never what a task
-- in an ensure_item step still needs (protected: the items of its ensure stack and of its ensure_item
-- steps ahead, and every ingredient of their recipes: what it crafts from), whatever the amount, nor
-- the upkeep's own fuels. A request ends once her empty slots reach it, at its deadline, or at
-- once when nothing may go (logged each way). A clearing whose inventory is full asks for the same
-- answer itself (upkeep_surplus.room_offer) and walks to the chest: its own task or build runs on, so
-- no put-away task could start before it.
--
-- storage.upkeep.room = {[cid] = {slots, until, why, next_try}}: one request a companion;
-- a second one keeps the larger slot count and the later deadline.
local u = require("commands.init")
local base_map = require("commands.base_map")
local belt_contents = require("commands.belt_contents")
local kinds = require("commands.entity_kinds")
local task_book = require("commands.task_book")
local Fit = require("commands.recipe_fit")

local M = {}

M.MAX_TICKS = 36000 -- the longest deadline a request may carry (10 game minutes)

local function book()
  storage.upkeep = storage.upkeep or {}
  storage.upkeep.room = storage.upkeep.room or {}
  return storage.upkeep.room
end

-- The items of `contents` (an engine list of {name, count}) added to `out` (item -> count).
local function add_items(out, contents)
  for _, it in pairs(contents) do
    out[it.name] = (out[it.name] or 0) + it.count
  end
end

-- What the building `o` holds added to `out` (item -> count): its fuel, its ore, its plates, a chest's
-- contents, what lies on a belt, an inserter's hand.
local function add_contents(out, o)
  for i = 1, o.get_max_inventory_index() do
    local held = o.get_inventory(i)
    add_items(out, held and held.get_contents() or {})
  end
  for _, lane in ipairs(kinds.IS_BELT[o.type] and belt_contents.by_lane(o) or {}) do
    add_items(out, lane)
  end
  local hand = o.type == "inserter" and o.held_stack
  if hand and hand.valid_for_read then
    out[hand.name] = (out[hand.name] or 0) + hand.count
  end
end

-- What mining `o` puts into her inventory, item -> count: its item products (the most of each) and, of a
-- building (the one kind of thing she mines with a unit number), what lies in it. Why: the engine leaves a
-- building standing, for ever and without a word, until all of that fits.
local function yield_of(o)
  local out = {}
  for _, p in ipairs(o.prototype.mineable_properties.products or {}) do
    if p.type == "item" then
      out[p.name] = (out[p.name] or 0) + (p.amount or p.amount_max or 1)
    end
  end
  if o.unit_number then
    add_contents(out, o)
  end
  return out
end

-- The empty slots her inventory needs for what mining `o` yields (yield_of): the room left in the part
-- stacks of each item first, the rest in empty slots counted across all the items (a huge rock's stone and
-- coal do not both fit in one slot). can_insert would answer whether SOME fit: a stack of 99 wood takes 1 of
-- a tree's 4, and the tree then never comes down.
function M.slots_for(inv, o)
  local empty, slots = inv.count_empty_stacks(), 0
  for item, count in pairs(yield_of(o)) do
    local stack = prototypes.item[item].stack_size
    local in_parts = math.max(0, inv.get_insertable_count(item) - empty * stack)
    slots = slots + math.ceil(math.max(0, count - in_parts) / stack)
  end
  return slots
end

-- Whether her inventory takes what mining `o` yields (an ore tile, a tree, a rock, a building picked up):
-- the one test of every job that mines -- the gather, the harvest, the walk's and a build's clearing.
function M.room_for(inv, o)
  return M.slots_for(inv, o) <= inv.count_empty_stacks()
end

-- The words every job that ends or fails for want of room gives (its cause: step_cause.no_room).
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

-- Companion `cid`'s request ended now for the cause `why`: its words for the log, or nil when none was
-- open.
function M.drop(cid, why)
  local rooms = book()
  local r = rooms[cid]
  rooms[cid] = nil
  local text = "room: the request for companion %s (%s) dropped -- %s"
  return r and string.format(text, tostring(cid), tostring(r.why), why)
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
    local why = string.format("%d of %d empty slot(s) by its deadline", empty, r.slots)
    u.log_error(M.drop(cid, why), "upkeep")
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
        Fit.parts_of(need.item, out)
      end
      for i = t.cursor, #t.steps do
        local step = t.steps[i]
        if step.type == "ensure_item" and step.item then
          Fit.parts_of(step.item, out)
        end
      end
    end
  end
  return out
end

-- The used slots of the chest at (x, y) on `surface` -- what its lift puts into her inventory --
-- and whether a chest stands there.
function M.chest_slots(surface, x, y)
  local chest = base_map.chest_at(surface, { x = x, y = y })
  local inv = chest and chest.get_inventory(defines.inventory.chest)
  return inv and (#inv - inv.count_empty_stacks()) or 0, chest ~= nil
end

-- What may go to make room: [{item, free, stacks, last}] most stacks first (then by name) -- every item she
-- holds, with what may go of it (`spare_of(item)`: upkeep_surplus.spare_for_room); the item `last` (nil:
-- none) after all others, marked so.
function M.candidates(inv, spare_of, last)
  local out, seen = {}, {}
  for _, it in pairs(inv.get_contents()) do
    local proto = prototypes.item[it.name]
    if proto and not seen[it.name] then
      seen[it.name] = true
      local free = math.min(spare_of(it.name), inv.get_item_count(it.name))
      if free > 0 then
        out[#out + 1] = {
          item = it.name,
          free = free,
          stacks = free / proto.stack_size,
          last = it.name == last or nil,
        }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.last ~= b.last then
      return b.last == true
    end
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
