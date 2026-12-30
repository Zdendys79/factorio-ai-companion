-- A worm's spit that hit a companion, answered at her next look (factorio-ai docs/combat.md 3.4,
-- 3.7; P28: a worm hits a target that keeps one direction).
--
-- Why: a flight that walked on in one direction into worms nobody had seen took nine spits in 55
-- ticks and died -- her read of a worm waits for her next look and a flight's goal for its
-- renewal; the hit itself is the first and surest sign. So the moment a worm hits her she leaves
-- its range by the shortest way: straight away from it, never on along her line.
-- What:
-- - burns(source): whether the entity `source` that hurt her directly is acid that burns on -- the
--   puddle she stands in, what sticks to her --, not the spit itself;
-- - note(cid, worm, burn): the hit booked (combat_log.on_hit; the worm's name and place, the tick,
--   whether it is only a `burn`: never over a spit's not answered yet);
-- - take(cid, skip): the hit booked since her last look, cleared -- nil when none, when it is
--   older than one look (she missed a look: dead since), or when the worm is one `skip` holds
--   by unit number (the one worm her technique's step fights: its fire; a neighbour's is a hit);
-- - way_out(e, hit): the flight's threat (a point at the worm, fled the way to the goal) and its
--   goal -- the point straight away from the worm just past its keep-off
--   (combat_threat.structure_reach, plus u.ARRIVE);
-- - answer(cid, e, rec, skip, flee): at her look (combat_loop, `rec` her fight's record, `flee`
--   its flight), a hit booked (take) within the worm's keep-off answered by a new flight (a
--   flight under way dropped) to way_out's goal; whether one was. A burn drops no flight under way:
--   it hurts her every few ticks, and a flight begun anew for each asked for a new route at every
--   look, went back to that route's start and never left the puddle.
local u = require("commands.init")
local threat = require("commands.combat_threat")

local M = {}

-- the types of what an acid spit leaves behind that hurts her on
local BURNS = { fire = true, sticker = true }

function M.burns(source)
  return source ~= nil and source.valid and BURNS[source.type] == true
end

function M.note(cid, worm, burn)
  storage.worm_hits = storage.worm_hits or {}
  local booked = storage.worm_hits[cid]
  if burn and booked and not booked.burn and game.tick - booked.tick <= threat.LOOK_TICKS then
    return
  end
  storage.worm_hits[cid] = {
    name = worm.name,
    unit = worm.unit_number,
    x = worm.position.x,
    y = worm.position.y,
    tick = game.tick,
    burn = burn,
  }
end

function M.take(cid, skip)
  local hits = storage.worm_hits
  local hit = hits and hits[cid]
  if not hit then
    return nil
  end
  hits[cid] = nil
  local stale = game.tick - hit.tick > threat.LOOK_TICKS -- (a look missed: she died since)
  if stale or (skip and hit.unit and skip[hit.unit]) then
    return nil
  end
  return hit
end

function M.way_out(e, hit)
  local reach = threat.structure_reach(hit.name, e)
  local goal = u.toward(hit, e.position, reach + u.ARRIVE)
  local way = u.distance(e.position, goal)
  local from = { x = hit.x, y = hit.y, pursue_distance = way, pursue_ticks = 0, spread = 0 }
  return from, goal
end

function M.answer(cid, e, rec, skip, flee)
  local hit = M.take(cid, skip)
  if not hit then
    return false
  end
  if u.distance(e.position, hit) >= threat.structure_reach(hit.name, e) then
    return false -- (out of its range already)
  end
  local flees = rec ~= nil and rec.state == "flee"
  if flees and hit.burn then
    return false -- (she runs already: on, out of the acid)
  end
  local from, goal = M.way_out(e, hit)
  if flees then
    rec.flight = nil -- (a new flight, from the worm)
  end
  flee(cid, e, from, "worm hit", nil, { goal = goal, cost = math.huge })
  return true
end

return M
