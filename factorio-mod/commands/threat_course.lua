-- Whether a knot of the units a companion watches comes at her (factorio-ai docs/combat.md 3.7;
-- P28: keep a distance from enemies, flee from large numbers of them -- the ones that come).
--
-- Why: one unit's run carried on is no course of its group -- a crowd milling far off sends one of
-- its units her way at almost every look, and calling the companions together for it holds their
-- work for nothing; a group is judged by its own centre and course, and a group she fled from
-- with nothing come near and she unhurt is no reason again until it is nearer than it was.
-- What:
-- - note(cid, units): the places of the units (threat entries) at her look kept for the next two
--   looks (asked once a look: combat_still.threat);
-- - comes(cid, e, part): whether the knot `part` (roam_knots.knots) comes at her: most of its
--   units noted at her last two looks, its centre nearer to her by more than MOVED at each of the
--   two looks, its course carried on as far as she stands bringing it within its spread and its
--   units' sight of her (combat_threat.sight_of: its nearest unit sees her first) -- and, passed
--   before, its units nearer than they were then; the units that run at her apart from the rest
--   (each nearer to her at both looks by more than half the run of its speed in a look: a few
--   attackers leaving a still crowd) judged so as a group of their own;
-- - coming(cid, e, units, wider): the nearest of the knots of `units` that comes at her so -- within
--   `wider` tiles more --, as a read of its own (combat_threat.group_of) with its `course` ({x, y}: its
--   run since her last look), or nil: what she steps aside from (commands/combat_aside.lua);
-- - runners(cid, e, units): {[unit_number] = true} of the units that run at her themselves, each nearer
--   to her at both her last looks (leaving) -- whatever knot it runs in or passes;
-- - upon(cid, e, units): `units` less every knot that stands apart, as one read
--   (combat_threat.group_of), or nil: what a fight of hers now is fought with. A knot stands apart when
--   none of it sees her and, watched since her last look, it neither comes at her nor is on its way
--   (roam_motion.heading: the rear of a wave is) -- a camp in her watch is no part of a raid;
-- - passed(cid, e): her flight over with nothing near her and she unhurt (combat_loop heal): each
--   unit noted at this look kept with its distance -- its knot no reason again until nearer;
-- - leave(cid, units): the units of a fight that did not come to her marked while she watches them;
-- - left(cid, units): whether most of `units` are marked so: she begins no new fight with them out
--   of her reach (combat_engage_rule.left_alone).
-- storage.threat_course[cid] = {tick, at = {[unit_number] = {now, last, before}: {x, y} each},
--   passed = {[unit_number] = distance}, left = {[unit_number] = true}}
local u = require("commands.init")
local threat = require("commands.combat_threat")
local ground = require("commands.combat_flight_ground")
local motion = require("commands.roam_motion")
local knots = require("commands.roam_knots")

local M = {}

-- Her book, new when the last look is too old to be the one before this.
local function book(cid)
  storage.threat_course = storage.threat_course or {}
  return storage.threat_course[cid] or { tick = 0, at = {}, passed = {}, left = {} }
end

function M.note(cid, units)
  local st = book(cid)
  local was = game.tick - st.tick <= 2 * threat.LOOK_TICKS and st.at or {}
  local at, passed, left = {}, {}, {}
  for _, one in ipairs(units) do
    local id = one.entity.unit_number
    if id then
      local old = was[id] or {}
      local p = one.entity.position
      at[id] = { now = { x = p.x, y = p.y }, last = old.now, before = old.last }
      passed[id], left[id] = st.passed[id], st.left[id]
    end
  end
  storage.threat_course[cid] = { tick = game.tick, at = at, passed = passed, left = left }
end

-- The mean of the places `field` of the units `ids` (book `st`).
local function centre(st, ids, field)
  local x, y = 0, 0
  for _, id in ipairs(ids) do
    x, y = x + st.at[id][field].x, y + st.at[id][field].y
  end
  return { x = x / #ids, y = y / #ids }
end

-- Whether the units `ids` passed before are no nearer to `p` now than then (passed).
local function no_nearer(st, ids, p)
  local was, now, count = 0, 0, 0
  for _, id in ipairs(ids) do
    if st.passed[id] then
      was, now, count = was + st.passed[id], now + u.distance(st.at[id].now, p), count + 1
    end
  end
  return count * 2 > #ids and now >= was - motion.MOVED
end

-- Whether the centre of the units `ids` (book `st`) came nearer to `p` by more than MOVED at each
-- of her last two looks; its place now and at the last look, and its distance now.
local function nearer(st, ids, p)
  local now, last, before = centre(st, ids, "now"), centre(st, ids, "last"), centre(st, ids, "before")
  local near, was = u.distance(now, p), u.distance(last, p)
  return near < was - motion.MOVED and was < u.distance(before, p) - motion.MOVED, now, last, near
end

-- The tiles from the centre `middle` of the units `ids` (book `st`) to the farthest of them now.
local function spread_of(st, ids, middle)
  local spread = 0
  for _, id in ipairs(ids) do
    spread = math.max(spread, u.distance(st.at[id].now, middle))
  end
  return spread
end

-- The run {x, y} since her last look of the units `ids` when they come at her `e` as one group,
-- within `sight` of her and their spread (module header: comes), else nil.
local function approaches(st, e, ids, sight)
  local p = e.position
  local closing, now, last, near = nearer(st, ids, p)
  if not closing or no_nearer(st, ids, p) then
    return nil
  end
  local run = { x = now.x - last.x, y = now.y - last.y }
  local seen = sight + spread_of(st, ids, now)
  local k = (near + seen) / math.sqrt(run.x * run.x + run.y * run.y)
  local on = { x = now.x + run.x * k, y = now.y + run.y * k }
  return ground.leg_enters(now, on, p, seen) and run or nil
end

-- The units of `ids` that run at her apart from the rest (`names`: id -> its kind): each nearer
-- to her at each of her last two looks by more than half the run its prototype's speed makes in a
-- look (straight at her within 60 degrees -- a few attackers leaving a still crowd; units milling
-- in it do not run so).
local function leaving(st, ids, names, p)
  local out = {}
  for _, id in ipairs(ids) do
    local proto, rec = prototypes.entity[names[id]], st.at[id]
    local run = (proto and proto.speed or 0) * threat.LOOK_TICKS / 2
    local now, last, before = u.distance(rec.now, p), u.distance(rec.last, p), u.distance(rec.before, p)
    if run > motion.MOVED and now < last - run and last < before - run then
      out[#out + 1] = id
    end
  end
  return out
end

-- The units of the knot `part` that come at her within `wider` tiles more (module header: comes), by
-- their unit numbers, and their run; nil when none do.
local function comers(cid, e, part, wider)
  local st, ids, names, sight = book(cid), {}, {}, 0
  for _, one in ipairs(part) do
    local rec = st.at[one.entity.unit_number or 0]
    if rec and rec.before then
      ids[#ids + 1] = one.entity.unit_number
      names[one.entity.unit_number] = one.entity.name
    end
    sight = math.max(sight, threat.sight_of(e, one.entity) or 0)
  end
  if #ids * 2 <= #part or sight <= 0 then
    return nil
  end
  local run = approaches(st, e, ids, sight + wider)
  if run then
    return ids, run
  end
  local apart = leaving(st, ids, names, e.position)
  run = #apart > 0 and #apart < #ids and approaches(st, e, apart, sight + wider)
  if run then
    return apart, run
  end
  return nil
end

function M.runners(cid, e, units)
  local st, ids, names, runs = book(cid), {}, {}, {}
  for _, one in ipairs(units) do
    local id = one.entity.unit_number or 0
    if st.at[id] and st.at[id].before then
      ids[#ids + 1], names[id] = id, one.entity.name
    end
  end
  for _, id in ipairs(leaving(st, ids, names, e.position)) do
    runs[id] = true
  end
  return runs
end

function M.comes(cid, e, part)
  return comers(cid, e, part, 0) ~= nil
end

function M.coming(cid, e, units, wider)
  local best
  for _, part in ipairs(knots.knots({ units = units, x = 0, y = 0 })) do
    local ids, run = comers(cid, e, part, wider)
    local member, own = {}, {}
    for _, id in ipairs(ids or {}) do
      member[id] = true
    end
    for _, one in ipairs(part) do
      own[#own + 1] = member[one.entity.unit_number or 0] and one or nil
    end
    local group = ids and threat.group_of(own, 0)
    if group and (not best or group.nearest.distance < best.nearest.distance) then
      best, group.course = group, run
    end
  end
  return best
end

-- Whether the knot `part` stands apart from a fight of hers now (module header: upon).
local function apart(cid, e, part)
  local watched = 0
  for _, one in ipairs(part) do
    if threat.sees(e, one) then
      return false
    end
    watched = watched + (motion.run_of(cid, one) and 1 or 0)
  end
  return watched * 2 > #part and not motion.heading(cid, part) and not M.comes(cid, e, part)
end

function M.upon(cid, e, units)
  local own = {}
  for _, part in ipairs(knots.knots({ units = units, x = 0, y = 0 })) do
    if not apart(cid, e, part) then
      for _, one in ipairs(part) do
        own[#own + 1] = one
      end
    end
  end
  return #own > 0 and threat.group_of(own, 0) or nil
end

function M.passed(cid, e)
  local st = book(cid)
  for id, rec in pairs(st.at) do
    st.passed[id] = u.distance(rec.now, e.position)
  end
  storage.threat_course[cid] = st
end

function M.leave(cid, units)
  local st = book(cid)
  for _, one in ipairs(units) do
    st.left[one.entity.unit_number or 0] = true
  end
  storage.threat_course[cid] = st
end

function M.left(cid, units)
  local marked, count = book(cid).left, 0
  for _, one in ipairs(units) do
    count = count + (marked[one.entity.unit_number or 0] and 1 or 0)
  end
  return count * 2 > #units
end

return M
