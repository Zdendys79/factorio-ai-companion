-- Whether her body can walk the first stretch of a flight's straight way (factorio-ai
-- docs/combat.md 3.7; commands/combat_flight.lua picks the goals, commands/combat_flight_check.lua
-- judges a flight's progress).
--
-- Why: a flight's leg walks straight at once while its route is found (standing in the units'
-- reach kills her: combat_loop's leg); a goal whose straight way her body cannot pass -- a tree,
-- a rock, water, a building, the units themselves -- leaves her pushing against it, a check later
-- turned or renewed as stuck, while units faster than her close in. A goal is picked only for a way
-- she can walk at least as far as the progress check judges her by.
-- What:
-- - CHECK_TICKS: ticks between two looks at a flight's progress (combat_flight_check.PROGRESS_TICKS);
-- - blocked(e, from, q): the first point of the straight way from `from` to `q` -- within
--   CHECK_TICKS of her run (combat_threat.run_speed) -- where her body does not fit
--   (can_place_entity of her prototype, looked at every width of her collision box), or nil.
local u = require("commands.init")
local threat = require("commands.combat_threat")

local M = {}

M.CHECK_TICKS = 120

-- The width of her body (her prototype's collision box), the step of the look along a way.
local function body_width(e)
  local box = prototypes.entity[e.name].collision_box
  return box.right_bottom.x - box.left_top.x
end

function M.blocked(e, from, q)
  local length = u.distance(from, q)
  if length == 0 then
    return nil
  end
  local stretch = math.min(length, threat.run_speed(e) * M.CHECK_TICKS)
  local step = body_width(e)
  local dx, dy = (q.x - from.x) / length, (q.y - from.y) / length
  local surface = e.surface
  for k = 2, math.floor(stretch / step) do -- (from a body's width beyond her own body)
    local at = { x = from.x + dx * step * k, y = from.y + dy * step * k }
    if not surface.can_place_entity({ name = e.name, position = at, force = e.force }) then
      return at
    end
  end
  return nil
end

return M
