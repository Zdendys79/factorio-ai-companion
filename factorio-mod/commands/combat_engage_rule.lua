-- The engage rule's arithmetic (factorio-ai docs/combat.md 3.4; commands/combat_loop.lua): whether
-- she kills a group, how long an engagement may last, where she aims and steps.
--   aim(rec, group, gun_range)       -- rec.target: the nearest unit within her gun's range, or nil
--   killable(e, group, kit, nums)    -- whether she kills `group` before it takes her below
--                                       RESERVE_SHARE, and the seconds it takes
--   caught(e, flight, group)         -- whether units in her watch outrun her flight (not one
--                                       from a stalemate or a worm)
--   survives(e, group, kit, nums)    -- whether she outlives `group` in a fight she cannot run
--                                       from (her whole health, not the reserve)
--   cornered(rec, e, group, kit, nums) -- whether units that outrun her, once she fled the fight,
--                                       are fought since she survives them (combat_loop's decide)
--   turns_on(e, flight, group, kit, nums) -- whether a caught flight turns on the units in her
--                                       watch (she survives them)
--   turns(cid, e, flight, group, kit, nums, stand_tiles) -- whether her flight turns into a fight:
--                                       an armed flight within `stand_tiles` of its refuge with
--                                       the group on her, a caught one she wins alone (turns_on)
--                                       or beside the turrets she carries (combat_stand.check: a
--                                       check only, nothing set down), or her clearing's expected
--                                       fight (nest_clear.expects)
--   engage_ticks(e, group, nums, seconds) -- ticks an engagement may last from now
--   in_reach(e, group, nums, look_ticks) -- whether its nearest unit is within her gun's range plus
--                                       one look's run (on a clearing's walk a fight starts
--                                       only there)
--   engage_move(e, group, nums, look_ticks, held, skip) -- her step ("kite" away, "close" in -- never
--                                       `held`: she fights from where she stands; only on a unit
--                                       within her gun's range plus one look's run or attacking
--                                       the base (attack_book.wave_at), never on one
--                                       in a seen nest's danger but the `skip` ones: a clearing's
--                                       fight) or nil
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local attack_book = require("commands.attack_book")
local nest_clear = require("commands.nest_clear")
local stand = require("commands.combat_stand")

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
      local inside = threat.keep(e, one, gun_range, look_ticks) - one.distance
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

-- The flights that never turn on their chasers: from a stalemate she fought (the same fight
-- again) and off a worm (never a gun fight in its range).
local NEVER_TURNS = { stalemate = true, nest = true }

-- Whether units in her watch caught her flight: they outrun her (combat_flight.escapes: their
-- speed against her run, the prototypes') -- running from what is faster cannot succeed, whatever
-- the flight began for (a group, a wave at the base, a hit) but NEVER_TURNS.
function M.caught(e, flight, group)
  return not NEVER_TURNS[flight.why] and #group.units > 0 and not flight_way.escapes(e, group)
end

-- Whether she outlives `group` in a fight she cannot run from: her ammo holds its rounds and its
-- damage over her time to kill it, plus one more attack of each of its units (one cooldown: a unit
-- still bites between her last round and its death), stays below her health. The reserve of
-- killable is the bar for a fight she may decline; from chasers that outrun her a flight only adds
-- their bites, so the bar is her life less that one cooldown.
function M.survives(e, group, kit, nums)
  if not kit or group.immune or group.rounds > kit.rounds then
    return false
  end
  local last = 0
  for _, unit in ipairs(group.units or {}) do
    local row = unit.row or {}
    last = last + (row.hit or 0) + (row.burn or 0) * (row.per_second and 1 / row.per_second or 0)
  end
  return group.rounds / nums.rate * group.dps + last < e.health
end

-- Whether she fights `group` though she may not kill it above her reserve: she fled this fight
-- already (`rec`, her loop's record: in flight, or marked outnumbered), its units outrun her
-- (combat_flight.escapes) and she outlives them (survives) -- a flight would only add their bites.
function M.cornered(rec, e, group, kit, nums)
  local fled = rec ~= nil and (rec.state == "flee" or rec.outnumbered == true)
  return fled and #group.units > 0 and not flight_way.escapes(e, group) and M.survives(e, group, kit, nums)
end

-- Whether a caught flight turns on the units in her watch: she outlives the fight (survives).
function M.turns_on(e, flight, group, kit, nums)
  return M.caught(e, flight, group) and M.survives(e, group, kit, nums)
end

-- Whether her flight turns into a fight (module header).
function M.turns(cid, e, flight, group, kit, nums, stand_tiles)
  local refuge = flight.refuge ~= nil and kit ~= nil and #group.units > 0
  local beside = kit ~= nil and M.caught(e, flight, group)
  return (refuge and u.distance(e.position, flight.refuge) <= stand_tiles)
    or M.turns_on(e, flight, group, kit, nums)
    or (beside and stand.check(cid, e, group, kit, nums, stand_tiles) ~= false)
    or nest_clear.expects(cid, e, group, kit)
end

-- Ticks an engagement may last from now: ENGAGE_SLACK x its time to kill plus WALK_SLACK x her
-- run to her gun's range of the nearest unit (at least ENGAGE_MIN_TICKS).
function M.engage_ticks(e, group, nums, seconds)
  local nearest = group.nearest
  local gap = nearest and math.max(0, nearest.distance - nums.range) or 0
  local run = gap / threat.run_speed(e)
  return math.max(M.ENGAGE_MIN_TICKS, math.ceil(threat.ENGAGE_SLACK * seconds * 60 + threat.WALK_SLACK * run))
end

function M.in_reach(e, group, nums, look_ticks)
  local nearest = group.nearest
  local run = threat.run_speed(e) * look_ticks
  return nearest ~= nil and nearest.distance <= nums.range + run
end

-- Whether she closes in on `nearest` (module header): beyond her gun's range by no more than one
-- look's run -- an attacker of the base (in a wave's area) by any distance --, and off every seen
-- nest's danger but the `skip` ones.
local function closes(e, nearest, nums, look_ticks, skip)
  local at = nearest.entity.position
  local attacker = attack_book.wave_at(e.surface.index, at, 0) ~= nil -- (the base's: closed on)
  return nearest.distance > nums.range
    and (attacker or M.in_reach(e, { nearest = nearest }, nums, look_ticks))
    and not flight_way.nest_danger(e, at, skip)
end

-- Her move in an engagement: away from a threat whose keep she stands in ("kite"), else towards
-- the nearest unit while she closes on it ("close"; not `held`), else none.
function M.engage_move(e, group, nums, look_ticks, held, skip)
  local away = step_away(e, group, nums.range, look_ticks)
  if away then
    return away, "kite"
  end
  local nearest = group.nearest
  if nearest and not held and closes(e, nearest, nums, look_ticks, skip) then
    return u.get_direction(e.position, nearest.entity.position), "close"
  end
  return nil, nil
end

return M
