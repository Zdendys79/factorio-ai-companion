-- Every bounded wait of hers in one book, the mod's half of the hold registry (factorio-ai
-- docs/combat.md 3.7; B2: who holds what, why, until when; a hold past its bound is a fault).
--
-- Why: each module that made her wait kept its own start, bound and told-once flag, told its
-- overrun in its own words, and only some of those waits reached Python's registry.
-- What:
-- - wait(key, hold): the wait `key` asked for now -- "held" within its bound, "past" beyond it --,
--   begun at its first ask and kept until clear(key). `hold`:
--     state, why  -- what kind of wait it is and its reason, as the registry shows them;
--     bound       -- the ticks it may hold from its start;
--     keep        -- the ticks its start outlives the last ask that held, a later ask a wait begun
--                    afresh (nil: until cleared); keep_past: an ask past the bound keeps it too;
--     over        -- its owner has been past this one already: "past" whatever its start;
--     fault       -- {what, after}: its fault line, told once a wait (nil: its owner tells its own);
-- - since(key): the tick it began, or nil (none, or its start no longer kept);
-- - free(key): it holds nothing now, its start kept (out of all() until asked again);
-- - clear(key): over;
-- - all(): the waits that hold now or were found past their bound, for combat_log.watch: {[key] =
--   {state, why, until, past}} (Python's src/rl/combat_holds.py). One within its bound holds only while
--   it is asked for (ASKED_TICKS): what she waited for may have been dropped, with nobody to clear it;
-- - fault(kind, what, ticks, bound, after): the one wording of a hold past its bound, told and counted
--   as a fault in play (commands/faults.lua): "[HOLD FAULT] kind: what N ticks, past its bound (B): after";
-- - fault_once(rec, ...): that line once for a record that keeps its own start (`rec.told`): a
--   wait Python books by another way, so it is not in all().
-- What a wait does past its bound is its owner's. Keys: "<state>:<whose>" -- a companion's id, or the
-- surface's for a hold of the whole base ("wave:").
-- storage.bounded_holds[key] = {since, kept_at, keep, state, why, bound, active, past, told}
local faults = require("commands.faults")

local M = {}

-- the longest span between two asks of a wait that still holds: four looks of the slowest asker
-- (wave_guard.RECHECK 60; charting and errands look every 15)
M.ASKED_TICKS = 240

local function book()
  storage.bounded_holds = storage.bounded_holds or {}
  return storage.bounded_holds
end

-- Whether the start of `wait` is no longer kept.
local function outlived(wait)
  return wait.keep ~= nil and game.tick - wait.kept_at > wait.keep
end

-- Whether `wait` is a row of the registry now (module header: all).
local function holds(wait)
  if not wait.active or outlived(wait) then
    return false
  end
  local asked = game.tick - wait.kept_at <= M.ASKED_TICKS
  return wait.past or (asked and game.tick - wait.since <= wait.bound)
end

function M.fault(kind, what, ticks, bound, after)
  faults.hold_fault(string.format("%s %d ticks, past its bound (%d): %s", what, ticks, bound, after), kind)
end

function M.fault_once(rec, ...)
  if not rec.told then
    rec.told = true
    M.fault(...)
  end
end

function M.wait(key, hold)
  local wait = book()[key]
  if not wait or outlived(wait) then
    wait = { since = game.tick, kept_at = game.tick }
    book()[key] = wait
  end
  local ticks = game.tick - wait.since
  wait.state, wait.why, wait.bound, wait.keep = hold.state, hold.why, hold.bound, hold.keep
  wait.active, wait.past = true, hold.over or ticks > hold.bound
  if not wait.past or hold.keep_past then
    wait.kept_at = game.tick
  end
  if not wait.past then
    return "held"
  end
  if hold.fault then
    M.fault_once(wait, hold.state, hold.fault.what, ticks, hold.bound, hold.fault.after)
  end
  return "past"
end

function M.since(key)
  local wait = book()[key]
  return wait and not outlived(wait) and wait.since or nil
end

function M.free(key)
  local wait = book()[key]
  if wait then
    wait.active = false
  end
end

function M.clear(key)
  book()[key] = nil
end

function M.all()
  local out = {}
  for key, wait in pairs(book()) do
    if holds(wait) then
      out[key] = { state = wait.state, why = wait.why, ["until"] = wait.since + wait.bound,
        past = wait.past or nil }
    end
  end
  return out
end

return M
