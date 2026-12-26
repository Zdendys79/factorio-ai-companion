-- What a burner of a base gone dark is fed with by hand (factorio-ai P4; upkeep_dark_plant.lua tells which
-- burners).
--
-- Why: the order in which the fuels are burnt in the calm (wood, then coal) holds for no exceptional state:
-- a dark base burns whatever it can have soonest, and no wait, no stock and no task that merely tops up
-- keeps a fuel from it.
-- What:
-- - pick(c, cid, promised): the fuel, its count and the ensure_item step that gets it (nil: she holds it)
--   for one burner; nil: none is to be had. In turn: a portion (PORTION_J) of what she holds free; of what
--   her open tasks keep for later (lenders); a trip to the place whose fuel is had soonest, of every fuel
--   there is, or a portion got by hand where a tree or the coal ground gives the same heat sooner than any
--   place (upkeep_by_hand.soonest) -- after a failure of that, only where no place gives any. A trip
--   brings a full slot, but no more than the nearest place gives, nor than the burner's share of what all
--   places hold; it never waits for a machine or a drill (at_once): the next scan chooses anew;
-- - `promised`: the scan's book, one for all its burners: item -> count given from her bag, item .. "@place"
--   -> count given from the places (they add up against all the places hold together), sharers = the
--   burners fed by hand now, sources = where fuel lies, read once a scan;
-- - note_end(si, t): the end of a fuel task on surface `si`: a failed getting by hand is kept in the dark's
--   record until the dark ends.
local Fetch = require("commands.task_pool_fetch")
local Free = require("commands.free_stock")
local Fuel = require("commands.fuel_items")
local Book = require("commands.upkeep_dark_book")
local ByHand = require("commands.upkeep_by_hand")
local Claims = require("commands.task_pool_claims")
local body_speed = require("commands.body_speed")
local task_book = require("commands.task_book")

local M = {}

-- one portion's energy: about 11 s of a boiler at its 1.8 MW (10 wood, 5 coal)
M.PORTION_J = 2e7
local COAL = "coal"

local function portion(item)
  return math.ceil(M.PORTION_J / prototypes.item[item].fuel_value)
end

-- Her open tasks that give up fuel they only keep for later, the newest first: no fuel that comes first
-- itself, no restart of an item nobody makes.
local function lenders(cid)
  local out = {}
  for task_id, t in task_book.open_of(cid) do
    if not (t.comes_first or t.restarts) then
      out[#out + 1] = { task_id = task_id }
    end
  end
  table.sort(out, function(a, b)
    return a.task_id > b.task_id
  end)
  return out
end

-- The fuel she holds that gives a burner a portion now: the one she has the most heat of free, else one her
-- open tasks lend; or nil.
local function in_her_hands(c, cid, promised)
  local function free_of(item)
    return Free.free(cid, c, item) - (promised[item] or 0)
  end
  local best, most = nil, 0
  for _, item in ipairs(Fuel.names()) do
    local heat = free_of(item) * prototypes.item[item].fuel_value
    if heat > most then
      best, most = item, heat
    end
  end
  if best then
    return best, math.min(free_of(best), portion(best))
  end
  local bag = c.entity.get_main_inventory()
  for _, item in ipairs(Fuel.names()) do
    if bag.get_item_count(item) > 0 then
      Claims.lend(cid, item, portion(item), lenders(cid))
      local free = free_of(item)
      if free > 0 then
        return item, math.min(free, portion(item))
      end
    end
  end
  return nil
end

-- Where fuel is to be had, the soonest first: {item, ticks, held = what all places hold of it, gives = what
-- the nearest of them gives} or, got by hand, {item, ticks, by_hand}.
local function sources_of(c)
  local sources, speed = {}, body_speed.run_speed(c.entity)
  for _, item in ipairs(Fuel.names()) do
    local place = Fetch.place_of(c, item, portion(item))
    if place then
      local held, ticks = Fetch.held_in_places(c, item), place.distance / speed
      sources[#sources + 1] = { item = item, ticks = ticks, held = held, gives = place.count }
    end
  end
  local item, _, ticks = ByHand.soonest(c, COAL, prototypes.item[COAL].stack_size)
  if item then
    sources[#sources + 1] = { item = item, ticks = ticks, by_hand = true }
  end
  table.sort(sources, function(a, b)
    if a.ticks ~= b.ticks then
      return a.ticks < b.ticks
    end
    return a.held ~= nil and (b.held == nil or a.item < b.item)
  end)
  return sources
end

-- How much of its fuel a trip to the places of `source` brings one burner (module header), nil without a
-- portion left there.
local function load_of(source, promised)
  local item, least = source.item, portion(source.item)
  local left = source.held - (promised[item .. "@place"] or 0)
  if left < least then
    return nil
  end
  local share = math.floor(source.held / promised.sharers)
  return math.max(least, math.min(left, prototypes.item[item].stack_size, share, source.gives))
end

-- The fuel, count and step of one burner from `source`, or nil: the places have no portion left.
local function from_source(source, promised)
  local item = source.item
  if source.by_hand then
    local count = portion(item)
    local step = { type = "ensure_item", item = item, count = count, no_pull = true, at_once = true }
    return item, count, step
  end
  local count = load_of(source, promised)
  if not count then
    return nil
  end
  promised[item .. "@place"] = (promised[item .. "@place"] or 0) + count
  local step = { type = "ensure_item", item = item, count = count, no_mine = "never", at_once = true }
  return item, count, step
end

-- The fuel her open tasks still fetch from places for burners (a first step that gets it without mining),
-- booked in `promised`: what of it is the task's own lies in her bag already (free_stock.own_of).
local function book_open(cid, promised)
  for _, task_id in pairs((storage.upkeep.tasks or {})[cid] or {}) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" and #t.steps > 1 and t.steps[1].no_mine == "never" then
      local fuel = t.steps[#t.steps]
      local key = fuel.item .. "@place"
      promised[key] = (promised[key] or 0) + fuel.count - Free.own_of(t, fuel.item)
    end
  end
end

function M.pick(c, cid, promised)
  local item, count = in_her_hands(c, cid, promised)
  if item then
    promised[item] = (promised[item] or 0) + count
    return item, count, nil
  end
  if not promised.sources then
    promised.sources = sources_of(c)
    book_open(cid, promised)
  end
  local last
  for _, source in ipairs(promised.sources) do
    if source.by_hand and Book.hand_failed(c.entity.surface.index) then
      last = source
    else
      local step
      item, count, step = from_source(source, promised)
      if item then
        return item, count, step
      end
    end
  end
  if last then
    return from_source(last, promised)
  end
  return nil
end

function M.note_end(si, t)
  local got = t.steps[1]
  if t.status == "failed" and got.type == "ensure_item" and got.no_pull and (t.cursor or 1) == 1 then
    Book.note_hand_failed(si)
  end
end

return M
