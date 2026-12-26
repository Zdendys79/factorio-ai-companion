-- What the upkeep keeps of one companion, ended in one place (commands/companion_books.lua: she is gone or
-- comes anew under a used id; commands/upkeep.lua: an arms-only companion with no body).
--
-- Why: every part of the upkeep keeps books by her id. One left behind passed to the next companion of that
-- id: coal credited to her burners that lay with the dead one, stock held for a build she never fetched for,
-- a burner held off that she never failed at.
-- What: forget(cid) -- every such book dropped, the records of her upkeep's tasks (ended: the pool fails a
-- gone companion's) with them, but the switch itself (storage.upkeep.enabled). What the controller holds in
-- her inventory goes too: it holds again what the next one fetches (factorio-ai build_stock_ops,
-- queue_parts_hold).
-- OWN: the books right under storage.upkeep; PARTS: those within a part's record (upkeep_part.record) --
-- beside the tasks each has. A part's other books go by a place, a machine or a surface: every companion's.
local Part = require("commands.upkeep_part")
local scout_surplus = require("commands.scout_surplus")

local M = {}

M.OWN = {
  "arms_only",
  "backoff",
  "chests",
  "cursor",
  "down",
  "feeds_seen",
  "fetch",
  "fetched",
  "filling",
  "last_scan",
  "room",
  "stand_in",
}

M.PARTS = {
  carry = { "backoff", "failures", "item", "short", "target" },
  feed = {
    "backoff",
    "down",
    "filling",
    "foreign",
    "hand",
    "lines",
    "mined",
    "scanned",
    "unknown",
  },
  lab_fill = { "lab", "since" },
  relief = { "backoff", "from", "since" },
  side_feed = { "felled_from", "into", "judged", "waits" },
  stock = { "backoff", "from" },
  surplus = { "asked", "backoff", "emergency", "hold", "into", "search", "since" },
  turret = { "turret" },
}

-- Companion `cid`'s entries of the books `names` of `record` dropped.
local function drop(record, names, cid)
  for _, name in ipairs(names) do
    if record[name] then
      record[name][cid] = nil
    end
  end
end

function M.forget(cid)
  local up = storage.upkeep
  if not up then
    return
  end
  Part.drop_tasks(up.tasks or {}, cid)
  Part.drop_tasks((up.fetch or {})[cid] or {}, "task_id")
  for part, names in pairs(M.PARTS) do
    local record = up[part] or {}
    Part.drop_tasks(record.tasks or {}, cid)
    drop(record, names, cid)
  end
  for _, book in pairs(up.logs or {}) do
    book[cid] = nil
  end
  drop(up, M.OWN, cid)
  scout_surplus.forget(cid)
end

return M
