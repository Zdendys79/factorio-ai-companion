-- A companion's fight as the combat loop books it (factorio-ai docs/combat.md 3.4; commands/combat_loop.lua,
-- whose header tells the states).
--
-- Why: a fight is a row of states -- she engages, flees, waits, heals --, and its bounds count over all of
-- them; one place enters a state, carries what is the fight's own into the next one and clears her walk, her
-- shooting and her stand's turrets at the end.
-- What:
--   all()               -- the records by companion (storage.combat_loop, made on demand)
--   count(cid, what)    -- one more of `what` in her fights' tally (storage.combat_counts)
--   state(cid), busy(cid) -- her state ("idle" when none); whether she is in any (her spiral and the
--                          pool's dispatch yield)
--   enter(cid, e, state, deadline, about, why) -- her fight in `state` (counted and logged when it changes;
--                          `about` and `why` for the log); her record
--   leave(cid, e, why)  -- her fight over (`why`): idle again, her shooting and walking cleared, her held
--                          step resumes
local hand_mining = require("commands.hand_mining")
local job_release = require("commands.job_release")
local combat_log = require("commands.combat_log")
local stand = require("commands.combat_stand")
local walks = require("commands.walk")

local M = {}

function M.all()
  storage.combat_loop = storage.combat_loop or {}
  return storage.combat_loop
end

function M.count(cid, what)
  storage.combat_counts = storage.combat_counts or {}
  local counts = storage.combat_counts[cid] or { engage = 0, flee = 0, heal = 0, late = 0 }
  counts[what] = (counts[what] or 0) + 1
  storage.combat_counts[cid] = counts
end

function M.state(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  return rec and rec.state or "idle"
end

function M.busy(cid)
  return storage.combat_loop ~= nil and storage.combat_loop[cid] ~= nil
end

-- the fight's own, kept over its states: seen -- the last tick a unit was in her watch; fled -- the units
-- she could not kill and fled; the bounds' starts and her disengage (B2: the total counts); low -- her
-- lowest health (a heal's end tells "healed" only after a wound); came -- a unit saw her (no calm resume)
local CARRIED = { "seen", "fled", "renewals", "held", "failed", "arcs_since", "disengaged", "refuge_since",
  "low", "came", "behind" }

function M.enter(cid, e, state, deadline, about, why)
  local rec = M.all()[cid]
  if not rec or rec.state ~= state then
    M.count(cid, state)
    local old = rec or {}
    rec = { state = state, since = game.tick, why = why }
    rec.rest_ends = old.state == "heal" and old.deadline or nil -- (a heal her steps aside interrupt)
    for _, field in ipairs(CARRIED) do
      rec[field] = old[field]
    end
    M.all()[cid] = rec
    walks.stop(cid, e) -- (whoever's it was: a fight comes first, and each state sets its own)
    hand_mining.stop(cid, e)
    combat_log.change(cid, e, state, about, why)
  end
  rec.deadline = deadline or rec.deadline
  return rec
end

function M.leave(cid, e, why)
  local rec = M.all()[cid]
  if rec then
    combat_log.change(cid, e, "resume", "after " .. rec.state, why)
  end
  job_release.release(cid, e, "fight")
  M.all()[cid] = nil
  stand.release(cid) -- (her stand's turrets picked up: combat_stand.lua)
  e.shooting_state = { state = defines.shooting.not_shooting }
  walks.still(e)
end

return M
