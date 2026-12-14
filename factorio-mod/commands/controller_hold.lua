-- What the controller holds in her inventory for a build of its own (factorio-ai
-- docs/game_principles.md P8: a planned build raises her limit for its materials until it
-- is done). /fac_upkeep_hold sets it: parts made ahead for a build of several steps, or a
-- build's stock fetched from the stores just before the build (factorio-ai
-- build_stock_ops). The surplus put-away and the room put-away (upkeep_surplus.lua) count
-- her items less the hold until its deadline (the upkeep's feed tasks do not: a hold of
-- ore made for the hand-fed furnace is what its feed inserts); another task's ensure_item
-- counts her items less a build's fetched stock (held_stock,
-- task_pool_ensure_item.held_counter).
--
-- A hold is kept per owner (the controller's job that made it): what she holds for the
-- builds is the sum of the owners' counts, and an owner's new hold or its drop touches
-- only its own share.
--
-- storage.upkeep.surplus.hold = {[cid] = {[item] = {[owner] = {count, until}}}} (the
-- surplus book's part since before this module; an entry of the older shape {count,
-- until} is the owner DEFAULT_OWNER's).
local M = {}

M.DEFAULT_OWNER = "controller"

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

-- What the controller holds of `item` for companion `cid` now: the owners' counts summed,
-- an owner's hold past its deadline dropped (logged).
function M.held(cid, item)
  local total = 0
  local holds = owners_of(cid, item)
  for owner, h in pairs(holds) do
    if game.tick >= h["until"] then
      holds[owner] = nil
      log(
        string.format(
          "[ai-companion] controller hold: %s's hold of %d %s for companion %s ended at its deadline",
          owner,
          h.count,
          item,
          tostring(cid)
        )
      )
    else
      total = total + h.count
    end
  end
  return total
end

-- The owners of a build's fetched stock (factorio-ai build_stock_ops.stock_owner): what
-- they hold is that build's plates, no other task's to craft from (held_stock).
M.STOCK_PREFIX = "stock:"

-- What the builds' fetched stocks hold of `item` for companion `cid` now (the owners named
-- STOCK_PREFIX..., a hold past its deadline dropped by M.held), less the stocks of `own`
-- (an array of owner names or nil: the asking task's own build's, task.stock_owners).
function M.held_stock(cid, item, own)
  M.held(cid, item)
  local mine = {}
  for _, owner in ipairs(own or {}) do
    mine[owner] = true
  end
  local total = 0
  for owner, h in pairs(owners_of(cid, item)) do
    if not mine[owner] and string.sub(owner, 1, #M.STOCK_PREFIX) == M.STOCK_PREFIX then
      total = total + h.count
    end
  end
  return total
end

-- `owner` holds `count` of `item` in her inventory for `ticks` ticks (its deadline),
-- replacing its own earlier hold of it; a count of 0 drops its hold. Other owners' holds
-- stay. Returns {item, owner, count, until} (until nil when dropped).
function M.hold(cid, item, count, ticks, owner)
  local holds = owners_of(cid, item)
  if count <= 0 then
    holds[owner] = nil
    return { item = item, owner = owner, count = 0 }
  end
  holds[owner] = { count = count, ["until"] = game.tick + ticks }
  return { item = item, owner = owner, count = count, ["until"] = holds[owner]["until"] }
end

return M
