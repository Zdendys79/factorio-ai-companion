-- The roaming groups seen (factorio-ai docs/combat.md 3.7; P28: a danger seen on the way is known
-- ground's danger for a while, P4: no step walks her back into it). A group's place is a danger for
-- its units' pursuit time times ROAM_PURSUITS, round its centre by its spread plus her watch; one on
-- its way (`heading`) for one pursuit time, carried on along its heading. One seen standing (`still`)
-- is a camp: a danger round its centre by its spread plus its units' sight until every map chunk its
-- spread touches was seen empty for EMPTY_PURSUITS pursuit times. A wave and a camp are two
-- records. Whether her looks saw a camp's ground empty is judged by commands/roam_look.lua.
--   note(si, group, still, from) -- the group's place booked (a group with units; the newest
--                        RING kept, a danger no more dropped first); `still`: a camp from now on
--                        (it did not come on in its pursuit time), or a function of a knot's units
--                        giving that and its heading, each knot judged by itself; a group is
--                        units that stand together -- each within the sight (vision_distance) of
--                        the next: units apart, knots far apart or one
--                        that wandered off, are booked each as a group of its own, with its own
--                        spread, so no scattered set makes one danger round its centre; each knot
--                        is the record whose danger holds its centre, the nearest pair first,
--                        each knot and record once (one camp, one identity); `from`: the look's
--                        place, `group.reach` how far it read every unit -- a camp it saw whole
--                        (within that reach) that no knot
--                        took but a knot reaches (its spread plus sight) is the same units booked
--                        twice, dropped into that knot's record (its older id, marks and past
--                        holds kept; no fought camp, never booked destroyed)
--   note_seen(cid, si, group, from) -- the group of companion `cid`'s look that is no threat to her
--                        (or no pursuer past her wait) booked, each knot by the one test of
--                        whether it came on (commands/roam_motion.lua): a camp, else a group on
--                        its way with its heading
--   note_standing(cid, si, group) -- of the units of her look that are a threat to her only the
--                        knots that did not come on booked, as camps, where no danger is booked yet
--                        (the others are her fight's or her flight's to book)
--   at(si, p)         -- the booked group whose danger holds point `p` on surface si now, or nil
--   groups_near(si, box), group_among(near, p) -- the booked groups whose danger may hold a point
--                        of the box {x1, y1, x2, y2} now, in at's order; at's answer for a point
--                        of that box from them (a band's points tested against these alone)
--   centre(rec)       -- where the record's group is now: a group on its way (heading: its run per
--                        tick) carried on from where it was noted, within its life; any other
--                        where it was seen
--   look(si, p, units) -- a look from `p` that sees the enemy units `units` (threat entries) in
--                        her watch: each camp whose ground it completes as seen empty is gone
--                        (commands/roam_look.lua)
--   in_sight_along(si, way, margin, except) -- the booked group (but `except`, a record or a test
--                        of one) whose units' sight,
--                        widened by `margin` tiles, a leg of `way` enters at any point, or nil: a
--                        walk, a work area. `way` = {xs, ys, n, x1, y1, x2, y2}: its n points and
--                        their bounding box (a group off the box by more than its sight is skipped)
--   way(points)       -- that record of the points {x, y} given; way_add(way, x, y): one more point
--   past_hold(rec, cid, kind) -- the booked group `rec`'s hold of companion `cid` past its bound:
--                        "round" (she goes round its sight) or "fault" (no way round), set when
--                        `kind` is given; kept as long as the group is booked (camp_hold)
--   hold_work(rec, cid, text, until_tick, ended) -- the booked group `rec` marked as holding companion
--                        `cid`'s base work (`text`: whose step, where; nil: no longer) until
--                        `until_tick` -- one mark per companion, the camp holding work while any
--                        mark lasts: camps() reports the first (holds_work), the
--                        clearing orders such a camp first (factorio-ai src/rl/clearing.py);
--                        `ended`: the tick the hold's bound ended, given for a step refused past it
--                        (the first refusal's kept while the mark stands)
--   refusals()        -- the booked groups that refuse a companion's step now, on every surface:
--                        {{id, x, y, text, ended}} of each group's first such mark (hold_work)
--   forget(cid)       -- companion `cid`'s marks and past holds dropped from every group (she is
--                        removed; first_mark drops a mark of one no longer there too)
--   migrate()         -- a record of an older version (one holds_work / holds_until per group)
--                        carried over as its companion's mark (on_configuration_changed)
--   camps(si)         -- the camps on surface si, each {id, x, y, radius, units, names, looks,
--                        holds_work}: `id` the record's own number, kept while the group moves
--                        within its danger (Python keys its holds by it, not by the place)
--   camp_at(si, p)    -- the camp whose danger holds point `p`, the nearest centre of those, or nil
--   camps_near(si, box), camp_among(near, p) -- the same for the camps and camp_at
--   fight(si, at, on) -- the camp `at` names (its `id`, an order's camp; else its place: camp_at)
--                        marked fought or not: a fought one is never judged empty by a look
--   units(surface, at) -- the units standing in that camp's danger now (none with no camp there):
--                        a camp fight tracks them, its progress their deaths
--   cleared(surface, at) -- whether that camp has no unit left in its danger (then dropped)
--   met_on(si, from, camp) -- the unit counts by name and their total of every camp whose ground
--                        (centre and spread) comes within her watch of the leg from `from` to
--                        `camp`'s centre, `camp` among them, each once: what her look will count
--                        on that walk and in that fight -- a camp's order is judged and reckoned
--                        on it (nest_clear.order_camp)
--   id_of(rec)        -- the record's id (given on first ask)
--   names_of(group)   -- the unit counts of `group` by name and the reach its units see her at
--                        before her next look (below)
--   gone(si)          -- the ids of the camps on surface si destroyed lately (cleared, or a look
--                        that saw its whole place empty -- never one the full ring dropped:
--                        its units may still stand there), newest last:
--                        Python frees their ground (factorio-ai src/rl/ground_freed.py, P28)
-- storage.roam_book = {{si, x, y, radius, ends, spread, looks, units, names, sight, pursue,
-- heading = {x, y} or nil, noted (its tick), empty_since, id, holds = {[cid] = {text,
-- until_tick, ended}}, past_holds = {[cid] = kind}}, ...};
-- storage.roam_book_ids = the last id given;
-- storage.roam_book_gone = {{si, id}, ...} the destroyed camps' ids (the newest GONE_KEPT, last)
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")
local knots_of = require("commands.roam_knots")
local roam_look = require("commands.roam_look")
local motion = require("commands.roam_motion")

local M = {}

M.ROAM_PURSUITS = 3 -- pursuit times a fled group's place stays a danger
M.RING = 32 -- groups kept
M.GONE_KEPT = 32 -- destroyed camps' ids kept for Python's read (it reads them every 600 ticks)

local function book()
  storage.roam_book = storage.roam_book or {}
  return storage.roam_book
end

-- The camp `rec` destroyed (no unit of it left where it was seen): its id booked for gone(), when
-- Python was told of it (an id is given when the camps are read).
local function destroyed(rec)
  if not rec.id then
    return
  end
  storage.roam_book_gone = storage.roam_book_gone or {}
  local list = storage.roam_book_gone
  list[#list + 1] = { si = rec.si, id = rec.id }
  while #list > M.GONE_KEPT do
    table.remove(list, 1)
  end
end

local function is_camp(rec)
  return rec.still == true
end

-- Whether the record `rec` is a danger now: a camp until it is seen gone, a roaming group within
-- its life.
local function live(rec)
  return is_camp(rec) or rec.ends >= game.tick
end

local function centre(rec)
  local h = rec.heading
  if not h then
    return rec
  end
  local ticks = math.min(game.tick, rec.ends) - (rec.noted or game.tick)
  return { x = rec.x + h.x * ticks, y = rec.y + h.y * ticks }
end
M.centre = centre

-- The unit counts of `group` by name, and the longest reach at which its units see her before her
-- next look: a unit's sight (vision_distance) plus its run in one look (speed x
-- combat_threat.LOOK_TICKS) -- seen, she is caught (every biter outruns her, and a chase does not
-- end while it gains on her), so her keep-off ends where no unit of it can see her by then.
function M.names_of(group)
  local out, sight = {}, 0
  for _, one in ipairs(group.units) do
    local name = one.entity and one.entity.valid and one.entity.name
    if name then
      out[name] = (out[name] or 0) + 1
      local proto = prototypes.entity[name]
      local run = (proto and proto.speed or 0) * threat.LOOK_TICKS
      sight = math.max(sight, proto and (proto.vision_distance or 0) + run or 0)
    end
  end
  return out, sight
end

-- Whether the record `rec` may be a group noted on surface si: for one seen standing (`still`)
-- any booked group, for one on its way only a roaming record (never a camp: a wave is not the
-- camp it passes).
local function may_be(rec, si, still)
  return rec.si == si and live(rec) and (still or not is_camp(rec))
end

local function point_box(p)
  return { x1 = p.x, y1 = p.y, x2 = p.x, y2 = p.y }
end

function M.groups_near(si, box)
  local near, list = {}, book()
  for i = #list, 1, -1 do -- (the newest first)
    local rec = list[i]
    local at = rec.si == si and live(rec) and centre(rec)
    if at and geometry.box_gap(box, at) <= rec.radius then
      near[#near + 1] = { rec = rec, centre = at }
    end
  end
  return near
end

function M.group_among(near, p)
  for _, group in ipairs(near) do
    if u.distance(group.centre, p) <= group.rec.radius then
      return group.rec
    end
  end
  return nil
end

function M.at(si, p)
  return M.group_among(M.groups_near(si, point_box(p)), p)
end

-- Whether the point (px, py) lies within `reach` of the segment (ax, ay)-(bx, by).
local function near_leg(px, py, ax, ay, bx, by, reach)
  local _, distance2 = geometry.leg_share(px, py, ax, ay, bx, by)
  return distance2 <= reach * reach
end

function M.way_add(way, x, y)
  way.n = way.n + 1
  way.xs[way.n], way.ys[way.n] = x, y
  geometry.widen(way, x, y)
end

function M.way(points)
  local way = { xs = {}, ys = {}, n = 0 }
  for _, p in ipairs(points) do
    M.way_add(way, p.x, p.y)
  end
  return way
end

-- Whether a leg of `way` comes within `reach` of the record `rec` (its centre); each leg tested
-- counted in M.leg_tests.
local function along(at, way, reach)
  local xs, ys = way.xs, way.ys
  if way.n == 1 then
    M.leg_tests = M.leg_tests + 1
    return near_leg(at.x, at.y, xs[1], ys[1], xs[1], ys[1], reach)
  end
  for i = 2, way.n do
    M.leg_tests = M.leg_tests + 1
    if near_leg(at.x, at.y, xs[i - 1], ys[i - 1], xs[i], ys[i], reach) then
      return true
    end
  end
  return false
end

M.leg_tests = 0 -- (the legs tested so far: the cost of the walk checks, read by the tests)

function M.in_sight_along(si, way, margin, except)
  for i = #book(), 1, -1 do
    local rec = book()[i]
    local reach, at = (rec.spread or 0) + (rec.sight or 0) + margin, centre(rec)
    local boxed = at.x >= way.x1 - reach and at.x <= way.x2 + reach and at.y >= way.y1 - reach
      and at.y <= way.y2 + reach
    local skip = type(except) == "function" and except(rec) or rec == except
    if boxed and not skip and rec.si == si and live(rec) and along(at, way, reach) then
      return rec
    end
  end
  return nil
end

function M.past_hold(rec, cid, kind)
  if kind then
    rec.past_holds = rec.past_holds or {}
    rec.past_holds[cid] = kind
  end
  return rec.past_holds and rec.past_holds[cid]
end

function M.hold_work(rec, cid, text, until_tick, ended)
  rec.holds = rec.holds or {}
  local before = rec.holds[cid]
  ended = ended and before and before.ended or ended
  rec.holds[cid] = text and { text = text, until_tick = until_tick, ended = ended } or nil
end

-- The first companion's mark on `rec` that lasts now (hold_work; `refused`: of those that refuse
-- her step), or nil; a mark of a companion no longer there (removed, dead) dropped.
local function first_mark(rec, refused)
  local first
  for cid, mark in pairs(rec.holds or {}) do
    if not (storage.companions and storage.companions[cid]) then
      rec.holds[cid] = nil
    elseif mark.until_tick >= game.tick and (mark.ended or not refused) and (not first or cid < first) then
      first = cid
    end
  end
  return first and rec.holds[first]
end

function M.refusals()
  local out = {}
  for _, rec in ipairs(book()) do
    local mark = live(rec) and first_mark(rec, true)
    if mark then
      out[#out + 1] = { id = M.id_of(rec), x = rec.x, y = rec.y, text = mark.text, ended = mark.ended }
    end
  end
  return out
end

function M.forget(cid)
  for _, rec in ipairs(book()) do
    if rec.holds then
      rec.holds[cid] = nil
    end
    if rec.past_holds then
      rec.past_holds[cid] = nil
    end
  end
end

function M.migrate()
  for _, rec in ipairs(book()) do
    local cid = rec.holds_work and tonumber(rec.holds_work:match("^#(%d+)'s"))
    if cid and (rec.holds_until or 0) >= game.tick then
      rec.holds = rec.holds or {}
      rec.holds[cid] = rec.holds[cid] or { text = rec.holds_work, until_tick = rec.holds_until }
    end
    rec.holds_work, rec.holds_until = nil, nil
  end
end

function M.camps_near(si, box)
  local near = {}
  for _, rec in ipairs(book()) do
    if rec.si == si and is_camp(rec) and live(rec) and geometry.box_gap(box, rec) <= rec.radius then
      near[#near + 1] = rec
    end
  end
  return near
end

function M.camp_among(near, p)
  local best, nearest = nil, math.huge
  for _, rec in ipairs(near) do
    local d = u.distance(rec, p)
    if d <= rec.radius and d < nearest then
      best, nearest = rec, d
    end
  end
  return best
end

function M.camp_at(si, p)
  return M.camp_among(M.camps_near(si, point_box(p)), p)
end

function M.met_on(si, from, camp)
  local names, units = {}, 0
  for _, rec in ipairs(book()) do
    local reach = threat.WATCH + (rec.spread or 0)
    local near = near_leg(rec.x, rec.y, from.x, from.y, camp.x, camp.y, reach)
    if near and rec.si == si and is_camp(rec) and live(rec) then
      for name, n in pairs(rec.names or {}) do
        names[name] = (names[name] or 0) + n
      end
      units = units + (rec.units or 0)
    end
  end
  return names, units
end

-- The camp `at` names on surface si: by its record's id (an order's camp), else the camp whose
-- danger holds the place (camp_at); nil when none stands.
local function camp_of(si, at)
  if not at.id then
    return M.camp_at(si, at)
  end
  for _, rec in ipairs(book()) do
    if rec.id == at.id and rec.si == si and is_camp(rec) and live(rec) then
      return rec
    end
  end
  return nil
end

-- The oldest record that is a danger no more, else the oldest, dropped while the ring is full.
local function trim(list)
  while #list > M.RING do
    local drop = 1
    for i, rec in ipairs(list) do
      if not live(rec) then
        drop = i
        break
      end
    end
    table.remove(list, drop)
  end
end

-- The records the knots `groups` of one look are: of every pair of a knot and a record (may_be)
-- whose danger holds the knot's centre, the nearest first, each knot and each record once --
-- {[knot index] = record}; a knot no record takes is a new group.
local function matched(si, groups, stills)
  local found = {}
  for k, group in ipairs(groups) do
    for _, rec in ipairs(book()) do
      local d = may_be(rec, si, stills[k]) and u.distance(centre(rec), group)
      if d and d <= rec.radius then
        found[#found + 1] = { k = k, rec = rec, d = d }
      end
    end
  end
  table.sort(found, function(a, b)
    return a.d < b.d
  end)
  local of, used = {}, {}
  for _, pair in ipairs(found) do
    if not of[pair.k] and not used[pair.rec] then
      of[pair.k], used[pair.rec] = pair.rec, true
    end
  end
  return of
end

-- One standing group's place booked (M.note) in the record `same` (none: a new one), its place,
-- spread and units the newest; the record.
local function note_one(si, group, still, same)
  local list = book()
  local rec = same or { si = si, looks = 0 }
  rec.x, rec.y, rec.spread = group.x, group.y, group.spread or 0
  rec.looks, rec.empty_since, rec.seen = (rec.looks or 1) + 1, nil, nil
  rec.still = rec.still or (still and true) or nil
  rec.units = #group.units
  rec.names, rec.sight = M.names_of(group)
  local pursue = math.max(group.pursue_ticks or 0, 1)
  rec.pursue = pursue
  rec.heading = not is_camp(rec) and group.heading or nil
  rec.noted = game.tick
  rec.ends = game.tick + (rec.heading and 1 or M.ROAM_PURSUITS) * pursue
  rec.radius = rec.spread + (is_camp(rec) and rec.sight or threat.WATCH)
  if not same then
    list[#list + 1] = rec
  end
  return rec
end

-- The camp of the knots' records `recs` whose knot (of `groups`) reaches the record `old`: its
-- centre within the knot's spread plus its units' sight; or nil.
local function knot_near(old, groups, recs)
  for k, group in ipairs(groups) do
    local rec = recs[k]
    if is_camp(rec) and u.distance(old, group) <= (group.spread or 0) + (rec.sight or 0) then
      return rec
    end
  end
  return nil
end

-- The camps a look from `from` that read every unit within `reach` saw whole (centre and spread
-- within that reach) that none of its knots took and a knot reaches (knot_near): the same units,
-- booked twice -- each dropped into that knot's record (roam_knots.absorb), never booked
-- destroyed; a fought camp is never dropped.
local function drop_stale(si, from, reach, groups, recs)
  local taken, list = {}, book()
  for _, rec in ipairs(recs) do
    taken[rec] = true
  end
  for i = #list, 1, -1 do
    local old = list[i]
    local seen = old.si == si and is_camp(old) and not old.fought and not taken[old]
      and u.distance(old, from) + (old.spread or 0) <= reach
    local into = seen and knot_near(old, groups, recs)
    if into then
      knots_of.absorb(into, old)
      table.remove(list, i)
    end
  end
end

function M.note(si, group, still, from)
  if not (group and group.x and group.units and #group.units > 0) then
    return
  end
  local parts, groups, stills, any = knots_of.knots(group), {}, {}, false
  for k, part in ipairs(parts) do -- (units apart are groups apart: each its own record and danger)
    groups[k] = #parts == 1 and group or threat.group_of(part, 0)
    if type(still) == "function" then
      stills[k], groups[k].heading = still(part)
    else
      stills[k] = still
    end
    any = any or stills[k]
  end
  local of, recs = matched(si, groups, stills), {}
  for k, one in ipairs(groups) do
    recs[k] = note_one(si, one, stills[k], of[k])
  end
  if any and from and group.reach then -- (group.reach: how far her read saw every unit)
    drop_stale(si, from, group.reach, groups, recs)
  end
  trim(book())
end

function M.note_seen(cid, si, group, from)
  M.note(si, group, function(part)
    local still = motion.stood(cid, part)
    return still, not still and motion.heading(cid, part) or nil
  end, from)
end

-- Whether any unit of `units` stood its pursuit time: with none (a wave at her) no knot did.
local function any_stood(cid, units)
  for _, one in ipairs(units) do
    if motion.stood(cid, { one }) then
      return true
    end
  end
  return false
end

function M.note_standing(cid, si, group)
  if not any_stood(cid, group.units) then
    return
  end
  for _, part in ipairs(knots_of.knots(group)) do
    local knot = motion.stood(cid, part) and threat.group_of(part, 0)
    if knot and not M.at(si, knot) then
      M.note(si, knot, true)
    end
  end
end

function M.look(si, p, units)
  local list = book()
  for i = #list, 1, -1 do
    local rec = list[i]
    -- (a camp fought is never judged: it ends with its units, cleared)
    if rec.si == si and is_camp(rec) and not rec.fought and roam_look.seen_empty(rec, p, units) then
      table.remove(list, i)
      destroyed(rec)
    end
  end
end

function M.fight(si, p, on)
  local rec = camp_of(si, p)
  if rec then
    rec.fought = on or nil
  end
end

-- The query of the units standing in the camp `rec`'s danger (a fight's live read where she
-- fights).
local function in_danger(rec)
  return { type = "unit", force = "enemy", position = { x = rec.x, y = rec.y }, radius = rec.radius }
end

function M.units(surface, p)
  local rec = camp_of(surface.index, p)
  return rec and surface.find_entities_filtered(in_danger(rec)) or {}
end

-- Whether the camp on surface `surface` whose danger holds `p` is cleared: no enemy unit stands in
-- its danger any more (a fight's live read where she fights) -- then it is dropped. A camp gone
-- already counts as cleared.
function M.cleared(surface, p)
  local rec = camp_of(surface.index, p)
  if rec and surface.count_entities_filtered(in_danger(rec)) > 0 then
    return false
  end
  local list = book()
  for i = #list, 1, -1 do
    if list[i] == rec then
      table.remove(list, i)
      destroyed(rec)
    end
  end
  return true
end

-- The record's id, given on first ask (a record from before ids existed gets one then too).
function M.id_of(rec)
  if not rec.id then
    storage.roam_book_ids = (storage.roam_book_ids or 0) + 1
    rec.id = storage.roam_book_ids
  end
  return rec.id
end

function M.gone(si)
  local out = {}
  for _, rec in ipairs(storage.roam_book_gone or {}) do
    if rec.si == si then
      out[#out + 1] = rec.id
    end
  end
  return out
end

function M.camps(si)
  local out = {}
  for _, rec in ipairs(book()) do
    if rec.si == si and is_camp(rec) and live(rec) then
      local mark = first_mark(rec, false)
      out[#out + 1] = {
        id = M.id_of(rec),
        x = rec.x,
        y = rec.y,
        radius = rec.radius,
        units = rec.units or 0,
        names = rec.names or {},
        looks = rec.looks,
        holds_work = mark and mark.text,
      }
    end
  end
  return out
end

return M
