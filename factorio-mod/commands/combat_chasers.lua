-- The units after a companion on her flight (factorio-ai docs/combat.md 3.7; asked by combat_flight,
-- combat_engage_rule and combat_loop's heal).
-- Why: units that overtook her on her way stand before her like units she runs into, and only the
-- first kind is no reason to turn from her turrets; both look the same in one read, so what each
-- did before in the fight is kept here.
--   toward(p, q, group) -- whether `q` lies on the side of her (at `p`) the group's units are on: its way
--              toward their centre (a group with no units has no side)
--   round(p, place, group) -- the directions ({dx, dy} each) her way from `p` to `place` may take, the better
--              first: straight there, or -- where that leads toward the units -- at a right angle off their
--              side, to the nearer hand and to the other: with the units behind her at every look, she comes
--              round to a companion they stand before
--   home(e, rec, group, backed) -- her backline's home (`backed`) while its way leads off the units of
--              `group`, else nil: the one judge of taking it as a flight's refuge and of keeping it; the
--              units that stand toward it now and were behind her before in her fight (`rec`, her loop's
--              record: rec.behind = {unit_number = true}, written here only) are not counted
--   waits(e, rec, backed) -- whether she, healed after a flight from units she could not kill (rec.fled:
--              combat_threat.units_fled), waits the quiet time out; at her armed backline (`backed`)
--              only while one of them came nearer since her last look, or was not looked at yet
--              (rec.fled.far = {unit_number = its distance then}, written here only)
local u = require("commands.init")
local geometry = require("commands.geometry")

-- the cosine a way at right angles to the group's side counts as (no float noise)
local SIDE_EPSILON = 1e-6

local M = {}

function M.toward(p, q, group)
  if not (group.units and #group.units > 0 and group.x) then
    return false
  end
  local dot = (q.x - p.x) * (group.x - p.x) + (q.y - p.y) * (group.y - p.y)
  return dot > SIDE_EPSILON * u.distance(p, q) * u.distance(p, group)
end

function M.round(p, place, group)
  local dx, dy = geometry.unit(place.x - p.x, place.y - p.y)
  if not M.toward(p, place, group) then
    return { { dx, dy } }
  end
  local ux, uy = geometry.unit(group.x - p.x, group.y - p.y)
  local side = (ux * dy - uy * dx) >= 0 and 1 or -1
  return { { -uy * side, ux * side }, { uy * side, -ux * side } }
end

function M.home(e, rec, group, backed)
  if not backed then
    return nil
  end
  rec.behind = rec.behind or {}
  local units, x, y = {}, 0, 0
  for _, one in ipairs(group.units or {}) do
    local at, number = one.entity.position, one.entity.unit_number or 0
    local ahead = M.toward(e.position, backed, { units = { one }, x = at.x, y = at.y })
    if not (ahead and rec.behind[number]) then
      units[#units + 1] = one
      x, y = x + at.x, y + at.y
    end
    rec.behind[number] = rec.behind[number] or not ahead or nil
  end
  local count = math.max(#units, 1)
  return not M.toward(e.position, backed, { units = units, x = x / count, y = y / count }) and backed or nil
end

local function coming(e, fled)
  local before, far, nearer = fled.far, {}, false
  for _, unit in ipairs(fled.members or {}) do
    if unit.valid then
      local distance = u.distance(e.position, unit.position)
      far[unit.unit_number] = distance
      nearer = nearer or not before or distance < (before[unit.unit_number] or 0)
    end
  end
  fled.far = far
  return nearer
end

function M.waits(e, rec, backed)
  local fled = rec and rec.fled
  return fled ~= nil and (not backed or coming(e, fled))
end

return M
