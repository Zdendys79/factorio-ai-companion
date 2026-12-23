-- What the controller holds in her inventory for a build of its own (factorio-ai
-- docs/game_principles.md P8: a planned build raises her limit for its materials until it
-- is done). /fac_upkeep_hold sets it: parts made ahead for a build of several steps, or a
-- build's stock fetched from the stores just before the build (factorio-ai
-- build_stock_ops). What of a hold is not free is asked of commands/free_stock.lua alone, which
-- takes one of three sums: every hold (held: her put-away, her lab fill and her side feeds leave
-- them alone), the builds' (held_builds: her feeds and her fuel leave what the queue and the
-- fetched stocks hold, not the controller's own holds -- a hold of ore made for the hand-fed
-- furnace is what its feed inserts), the fetched stocks' (held_stock: what another build's task
-- leaves, by rank). A task naming an owner's stock ends: that owner's holds end with it
-- (release_owners, called by the ledger's task end).
--
-- A hold is kept per owner (the controller's job that made it): what she holds for the
-- builds is the sum of the owners' counts, and an owner's new hold or its drop touches
-- only its own share.
--
-- A hold that ends or shrinks frees stock a task may be waiting for while her inventory stays the
-- same: the needy tasks look again (reservations.look_again).
--
-- storage.upkeep.surplus.hold = {[cid] = {[item] = {[owner] = {count, until, set, rank}}}} (the
-- surplus book's part since before this module; an entry of the older shape {count,
-- until} is the owner DEFAULT_OWNER's).
local R = require("commands.reservations")

local M = {}

M.DEFAULT_OWNER = "controller"
-- The owner of what the queued builds claim (factorio-ai queue_parts_hold.QUEUE_OWNER).
M.QUEUE_OWNER = "queue"
-- The owners of a build's fetched stock (factorio-ai build_stock_keep.stock_owner): what
-- they hold is that build's plates, no other task's to craft from (held_stock).
M.STOCK_PREFIX = "stock:"

local function book(cid)
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.surplus or {}
  storage.upkeep.surplus = s
  s.hold = s.hold or {}
  s.hold[cid] = s.hold[cid] or {}
  return s.hold[cid]
end

-- The owners' holds of `item` for `cid` ({[owner] = {count, until}}), an older entry
-- converted in place.
local function owners_of(cid, item)
  local mine = book(cid)
  local holds = mine[item]
  if holds and holds.count then
    holds = { [M.DEFAULT_OWNER] = holds }
  end
  mine[item] = holds or {}
  return mine[item]
end

-- `owner`'s hold gone from `holds`, what it held free again (module header).
local function drop(holds, owner)
  holds[owner] = nil
  R.look_again()
end

-- The owners' holds of `item` for companion `cid` that stand now, an owner's hold past its
-- deadline dropped (logged).
local function standing(cid, item)
  local holds = owners_of(cid, item)
  for owner, h in pairs(holds) do
    if game.tick >= h["until"] then
      drop(holds, owner)
      log(
        string.format(
          "[ai-companion] controller hold: %s's hold of %d %s for companion %s ended at its deadline",
          owner,
          h.count,
          item,
          tostring(cid)
        )
      )
    end
  end
  return holds
end

-- What the holds of `item` that `counts(owner, hold)` picks hold: their sum, and each owner's
-- (owner -> count: the caller's own table).
local function sum_held(cid, item, counts)
  local by_owner, total = {}, 0
  for owner, h in pairs(standing(cid, item)) do
    if counts(owner, h) then
      by_owner[owner] = h.count
      total = total + h.count
    end
  end
  return total, by_owner
end

-- Every companion's holds past their deadline dropped: an end nobody asks after frees its stock too
-- (task_pool_needs.refresh, before it judges whether to look again).
function M.expire()
  local books = storage.upkeep and storage.upkeep.surplus and storage.upkeep.surplus.hold or {}
  for cid, mine in pairs(books) do
    for item in pairs(mine) do
      standing(cid, item)
    end
  end
end

local function is_stock(owner)
  return string.sub(owner, 1, #M.STOCK_PREFIX) == M.STOCK_PREFIX
end

-- What the controller holds of `item` for companion `cid` now, every owner's (each of the three:
-- sum_held's sum and each owner's).
function M.held(cid, item)
  return sum_held(cid, item, function()
    return true
  end)
end

-- What the builds hold of `item`: the queue's claims and the fetched stocks (module header).
function M.held_builds(cid, item)
  return sum_held(cid, item, function(owner)
    return owner == M.QUEUE_OWNER or is_stock(owner)
  end)
end

-- What the builds' fetched stocks hold of `item` for companion `cid` now (the owners named
-- STOCK_PREFIX...), less the stocks of `own` (an array of owner names or nil: the asking task's
-- own build's, task.stock_owners) and, for an asking task of rank `rank` (nil: none), the stocks
-- of builds ranked below it (the
-- hold's `rank`, its build's in the queue): a lower build's stock never holds back the plates
-- of a higher one -- it would wait for fresh plates while she holds them (factorio-ai P25:
-- the top-ranked build that is short gets the plates first; rounds 90-92: a turret group
-- failed for iron while 120-152 plates lay held for a plate row and a belt join).
function M.held_stock(cid, item, own, rank)
  local mine = {}
  for _, owner in ipairs(own or {}) do
    mine[owner] = true
  end
  return sum_held(cid, item, function(owner, h)
    local below = rank ~= nil and h.rank ~= nil and h.rank < rank
    return is_stock(owner) and not mine[owner] and not below
  end)
end

-- `owner` holds `count` of `item` in her inventory for `ticks` ticks (its deadline),
-- replacing its own earlier hold of it; a count of 0 drops its hold. Other owners' holds
-- stay. `rank`: its build's rank in the queue (nil: none -- held from every task, held_stock).
-- Returns {item, owner, count, until, rank} (until nil when dropped).
function M.hold(cid, item, count, ticks, owner, rank)
  local holds = owners_of(cid, item)
  local before = holds[owner]
  if before and (count < before.count or rank ~= before.rank) then
    drop(holds, owner)
  end
  if count <= 0 then
    return { item = item, owner = owner, count = 0 }
  end
  -- (`set`: the tick it was given -- release_owners leaves a hold given after its task began)
  holds[owner] = { count = count, ["until"] = game.tick + ticks, set = game.tick, rank = rank }
  return { item = item, owner = owner, count = count, ["until"] = holds[owner]["until"], rank = rank }
end

-- A task that took over or borrowed `owners`' fetched stock (task.stock_owners; the caller
-- names only the owners no other open task names) ended: their holds of every item given
-- before the task began (`began`, its created tick) dropped, logged -- what is left of the
-- stock is surplus now (P8: once the task a stock was taken for is done, the rest goes into a
-- chest). A hold given after it began is its build's own retry hold and stays; a hold from an
-- older save (no `set` tick) stays to its deadline.
function M.release_owners(cid, owners, task_id, began)
  for item in pairs(book(cid)) do
    local holds = owners_of(cid, item)
    for _, owner in ipairs(owners) do
      local h = holds[owner]
      if h and h.set and h.set <= began then
        drop(holds, owner)
        log(
          string.format(
            "[ai-companion] controller hold: %s's hold of %d %s for companion %s dropped -- "
              .. "task %s that took it ended",
            owner,
            h.count,
            item,
            tostring(cid),
            tostring(task_id)
          )
        )
      end
    end
  end
end

-- A task holding `owners`' stock passed from helper `from` to helper `to` (the caller names
-- only the owners no other open task of `from` names): their holds go with it, replacing
-- `to`'s own holds of those owners.
function M.move_owners(from, to, owners)
  for item in pairs(book(from)) do
    local holds = owners_of(from, item)
    for _, owner in ipairs(owners) do
      if holds[owner] then
        owners_of(to, item)[owner] = holds[owner]
        drop(holds, owner)
      end
    end
  end
end

return M
