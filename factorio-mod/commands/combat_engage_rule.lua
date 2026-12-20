-- The engage rule's arithmetic (factorio-ai docs/combat.md 3.4; commands/combat_loop.lua): whether
-- she kills a group, how long an engagement may last, where she aims and steps.
--   aim(rec, group, gun_range)       -- rec.target: the nearest unit within her gun's range, or nil
--   killable(e, group, kit, nums)    -- whether she kills `group` before it takes her below
--                                       RESERVE_SHARE, and the seconds it takes
--   engage_ticks(e, group, nums, seconds) -- ticks an engagement may last from now
--   engage_move(e, group, nums, look_ticks, held) -- her step ("kite" away, "close" in -- never
--                                       `held`: she fights from where she stands) or nil
local u = require("commands.init")
local threat = require("commands.combat_threat")

local M = {}

M.ENGAGE_MIN_TICKS = 600 -- an engagement may last at least this

-- The nearest unit within her gun's range she shoots, or none.
function M.aim(rec, group, gun_range)
  local nearest = group.nearest
  rec.target = nearest and gun_range and nearest.distance <= gun_range and nearest.entity or nil
end

-- The step away from the threat she stands deepest within the keep of, or nil.
local function step_away(e, group, gun_range, look_ticks)
  local worst, depth = nil, 0
  for _, list in ipairs({ group.units, group.worms }) do
    for _, one in ipairs(list) do
      local inside = threat.keep(one, gun_range, look_ticks) - one.distance
      if inside > depth then
        worst, depth = one, inside
      end
    end
  end
  if not worst then
    return nil
  end
  local p, from = e.position, worst.entity.position
  return u.get_direction(p, { x = 2 * p.x - from.x, y = 2 * p.y - from.y })
end

-- Whether she kills `group` with `kit` before it takes her below RESERVE.
function M.killable(e, group, kit, nums)
  if not kit or group.immune or group.rounds > kit.rounds then
    return false
  end
  local seconds = group.rounds / nums.rate
  return seconds * group.dps < e.health - threat.RESERVE_SHARE * e.max_health, seconds
end

-- Ticks an engagement may last from now: ENGAGE_SLACK x its time to kill plus WALK_SLACK x her
-- run to her gun's range of the nearest unit (at least ENGAGE_MIN_TICKS).
function M.engage_ticks(e, group, nums, seconds)
  local nearest = group.nearest
  local gap = nearest and math.max(0, nearest.distance - nums.range) or 0
  local run = gap / prototypes.entity[e.name].running_speed
  return math.max(M.ENGAGE_MIN_TICKS, math.ceil(threat.ENGAGE_SLACK * seconds * 60 + threat.WALK_SLACK * run))
end

-- Her move in an engagement: away from a threat whose keep she stands in ("kite"), else towards
-- the nearest unit while it is beyond her gun's range ("close"; not `held`), else none.
function M.engage_move(e, group, nums, look_ticks, held)
  local away = step_away(e, group, nums.range, look_ticks)
  if away then
    return away, "kite"
  end
  local nearest = group.nearest
  if nearest and nearest.distance > nums.range and not held then
    return u.get_direction(e.position, nearest.entity.position), "close"
  end
  return nil, nil
end

return M
