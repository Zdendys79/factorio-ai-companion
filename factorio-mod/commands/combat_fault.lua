-- What a companion does when a look of her combat loop fails by an error of ours (factorio-ai docs/combat.md
-- 3.4; P28: a companion's life comes before her order; commands/combat_loop.lua).
--
-- Why: a look that raises decides nothing: she stood among the enemies with an order nobody carried on, look
-- after look, until they killed her. The error is told as a fault; that look still ends with her on her way.
-- What: look(cid, c, one_look, loop): one look of hers, `one_look`(cid, c), a step the last one set over her
-- flight's running walk (combat_still.break_out) over first: it steers her over that walk, one way for good
-- where no look renews it; and when the look fails, at once --
-- - her clearing, whose step may have failed, ends for every member (WHY; an end that fails too is struck off
--   the book), and she looks again, free of it;
-- - with no order, or when that look fails too, the flight under way goes on; without one she flees what
--   stands round her or holds her in its reach by the loop's own flight (`loop`: combat_loop.errand_loop);
--   nothing there: her fight ends;
-- - when even that fails she walks to her force's spawn, the state of a flight holding her work, until a look
--   judges her again; one that leaves her in no fight ends hers there (the loop's leave: the turrets of her
--   stand are booked for their pick-up).
local u = require("commands.init")
local flight_way = require("commands.combat_flight")
local nest_clear = require("commands.nest_clear")
local threat = require("commands.combat_threat")
local walks = require("commands.walk")

local M = {}

M.WHY = "a member's look failed"

-- Her walk when it is the one walk_home set, or nil.
local function walk_of_fault(cid)
  local walk = walks.get(cid)
  return walk and walk.by == "combat fault" and walk or nil
end

-- Her clearing ended for every member; whether she had one.
local function end_order(cid, c)
  local order = storage.nest_clear and storage.nest_clear[cid]
  if not order then
    return false
  end
  if not u.guarded("combat", nest_clear.interrupt, cid, c, M.WHY) then
    for member in pairs(order.members) do
      storage.nest_clear[member] = nil
    end
  end
  return true
end

-- What she flees: the units of her watch, else the danger she stands in; nil with neither.
local function danger_of(e)
  local _, wide = threat.read(e)
  if #wide.units > 0 then
    return wide
  end
  local danger = flight_way.in_danger(e, e.position)
  return danger and { x = danger.x, y = danger.y, pursue_distance = 0, pursue_ticks = 0, spread = 0 }
end

-- Whether her flight's walk runs (`rec`: her loop's record, nil: none).
local function flight_walks(cid, rec)
  local flight = rec and rec.state == "flee" and rec.flight
  return flight and flight.queue and walks.is_mine(cid, flight.queue)
end

-- Her flight goes on, else a new one begins or her fight ends (module header).
local function get_away(cid, e, loop)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  if flight_walks(cid, rec) then
    return
  end
  local danger = danger_of(e)
  if danger then
    if rec then
      rec.flight = nil -- (a new flight, bounded from here)
    end
    loop.flee(cid, e, danger, "look failed")
  elseif rec then
    loop.leave(cid, e, "look failed")
  end
end

-- Her walk to her force's spawn, in the state of a flight with no judge of its way.
local function walk_home(cid, e)
  storage.combat_loop = storage.combat_loop or {}
  storage.combat_loop[cid] = { state = "flee", since = game.tick, deadline = game.tick, why = M.WHY }
  if not walk_of_fault(cid) then
    local target = e.force.get_spawn_position(e.surface)
    local walk = { target = target, giveup_enabled = true, moves_at_once = true, no_clearing = true }
    walks.set(cid, walk, "combat fault")
  end
end

function M.look(cid, c, one_look, loop)
  local e, walk = c.entity, walk_of_fault(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  local walked_home = rec and rec.state == "flee" and not rec.flight
  if walked_home then
    storage.combat_loop[cid] = nil -- (judged as one in no fight)
  elseif flight_walks(cid, rec) then
    rec.step = nil
  end
  local judged = u.guarded("combat", one_look, cid, c)
  if judged or (end_order(cid, c) and u.guarded("combat", one_look, cid, c)) then
    walks.drop(cid, walk, e)
    if walked_home and not storage.combat_loop[cid] then
      loop.leave(cid, e, M.WHY)
    end
  elseif not u.guarded("combat", get_away, cid, e, loop) then
    walk_home(cid, e)
  end
end

return M
