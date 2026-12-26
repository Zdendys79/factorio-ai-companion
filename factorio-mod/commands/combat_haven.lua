-- Where a companion is safe from what she flees (factorio-ai docs/combat.md 3.4, 3.7; asked by
-- commands/combat_flight.lua, which plans her way there, and commands/combat_allies.lua).
--
-- Why: a flight from units that outrun her ends only where something kills them: armed turrets of ours, or
-- the companion with whom she kills them; an empty base saves nobody, and two who flee from one group each to
-- her own place are caught one by one.
-- What:
--   haven(cid, e, may_join, group, failed) -- the nearest safe haven of the first kind that has one: our
--                       armed gun turrets anywhere on the base where she survives `group` (saved_at), beyond
--                       the reach of this look's flight too; a companion (`may_join`) with whom she kills
--                       it; her base. Safe: its straight way on known ground off every seen nest, bringing
--                       her nearer to no unit of it, off the fight's `failed` places; or nil
--   flight_beside(cid, group) -- the flight (record) of another companion from the units of `group`, or nil
--   flees_from(rec, group) -- whether the loop's record `rec` is a flight from units of `group` too many for
--                       its companion (a stalemate is no such flight: she fought them already)
--   turret_haven(e, group, failed) -- the first kind alone: the nearest of those turrets that is safe and
--                       lies off its units (combat_chasers.toward), or nil
--   saved_at(e, q, group) -- whether she survives `group` at the armed turret at `q`
--   nearest_safe(e, points, waves, units, failed, suits) -- the nearest of `points` that is a safe haven and
--                       `suits` her (nil: any); `waves`: the way there off every wave's area too
--   companions(cid, may_join, group) -- the places of the companions she may flee to from `group`, each
--                       with its companion's id (`guard`)
--   turrets(e, centre, radius) -- her force's armed gun turrets there; guns: the empty ones too
--   home(cid, e)     -- her base: her spiral's centre, else her force's spawn
--   failed_at(q, failed) -- whether `q` lies within her sight of a place of `failed` (a goal her fight found
--                       among units)
--   wave_safe(e, q, from) -- whether point `q` is safe from the waves at the base: off every wave's area
--                       and her watch round it, or -- `from` within that same wave -- farther from its
--                       centre than `from` (a way out of it); the one wave test of a goal, a haven and
--                       an escape spot
local u = require("commands.init")
local threat = require("commands.combat_threat")
local attack_book = require("commands.attack_book")
local base_map = require("commands.base_map")
local ground = require("commands.combat_flight_ground")
local tools = require("commands.combat_tools")
local chasers = require("commands.combat_chasers")

local M = {}

function M.failed_at(q, failed)
  for _, place in ipairs(failed or {}) do
    if u.distance(q, place) <= threat.SIGHT then
      return true
    end
  end
  return false
end

function M.wave_safe(e, q, from)
  local wave = attack_book.wave_at(e.surface.index, q, threat.WATCH)
  if not wave then
    return true
  end
  local inside = from and attack_book.wave_at(e.surface.index, from, threat.WATCH)
  return inside ~= nil and inside.wave == wave.wave and u.distance(q, wave) > u.distance(from, wave)
end

-- (The look's judge of a turret's place, `group.saves`: combat_engage_rule.saves; a group read elsewhere has
-- none: then no wave is at it.)
function M.saved_at(e, q, group)
  if group.saves then
    return group.saves(q)
  end
  return M.wave_safe(e, q)
end

function M.home(cid, e)
  local spiral = storage.scout_spiral and storage.scout_spiral[cid]
  return spiral and { x = spiral.cx, y = spiral.cy } or e.force.get_spawn_position(e.surface)
end

-- Those of `found` that are armed (combat_tools.armed).
local function armed(found)
  local out = {}
  for _, turret in pairs(found) do
    if tools.armed(turret) then
      out[#out + 1] = turret
    end
  end
  return out
end

function M.guns(e, centre, radius)
  return e.surface.find_entities_filtered({
    position = centre,
    radius = radius,
    force = e.force,
    type = "ammo-turret",
  })
end

function M.turrets(e, centre, radius)
  return armed(M.guns(e, centre, radius))
end

-- The places of the armed turrets of her whole base.
local function base_turrets(e)
  local out = {}
  local found = base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })
  for i, turret in ipairs(armed(found)) do
    out[i] = turret.position
  end
  return out
end

-- Whether the companion `other` is no danger to lead the units of `group` to: the two kill it there -- the
-- look's judge (`group.beside`: combat_allies.beside); a group read elsewhere has none.
local function fought_beside(other, group)
  return not (group and group.beside) or group.beside(other)
end

function M.companions(cid, may_join, group)
  local out = {}
  for other, c in pairs(storage.companions or {}) do
    local there = other ~= cid and c.entity and c.entity.valid and may_join(other, c)
    if there and fought_beside(other, group) then
      out[#out + 1] = { x = c.entity.position.x, y = c.entity.position.y, guard = other }
    end
  end
  return out
end

-- Whether point `q` is a safe haven from where she stands (module header; a gun turret in a base a wave
-- is at is none either).
local function safe(e, q, waves, units, failed)
  local danger = ground.nest_at(e, q) or not M.wave_safe(e, q)
  return not danger and not M.failed_at(q, failed) and ground.threat_to(e, q, units, waves) == 0
end

function M.nearest_safe(e, points, waves, units, failed, suits)
  local sorted = {}
  for i, q in ipairs(points) do
    sorted[i] = { q = q, distance = u.distance(q, e.position), order = i }
  end
  table.sort(sorted, function(a, b)
    return a.distance < b.distance or (a.distance == b.distance and a.order < b.order)
  end)
  for _, one in ipairs(sorted) do
    if safe(e, one.q, waves, units, failed) and (not suits or suits(one.q)) then
      return one.q
    end
  end
  return nil
end

function M.turret_haven(e, group, failed)
  -- (the way to a turret may cross a wave: a wave is fought there; the turret stands in none)
  return M.nearest_safe(e, base_turrets(e), false, group.units, failed, function(q)
    return not chasers.toward(e.position, q, group) and M.saved_at(e, q, group)
  end)
end

function M.haven(cid, e, may_join, group, failed)
  local units = group.units
  return M.turret_haven(e, group, failed)
    or M.nearest_safe(e, M.companions(cid, may_join, group), true, units, failed)
    or M.nearest_safe(e, { M.home(cid, e) }, true, units, failed)
end

function M.flees_from(rec, group)
  local flight = rec and rec.state == "flee" and rec.flight
  if not (flight and flight.threat) or flight.why == "stalemate" then
    return false
  end
  return threat.any_of(flight.threat.members, group)
end

function M.flight_beside(cid, group)
  for other, rec in pairs(storage.combat_loop or {}) do
    if other ~= cid and u.body(other) and M.flees_from(rec, group) then
      return rec.flight
    end
  end
  return nil
end

return M
