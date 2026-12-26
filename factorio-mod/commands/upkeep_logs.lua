-- The upkeep's log books (commands/upkeep.lua and its parts): a message logged, or a fault of the
-- power plant told and counted, at most once per interval per key; the books pruned of entries older
-- than their interval, else one entry per key ever logged would stay for the whole game. Book:
-- storage.upkeep.logs[name][cid][key] = the tick it was last logged; a plant's fault under PLANT for
-- a cid, "surface|key" for a key.
local faults = require("commands.faults")

local M = {}

-- The one slot of the plant's faults: the plant is the base's, and every companion's scan judges it.
local PLANT = "plant"

-- Whether `key` of the named book is due again after `every` ticks; it is booked then.
local function due(name, cid, key, every)
  storage.upkeep.logs = storage.upkeep.logs or {}
  storage.upkeep.logs[name] = storage.upkeep.logs[name] or {}
  local book = storage.upkeep.logs[name]
  book[cid] = book[cid] or {}
  local last = book[cid][key]
  if last and game.tick - last < every then
    return false
  end
  book[cid][key] = game.tick
  return true
end

-- Log `msg` at most once per `every` ticks per key of the named book.
function M.log_once(name, cid, key, every, msg)
  if due(name, cid, key, every) then
    log("[ai-companion] " .. msg)
  end
end

-- `msg`, a fault of the supply of the power plant on surface `si`: a fault in play
-- (commands/faults.lua). One that lasts is counted once per `every` ticks, not at every scan nor by
-- every companion that finds it.
function M.plant_fault(name, si, key, every, msg)
  if due(name, PLANT, si .. "|" .. key, every) then
    faults.play_fault(msg, "plant")
  end
end

-- The entries of one slot `book` older than `every` ticks dropped.
local function prune_slot(book, every)
  for key, tick in pairs(book or {}) do
    if game.tick - tick >= every then
      book[key] = nil
    end
  end
end

-- The companion's entries and the plant's older than their book's interval dropped (`books`:
-- {[name] = interval in ticks}).
function M.prune(cid, books)
  local logs = storage.upkeep.logs or {}
  for name, every in pairs(books) do
    local slots = logs[name] or {}
    prune_slot(slots[cid], every)
    prune_slot(slots[PLANT], every)
  end
end

return M
