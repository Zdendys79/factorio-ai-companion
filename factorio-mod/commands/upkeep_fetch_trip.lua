-- The stores one coal trip of hers takes from (factorio-ai docs/game_principles.md P4: one round
-- over the stores nearest her until her load is reached).
--
-- Why: how short she is and how the fetch ranks is the fetch's own question
-- (commands/upkeep_fetch.lua); which places hold the coal and in what order she visits them is this
-- one's.
-- What: takes(c, wants, fills, bad): the trip's steps, how ("take at x,y"), and the amount they take;
-- with no store nil and the closed one: {why, for_a_time}, one left out for a time first, or nil (a
--   belt's end that fills up again counts as such a one).
-- - wants {item, amount = the whole load, need = the shortage a store should cover, least = what a
--   store must give at least, round = what the whole trip must bring at least, leaves_small = true when
--   its further stops are stores giving CALM_TAKE alone}; fills: the keys of the fuel chests the upkeep
--   fills, never a source; bad: {[store key] = the tick until which it is left out};
-- - a store is a plain chest by its store share (item_sources.share_of: a coal drill's output chest,
--   less what its partner's inserter keeps -- a coal pair's, a coal-row unit's; any other chest no
--   inserter picks from), or the full end of a belt our coal drills drop onto
--   (supply_stores.belt_ends): the first the nearest whose share covers the need, else the largest; the
--   further ones the nearest first, each worth its detour (stop_least), until the load is reached;
-- - a chest gives up to the whole load, and so does a belt's end with CALM_TAKE standing on it -- a lane
--   full as far back as she reaches: what stands so is spare. One full for a tile or two only gives what
--   is still missing of the need: the rest on it stays its consumers'.
local base_map = require("commands.base_map")
local belt_stock = require("commands.belt_stock")
local geometry = require("commands.geometry")
local priority = require("commands.priority")
local Sources = require("commands.item_sources")
local Stores = require("commands.supply_stores")
local u = require("commands.init")
local pos_key = require("commands.map_keys").pos_key
local kinds = require("commands.entity_kinds")

local M = {}

-- a trip with time left brings this many coal at least, all its stores together; one store giving as many
-- is a stop of any trip
M.CALM_TAKE = 25

-- Why the store `store` (its key `key`) is no source now, nil when it is one, and whether it is only
-- left out for a time: a take failed there (`bad`), or no walk reached it (item_sources).
local function closed_why(store, key, bad)
  local open, why, for_a_time = Sources.open_place(store)
  if open and bad[key] and game.tick < bad[key] then
    return "a take from the store at " .. key .. " failed lately", true
  end
  return why, for_a_time
end

-- The plain chests within Stores.RADIUS of her, and the ends of the belts our drills fill there. (The
-- drills' stores are her only source once a drill stands: a far one too -- a walk of 300 tiles ~40 s.)
local function all_stores(c, item)
  local stores = base_map.find {
    surface = c.entity.surface,
    position = c.entity.position,
    radius = Stores.RADIUS,
    type = kinds.PLAIN_CHESTS,
    force = c.entity.force,
  }
  for _, last in ipairs(Stores.belt_ends(c, item)) do
    stores[#stores + 1] = last
  end
  return stores
end

-- The stores holding the least of the item, nearest first ({store, count: the item in it, d}),
-- without the fuel chests the upkeep fills and those closed_why names; and of these one that would
-- give the least, as takes tells it.
local function stores_near(c, wants, fills, bad)
  local pos, item, least = c.entity.position, wants.item, wants.least
  local cands, closed = {}, nil
  for _, store in pairs(all_stores(c, item)) do
    local key = store.valid and pos_key(store.position)
    local count = key and not fills[key] and Sources.held(store, item) or 0
    if key and count >= least then
      local why, for_a_time = closed_why(store, key, bad)
      if not why then
        cands[#cands + 1] = { store = store, count = count, d = u.distance(pos, store.position) }
      elseif not closed or (for_a_time and not closed.for_a_time) then
        -- (by its store share: a drill's chest at its keep is no store either)
        local gives = Sources.share_of(store, item) >= least
        closed = gives and { why = why, for_a_time = for_a_time } or closed
      end
    end
  end
  table.sort(cands, function(a, b)
    return a.d < b.d
  end)
  return cands, closed
end

-- Of the candidates `cands` the nearest whose share covers the need, else the one with the largest share
-- of at least the least (a few coal its drill has just refilled are no trip); and its share.
local function first_store(cands, wants)
  local best, best_share = nil, wants.least - 1
  -- (the store share -- area searches -- read only until one covers it)
  for _, cand in ipairs(cands) do
    local share = Sources.share_of(cand.store, wants.item)
    if share >= wants.need then
      return cand, share
    end
    if share > best_share then
      best, best_share = cand, share
    end
  end
  return best, best_share
end

-- How much the trip may hold after a take at the candidate `cand` (module header).
local function limit_at(cand, wants)
  if cand.store.type ~= "transport-belt" or cand.count >= M.CALM_TAKE then
    return wants.amount
  end
  return math.min(wants.need, wants.amount)
end

-- The step taking `count` of `item` at `store`.
local function take_step(store, item, count)
  local step = { type = "take", x = store.position.x, y = store.position.y, item = item, count = count }
  if store.type == "transport-belt" then
    step.type, step.reach = "take_belt", belt_stock.STAND
  else
    step.entity, step.store = store.name, true
  end
  return step
end

-- The fewest coal the candidate `cand` is a further stop for: CALM_TAKE for a round that `leaves_small`
-- stores, else item_sources.MIN_TAKE on her way to the first store `first`, more by how far off it the store
-- lies, never more than CALM_TAKE.
local function stop_least(cand, first, leaves_small)
  if leaves_small then
    return M.CALM_TAKE
  end
  local detour = cand.d + u.distance(first.store.position, cand.store.position) - first.d
  return math.min(M.CALM_TAKE, math.floor(Sources.MIN_TAKE * (1 + detour / 2 / priority.NEARNESS_SCALE)))
end

-- The takes after the first candidate's (`first`) added to `steps`: the other candidates, nearest first,
-- each with at least its stop_least, until the load is reached; optional steps (a store emptied meanwhile
-- does not fail the coal already taken). `got`: what the first gives. Returns the trip's whole amount.
local function add_more(steps, first, cands, wants, got)
  for _, cand in ipairs(cands) do
    if got >= wants.amount then
      break
    end
    local room, least = limit_at(cand, wants) - got, stop_least(cand, first, wants.leaves_small)
    -- (the store share is area searches: read only where the store holds enough at all)
    local holds = cand ~= first and room > 0 and cand.count >= least
    local share = holds and Sources.share_of(cand.store, wants.item) or 0
    if share >= least then
      local step = take_step(cand.store, wants.item, math.min(room, share))
      step.optional = true
      steps[#steps + 1] = step
      got = got + step.count
    end
  end
  return got
end

-- The closed store takes answers with when none gives (`closed`: stores_near's): a belt our drills
-- fill up again is only a wait, and no shortage.
local function wait_for(c, item, closed)
  if not (closed and closed.for_a_time) and Stores.belt_refills(c, item) then
    return { why = "the end of a full belt our drills feed fills up again", for_a_time = true }
  end
  return closed
end

-- Of the candidates `cands`, none of which gives the least, one another companion's open take empties: closed
-- for a time, no shortage of the item; nil: none.
local function taken_by_another(cands, item)
  for _, cand in ipairs(cands) do
    if Sources.is_claimed(cand.store, item) then
      local at = pos_key(cand.store.position)
      return { why = "another companion is about to take what lies at " .. at, for_a_time = true }
    end
  end
  return nil
end

function M.takes(c, wants, fills, bad)
  local cands, closed = stores_near(c, wants, fills, bad)
  local first, share = first_store(cands, wants)
  local steps, got = {}, 0
  if first then
    steps[1] = take_step(first.store, wants.item, math.min(limit_at(first, wants), share))
    got = add_more(steps, first, cands, wants, steps[1].count)
  end
  if not first or got < wants.round then
    return nil, wait_for(c, wants.item, taken_by_another(cands, wants.item) or closed)
  end
  local more = #steps - 1
  local how = "take at " .. pos_key(first.store.position) .. (more > 0 and (" +" .. more) or "")
  return geometry.route(steps, c.entity.position), how, got
end

return M
