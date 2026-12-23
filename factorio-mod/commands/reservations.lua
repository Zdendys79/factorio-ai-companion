-- The reservation ledger of the task pool, PER COMPANION (the helpers are interchangeable and
-- each has its own inventory -- docs second_helper_serine S1): what open tasks of a helper hold
-- of an item is taken out of THAT helper's free count and of no other's. Before, one global
-- number per item (storage.reserved[item]) -- a second helper's reservations would have been
-- taken from the first's stock.
--
-- storage.reserved_by[cid][item] = count. A save from before (storage.reserved: global
-- numbers) is migrated on first use: each active task's unused part (reserved - consumed)
-- goes to its own companion.
local M = {}

-- What of `item` task `t` holds reserved and has not used yet (its own unused part; never
-- below 0): the one reading of reserved less consumed.
function M.own_unused(t, item)
  return math.max(0, ((t.reserved or {})[item] or 0) - ((t.consumed or {})[item] or 0))
end

local function book()
  if not storage.reserved_by then
    local by = {}
    for _, t in pairs(storage.tasks or {}) do
      if t.cid and t.reserved then
        by[t.cid] = by[t.cid] or {}
        for item in pairs(t.reserved) do
          local left = M.own_unused(t, item)
          if left > 0 then
            by[t.cid][item] = (by[t.cid][item] or 0) + left
          end
        end
      end
    end
    storage.reserved_by = by
    storage.reserved = nil
  end
  return storage.reserved_by
end

-- What helper `cid`'s open tasks hold of `item`.
function M.get(cid, item)
  local b = book()[cid]
  return (b and b[item]) or 0
end

-- What helper `cid`'s open tasks hold of each of `items` ({name, ...} entries: her inventory's
-- contents), item -> count, the items none holds left out: her inventory read with what is not
-- free in it (/fac_companion_inventory; factorio-ai build_parts.PartReach: no part counts them).
function M.of(cid, items)
  local held = {}
  for _, item in pairs(items) do
    local n = M.get(cid, item.name)
    if n > 0 then
      held[item.name] = n
    end
  end
  return held
end

-- Hold (n > 0) or give back (n < 0) `n` of `item` for helper `cid`; never below 0.
function M.add(cid, item, n)
  local by = book()
  by[cid] = by[cid] or {}
  by[cid][item] = math.max(0, (by[cid][item] or 0) + n)
end

-- What a helper holds became free while her inventory did not change (a reservation given back, a
-- hold of the controller's dropped, a task's rank changed): every needy task looks at its needs
-- again (task_pool_needs.refresh), and the claims are read anew (task_pool_claims).
function M.look_again()
  storage.reservation_epoch = (storage.reservation_epoch or 0) + 1
end

-- The companion id owning a character entity (an inventory's entity_owner), or nil.
function M.cid_of(entity)
  for cid, c in pairs(storage.companions or {}) do
    if c.entity == entity then
      return cid
    end
  end
  return nil
end

return M
