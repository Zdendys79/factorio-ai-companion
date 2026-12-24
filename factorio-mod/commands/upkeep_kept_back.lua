-- What of an item of hers may go and what stays with her beyond its keep (factorio-ai
-- docs/game_principles.md P8), for every put-away of hers alike: her surplus, the room made on request
-- and a clearing's (commands/upkeep_surplus.lua).
--
-- Why: a build or a clearing raises the limit of what she carries for its needs until it is done, by
-- as much as it needs; two put-aways that count this apart give away what the other leaves her.
-- What (`k`: the put-away's record of one look at her: cid, c, mine -- its open task per item --, and
-- parts, parts_of read once for the look):
-- - parts_of(k): what her ready builds still need, item -> count (task_pool_ready_builds.build_parts);
-- - free_of(k, item): what she holds of it above what tasks reserved (the put-away's own open task's
--   unused reservation counted back), what the controller holds and her own arms;
-- - kept_back(k, item): what of that stays with her beyond the item's keep: her ready builds' need of
--   it, or what a clearing asks her to carry in all (arms_keep.asked) beyond her own arms when that is
--   more.
local Free = require("commands.free_stock")
local ReadyBuilds = require("commands.task_pool_ready_builds")
local ArmsKeep = require("commands.arms_keep")
local ArmsKept = require("commands.arms_kept")

local M = {}

-- What of `item` is free of reservations and her own arms, less the controller's holds of the kind
-- `hold` (free_stock; nil: none of them left out).
local function unreserved(k, item, hold)
  local task = k.mine[item] and storage.tasks[k.mine[item]] or nil
  return Free.free(k.cid, k.c, item, { task = task, hold = hold })
end

function M.free_of(k, item)
  return unreserved(k, item, "all")
end

function M.parts_of(k)
  return ReadyBuilds.build_parts(k.cid, function(item)
    return unreserved(k, item)
  end)
end

function M.kept_back(k, item)
  local asked = ArmsKeep.asked(k.c, item)
  if asked > 0 then
    asked = asked - ArmsKept.in_slots(k.c.entity, item) - ArmsKept.kept(k.c, item)
  end
  return math.max(k.parts[item] or 0, asked, 0)
end

return M
