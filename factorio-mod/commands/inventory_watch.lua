-- Her inventory checked when she GAINS material (Zdendys: the overflow check need not run
-- every tick -- only when new materials come in: taken from a chest, picked from the
-- ground, a building taken down, mined and the like).
--
-- Every place of the mod that puts items into her inventory calls M.gained(char) after
-- it; with FLOOR or fewer empty slots left it sends a job-end event (commands/events.lua)
-- {kind = "inventory", id = cid, status = "tight", empty = n} -- factorio-ai's overflow
-- relief reacts to it before its next action. At most one per REPORT_GAP ticks a
-- companion while she stays tight (in storage, made lazily here: whether an event is
-- emitted changes storage.events, so a module local would desync a joining client --
-- review). The surplus put-away (upkeep_surplus.lua) reports her the same way (M.report)
-- when a surplus of hers finds no target while she is at FLOOR: factorio-ai's emergency
-- surplus chest takes it then (nothing is discarded).
local events = require("commands.events")
local R = require("commands.reservations")

local M = {}

M.FLOOR = 3 -- factorio-ai INVENTORY_OVERFLOW_EMPTY_STACKS_FLOOR
M.REPORT_GAP = 600 -- ticks between two reports of one companion

-- Companion `cid`'s inventory `inv` reported when it is at FLOOR empty slots or fewer (the
-- "tight" event, at most one per REPORT_GAP ticks). Returns whether she is tight.
function M.report(cid, inv)
  local empty = inv.count_empty_stacks()
  if empty > M.FLOOR then
    return false
  end
  storage.inventory_watch_last = storage.inventory_watch_last or {}
  local t = storage.inventory_watch_last[cid]
  if t and game.tick - t < M.REPORT_GAP then
    return true
  end
  storage.inventory_watch_last[cid] = game.tick
  events.emit({ kind = "inventory", id = cid, cid = cid, status = "tight", empty = empty })
  return true
end

-- After items went into character `char`'s inventory: report her slots when tight.
function M.gained(char)
  if not (char and char.valid) then
    return
  end
  local inv = char.get_main_inventory()
  local cid = inv and R.cid_of(char)
  if cid then
    M.report(cid, inv)
  end
end

return M
