-- The burners round her fuel stop topped up from where she stands (factorio-ai docs/game_principles.md
-- P4, P26: a device is filled fully, no walk that another one covers).
--
-- Why: a burner gets a fuel task of its own once its slot is half empty; the ones beside it follow one by
-- one, each a walk back to the same place.
-- What: give(c, t, item): her fuel step of the upkeep task `t` has just fed its burner coal -- every
-- other furnace and drill within REACH of her that burns fuel now, that nothing but her hand feeds
-- (upkeep_feeds.feeds: no line, no fuel chest) and that takes MIN_ROOM or more is filled up, the
-- emptiest first; the amount given. Not one an upkeep task goes to, an open task fuels or picks up
-- (open_fills). Only from what the upkeep may give (the builds' stock is left: upkeep_batch.free_fuel),
-- her working stock of it (upkeep_need.WORKING_STACKS) kept for the next short burner; none while
-- another task of hers waits for coal (task_pool_claims.short_of, P25), and no other fuel:
-- her wood is shared out by the scan.
local Batch = require("commands.upkeep_batch")
local Claims = require("commands.task_pool_claims")
local Feeds = require("commands.upkeep_feeds")
local Fetched = require("commands.upkeep_fetched")
local Need = require("commands.upkeep_need")
local Served = require("commands.upkeep_served")
local machine_fill = require("commands.machine_fill")
local open_fills = require("commands.open_fills")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.REACH = 8 -- tiles: within her reach (10) without a walk (task_pool_fetch.FETCH_REACH)

local COAL = "coal"
local TYPES = { "furnace", "mining-drill" }

local function is_coal(item)
  return item == COAL
end

local function hand_fed(e)
  local feeds = Feeds.feeds(e)
  return not feeds.other and #feeds.chests == 0
end

-- The burners round her to top up, the most room first: {e, room}.
local function beside(c, cid)
  local tasks = (storage.upkeep or {}).tasks or {}
  local others, own = Served.by_others(tasks, cid), tasks[cid] or {}
  local fills, removals = open_fills.read(), open_fills.removals()
  local function left_alone(e)
    local key = pos_key(e.position)
    return others[key] or own[key] or Need.no_need(e) or open_fills.comes(fills, e, is_coal)
      or open_fills.goes(removals, e)
  end
  local found = {}
  for _, e in
    ipairs(c.entity.surface.find_entities_filtered {
      position = c.entity.position,
      radius = M.REACH,
      type = TYPES,
      force = c.entity.force,
    })
  do
    local room = e.burner and e.burner.inventory.get_insertable_count(COAL) or 0
    if room >= Need.MIN_ROOM and not left_alone(e) and hand_fed(e) then
      found[#found + 1] = { e = e, room = room }
    end
  end
  table.sort(found, function(a, b)
    if a.room ~= b.room then
      return a.room > b.room
    end
    return a.e.unit_number < b.e.unit_number
  end)
  return found
end

function M.give(c, t, item)
  if not is_coal(item) or Claims.short_of(t.cid, COAL) > 0 then
    return 0
  end
  local keep = Need.WORKING_STACKS * prototypes.item[COAL].stack_size
  local free = Batch.free_fuel(t.cid, c, COAL, nil, Fetched.left(t.cid)) - keep
  if free < Need.MIN_ROOM then
    return 0
  end
  local given = 0
  for _, burner in ipairs(beside(c, t.cid)) do
    if free - given < Need.MIN_ROOM then
      break
    end
    given = given + machine_fill.put_fuel(c, burner.e, COAL, math.min(burner.room, free - given))
  end
  if given > 0 then
    Fetched.spend(t.cid, given)
  end
  return given
end

return M
