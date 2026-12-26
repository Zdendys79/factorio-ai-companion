-- Which units a booked group holds (commands/roam_book.lua; factorio-ai docs/combat.md 3.7; P28: she
-- fights only with a sure end, so whoever judges a fight must know all it is with).
--
-- Why: no one look sees a whole crowd, and its units mill about. A group told by the number of units a
-- look saw shrinks with every look from its rim, and a companion is sent at a crowd told as a few. A
-- unit seen there stays the group's until something was seen that says it is not.
-- What: `rec.members` = {[unit number] = {entity, name, x, y, away}}: the place she last saw it at and since
-- when it is away from the group's danger --
-- - names_of(group): the unit counts of a read group by name, and the longest reach at which its units
--   see her before her next look: a unit's sight (vision_distance) plus its run in one look -- seen, she
--   is caught, so her keep-off ends where no unit of it can see her by then;
-- - book(rec, units, camps): the units `units` (threat entries) noted for the record: a camp's join
--   those it has and leave the other `camps`, a group on its way is what was seen of it last;
-- - look(cid, rec, there, p, seen): companion `cid`'s look from `p` that sees the units `seen` ({[unit
--   number] = its entity}), `there` (threat entries) of them in the camp's danger: those are the camp's --
--   while they run through it together (roam_motion.heading) only the ones that stand. One away for its
--   units' pursuit time -- seen elsewhere, or not seen though its place was (of one that ran out of the
--   camp's danger: that, or the camp's ground) -- is its own no more; one that died is once her look holds
--   that;
-- - none_left(rec): whether every unit booked for the camp died, left it or joined another camp (what kills
--   them is ours, so a death is known wherever it was);
-- - any_lives(rec), last_place(rec): whether a unit it still books lives, wherever it stands; the place such
--   a one was last seen at (the same one for every companion), or nil;
-- - most_died(rec): whether the death of its units ended the camp: of all it ever booked -- those that left
--   it are kept in `rec.past` = {[unit number] = entity} -- more are dead than live on, here or elsewhere;
-- - met(recs, seen): the unit counts by name and their total of the records `recs` and the entities `seen`
--   (nil: none), each living unit once;
-- - tally(rec): the record's own counts, told as its size, read again.
local u = require("commands.init")
local threat = require("commands.combat_threat")
local motion = require("commands.roam_motion")

local M = {}

M.MILLS = 16 -- tiles a unit mills about its place: farther inside her watch it would have been seen

-- How far a unit named `name` sees her before her next look.
local function sight_of(name)
  local proto = prototypes.entity[name]
  return proto and (proto.vision_distance or 0) + (proto.speed or 0) * threat.LOOK_TICKS or 0
end

function M.names_of(group)
  local out, sight = {}, 0
  for _, one in ipairs(group.units) do
    local name = one.entity and one.entity.valid and one.entity.name
    if name then
      out[name] = (out[name] or 0) + 1
      sight = math.max(sight, sight_of(name))
    end
  end
  return out, sight
end

function M.met(recs, seen)
  local names, units, counted = {}, 0, {}
  local function add(entity)
    local unit = entity.valid and entity.unit_number
    if unit and not counted[unit] then
      counted[unit] = true
      names[entity.name], units = (names[entity.name] or 0) + 1, units + 1
    end
  end
  for _, rec in ipairs(recs) do
    for _, one in pairs(rec.members or {}) do
      add(one.entity)
    end
  end
  for _, entity in ipairs(seen or {}) do
    add(entity)
  end
  return names, units
end

function M.tally(rec)
  if rec.members then
    rec.names, rec.units = M.met({ rec })
  end
end

-- The unit `entity` a member of the record `rec`, where it stands now.
local function join(rec, entity)
  local p = entity.position
  rec.members = rec.members or {}
  rec.members[entity.unit_number] = { entity = entity, name = entity.name, x = p.x, y = p.y }
end

-- The member of number `unit` of the record `rec` its own no more.
local function part(rec, unit)
  rec.past = rec.past or {}
  rec.past[unit], rec.members[unit] = rec.members[unit].entity, nil
end

function M.book(rec, units, camps)
  if not rec.still then
    rec.members = nil
  end
  for _, one in ipairs(units) do
    if one.entity.valid then
      join(rec, one.entity)
      for _, other in ipairs(rec.still and camps or {}) do
        if other ~= rec and other.members and other.members[one.entity.unit_number] then
          part(other, one.entity.unit_number)
        end
      end
    end
  end
  M.tally(rec)
end

-- How far inside a watch from `p` the ground lies where the member `one` of the camp `rec` would stand if it
-- were its own still: its last place; for one that ran out of the camp's danger the camp's ground will do.
local function inside_watch(rec, one, p)
  local inside = threat.WATCH - u.distance(one, p)
  if u.distance(one, rec) <= rec.radius then
    return inside
  end
  return math.max(inside, threat.WATCH - u.distance(rec, p) - (rec.spread or 0))
end

-- The member `one` of the camp `rec` (`unit`: its number), not in its danger at a look from `p`, judged
-- (module header: look); true once it is its own no more.
local function left(rec, unit, one, p, seen)
  local inside = inside_watch(rec, one, p)
  if not one.entity.valid then
    return inside >= 0
  end
  local elsewhere = seen[unit]
  if elsewhere then
    one.x, one.y = elsewhere.position.x, elsewhere.position.y
  elseif inside < M.MILLS then
    return false
  end
  one.away = one.away or game.tick
  return game.tick - one.away >= (rec.pursue or 1)
end

function M.look(cid, rec, there, p, seen)
  local here, together = {}, motion.heading(cid, there) ~= nil
  for _, one in ipairs(there) do
    local unit = one.entity.unit_number
    here[unit] = true
    local mills = not together and motion.run_of(cid, one) ~= nil
    if (rec.members and rec.members[unit]) or mills or motion.stands(cid, one) then
      join(rec, one.entity)
    end
  end
  for unit, one in pairs(rec.members or {}) do
    if not here[unit] and left(rec, unit, one, p, seen) then
      part(rec, unit)
    end
  end
  M.tally(rec)
end

function M.none_left(rec)
  return rec.members ~= nil and not M.any_lives(rec)
end

function M.any_lives(rec)
  for _, one in pairs(rec.members or {}) do
    if one.entity.valid then
      return true
    end
  end
  return false
end

function M.last_place(rec)
  local first
  for unit, one in pairs(rec.members or {}) do
    first = one.entity.valid and math.min(first or unit, unit) or first
  end
  local one = first and rec.members[first]
  return one and { x = one.x, y = one.y } or nil
end

function M.most_died(rec)
  local more_dead, members = 0, rec.members or {}
  for _, one in pairs(members) do
    more_dead = more_dead + (one.entity.valid and -1 or 1)
  end
  for unit, entity in pairs(rec.past or {}) do
    more_dead = more_dead + (members[unit] and 0 or entity.valid and -1 or 1)
  end
  return more_dead > 0
end

return M
