-- What a fight in the open costs the companions who fight it side by side (factorio-ai docs/combat.md 3.4,
-- 7.5; asked by commands/combat_pair_judge.lua).
--
-- Why: the plain reckoning (nest_units_judge.swarm_damage) lets every unit bite from the first second on;
-- a pack that runs at two guns loses its first ones on the way, and what is left of it bites one of the
-- two, not each her even share. How much of the reckoning the worst-hit one really takes is measured in
-- the arena.
-- What:
-- - seconds(party, group): the seconds the guns of `party` ({e, kit, nums} each) take to kill the units of
--   `group`, or nil when none of them hurts one;
-- - damage(member, group, seconds, alone): the damage `member` takes when the pack goes for her, by her
--   own armour: all of it for the first `alone` seconds (until the last helper is there), then the measured
--   share; a worm's whole;
-- - bites(member, group, seconds): the same share while none of them falls: a run of `seconds` with the pack
--   at her heels;
-- - last_bite(member, group): one hit on her of the hardest hitting unit: the last one bites once more while
--   it dies.
local threat = require("commands.combat_threat")
local units_judge = require("commands.nest_units_judge")

local M = {}

-- Of the damage reckoned for a whole pack, what the worst-hit of two companions took in the arena, by unit
-- kind: small biters by 5 to 40 (0.28 at most as the mean of a number), the spitters among biters less yet;
-- a kind or a number not measured counts as the medium biter, the hardest one that was.
M.WORST_SHARE = { ["small-biter"] = 0.25, ["small-spitter"] = 0.25 }
M.MEASURED_MOST = 40
local UNMEASURED = 0.75

function M.seconds(party, group)
  local total = 0
  for name, count in pairs(units_judge.counted(threat.entities_of(group.units))) do
    local each = units_judge.seconds_to_kill(party, name)
    if not each then
      return nil
    end
    total = total + count * each
  end
  return total
end

-- The numbers of `member` for the threat entry `one`: her own armour's, not those of whoever read it.
local function row_of(member, one)
  return member.nums.by_name[one.entity.name] or one.row or {}
end

-- The damage a second of `group`'s units on `member`: reckoned whole, and the measured share of it.
local function pack_dps(member, group)
  local whole, shared, measured = 0, 0, #group.units <= M.MEASURED_MOST
  for _, one in ipairs(group.units) do
    local dps = row_of(member, one).dps or 0
    whole = whole + dps
    shared = shared + dps * (measured and M.WORST_SHARE[one.entity.name] or UNMEASURED)
  end
  return whole, shared
end

function M.bites(member, group, seconds)
  local _, shared = pack_dps(member, group)
  return shared * seconds
end

function M.damage(member, group, seconds, alone)
  local whole, shared = pack_dps(member, group)
  local worms, count = 0, #group.units
  for _, one in ipairs(group.worms or {}) do
    worms = worms + (row_of(member, one).dps or 0)
  end
  local pack = units_judge.swarm_damage(whole, seconds, count)
  local first = whole * alone
  local left = pack > 0 and math.max(0, 1 - first / pack) or 0
  return first + left * units_judge.swarm_damage(shared, seconds, count) + worms * (alone + seconds)
end

function M.last_bite(member, group)
  local most = 0
  for _, one in ipairs(group.units) do
    most = math.max(most, row_of(member, one).hit or 0)
  end
  return most
end

return M
