-- The checks of a companion's flight (commands/combat_loop.lua; factorio-ai docs/combat.md 3.7):
-- its progress, why it cannot go on among units in her watch, and the bound of a fight's hold (B2:
-- a hold past its bound is a fault).
--   progress(cid, e, rec, flight, group) -- her move over the last PROGRESS_TICKS and the run she
--                               could have made (nil between two checks); every FLIGHT_TOLD ticks
--                               of the fight's flights a progress line
--   renewal(rec, flight, group, kit, moved) -- why the flight is renewed, and a stuck one's turn
--   hold_bound(cid, e, rec, bound) -- a fault logged once when the fight's hold passed `bound`
--   books(cid, e, rec, bound)  -- a look's books: hold_bound; out of a fight (no `rec`) or on a
--                               clearing's walk, her trail (combat_flight.note_trail) off every
--                               seen danger
--   remember_failed(rec, about, flight, kept) -- a renewal's failed goal booked in the fight's
--                               `failed` list (its newest `kept`): the flight's goal or haven --
--                               "no way on": reached among units; "stuck": not reachable
local u = require("commands.init")
local combat_log = require("commands.combat_log")
local flight_way = require("commands.combat_flight")
local threat = require("commands.combat_threat")

local M = {}

M.PROGRESS_TICKS = 120 -- a flight's progress looked at this often
M.PROGRESS_SHARE = 0.5 -- under this share of the run she could have made: the flight turns
M.STUCK_TILES = 1 -- under this moved over a check with units in her watch: she is stuck
M.FLIGHT_TOLD = 300 -- ticks between two progress lines of a flight

function M.progress(cid, e, rec, flight, group)
  local p = e.position
  flight.check = flight.check or { tick = game.tick, x = p.x, y = p.y }
  rec.told = rec.told or { tick = game.tick, x = p.x, y = p.y }
  if game.tick - rec.told.tick >= M.FLIGHT_TOLD then
    combat_log.flight(cid, e, flight.queue and flight.queue.target, u.distance(p, rec.told), group)
    rec.told = { tick = game.tick, x = p.x, y = p.y }
  end
  local span = game.tick - flight.check.tick
  if span < M.PROGRESS_TICKS then
    return nil
  end
  local moved = u.distance(p, flight.check)
  flight.check = { tick = game.tick, x = p.x, y = p.y }
  return moved, threat.run_speed(e) * span
end

-- Why a flight among units in her watch cannot go on, and a stuck one's turn, or nil: stuck (under
-- STUCK_TILES over a check: turned), at its bound or with no goal, or past its deadline (no heal
-- among them) -- unarmed and held with no haven, she stands until its deadline.
function M.renewal(rec, flight, group, kit, moved)
  if #group.units == 0 then
    return nil
  end
  if moved ~= nil and moved < M.STUCK_TILES then
    return "stuck", (flight.turn or 0) + 1
  end
  if flight.queue == nil and not (rec.held and not kit) then
    return "no way on"
  end
  return game.tick > rec.deadline and "past its deadline" or nil
end

function M.remember_failed(rec, about, flight, kept)
  local place = (about == "no way on" or about == "stuck") and (flight.goal or flight.refuge)
  if not place then
    return
  end
  rec.failed = rec.failed or {}
  table.insert(rec.failed, { x = place.x, y = place.y })
  if #rec.failed > kept then
    table.remove(rec.failed, 1)
  end
end

function M.hold_bound(cid, e, rec, bound)
  local held = rec and rec.held
  if not held or held.told or game.tick - held.since <= bound then
    return
  end
  held.told = true
  log(
    string.format(
      "[ai-companion] [FAULT] combat: #%d held in a fight for %d ticks (bound %d) at (%.1f,%.1f)",
      cid,
      game.tick - held.since,
      bound,
      e.position.x,
      e.position.y
    )
  )
end

function M.books(cid, e, rec, bound)
  M.hold_bound(cid, e, rec, bound)
  if (not rec or rec.state == "clear") and not flight_way.in_danger(e, e.position) then
    flight_way.note_trail(cid, e)
  end
end

return M
