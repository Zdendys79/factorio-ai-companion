-- Whether a knot of the units a companion watches comes at her (factorio-ai docs/combat.md 3.7;
-- P28: keep a distance from enemies, flee from large numbers of them -- the ones that come).
--
-- Why: one unit's run carried on is no course of its group -- a crowd milling far off sends one of
-- its units her way at almost every look, and a flight from it every few hundred ticks holds her
-- work for nothing; a group is judged by its own centre and course, and a group she fled from
-- with nothing come near and she unhurt is no reason again until it is nearer than it was.
-- What:
-- - note(cid, units): the places of the units (threat entries) at her look kept for the next two
--   looks (asked once a look: combat_still.threat);
-- - comes(cid, e, part): whether the knot `part` (roam_knots.knots) comes at her: most of its
--   units noted at her last two looks, its centre nearer to her by more than MOVED at each of the
--   two looks, its course carried on as far as she stands bringing it within its sight of her
--   (combat_threat.sight_of) -- and, passed before, its units nearer than they were then; the
--   units that run at her apart from the rest (each nearer to her at both looks by more than half
--   the run of its speed in a look: a few attackers leaving a still crowd) judged so as a group of
--   their own;
-- - passed(cid, e): her flight over with nothing near her and she unhurt (combat_loop heal): each
--   unit noted at this look kept with its distance -- its knot no reason again until nearer.
-- storage.threat_course[cid] = {tick, at = {[unit_number] = {now, last, before}: {x, y} each},
--   passed = {[unit_number] = distance}}
local u = require("commands.init")
local threat = require("commands.combat_threat")
local ground = require("commands.combat_flight_ground")
local motion = require("commands.roam_motion")

local M = {}

-- Her book, new when the last look is too old to be the one before this.
local function book(cid)
  storage.threat_course = storage.threat_course or {}
  return storage.threat_course[cid] or { tick = 0, at = {}, passed = {} }
end

function M.note(cid, units)
  local st = book(cid)
  local was = game.tick - st.tick <= 2 * threat.LOOK_TICKS and st.at or {}
  local at, passed = {}, {}
  for _, one in ipairs(units) do
    local id = one.entity.unit_number
    if id then
      local old = was[id] or {}
      local p = one.entity.position
      at[id] = { now = { x = p.x, y = p.y }, last = old.now, before = old.last }
      passed[id] = st.passed[id]
    end
  end
  storage.threat_course[cid] = { tick = game.tick, at = at, passed = passed }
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

-- Whether the units `ids` come at her `e` as one group (module header: comes).
local function approaches(st, e, ids, sight)
  local p = e.position
  local closing, now, last, near = nearer(st, ids, p)
  if not closing or no_nearer(st, ids, p) then
    return false
  end
  local run = { x = now.x - last.x, y = now.y - last.y }
  local k = (near + sight) / math.sqrt(run.x * run.x + run.y * run.y)
  return ground.leg_enters(now, { x = now.x + run.x * k, y = now.y + run.y * k }, p, sight)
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

function M.comes(cid, e, part)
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
    return false
  end
  if approaches(st, e, ids, sight) then
    return true
  end
  local apart = leaving(st, ids, names, e.position)
  return #apart > 0 and #apart < #ids and approaches(st, e, apart, sight)
end

function M.passed(cid, e)
  local st = book(cid)
  for id, rec in pairs(st.at) do
    st.passed[id] = u.distance(rec.now, e.position)
  end
  storage.threat_course[cid] = st
end

return M
