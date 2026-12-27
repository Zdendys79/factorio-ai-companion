-- The roaming groups seen (factorio-ai docs/combat.md 3.7; P28: a danger seen on the way is known
-- ground's danger for a while, P4: no step walks her back into it). A group's place is a danger for
-- its units' pursuit time times ROAM_PURSUITS, or until a look sees that ground empty, round its
-- centre by its spread plus her watch; one on its way (`heading`) is carried on along it for one
-- pursuit time. One seen standing (`still`) is a camp: a danger round its centre by its spread plus
-- its units' sight until its whole ground was seen empty; what of it was, is a danger no more
-- (commands/roam_look.lua). A wave and a camp are two records. What a group holds of her work:
-- commands/roam_marks.lua.
--   note(si, group, still, from) -- the group's place booked (a group with units; the newest RING kept, a
--                        danger no more dropped first); `still`: a camp from now on (it did not come on in
--                        its pursuit time), or a function of a knot's units giving that and its heading;
--                        units that stand together (roam_knots.knots) are a group, each booked by itself,
--                        so no scattered set makes one danger: it is the record whose danger holds its
--                        centre, a camp first, then the nearest, each knot and record once; `from`: the
--                        look's place, `group.reach` how far it read every unit -- a camp it saw whole that
--                        no knot took but a knot reaches is the same units booked twice (drop_stale)
--   note_seen(cid, si, group, from) -- the group of companion `cid`'s look that is no threat to her
--                        (or no pursuer past her wait) booked, each knot by the one test of
--                        whether it came on (commands/roam_motion.lua): a camp, else a group on
--                        its way with its heading
--   note_standing(cid, si, group) -- of the units of her look that are a threat to her only the knots that
--                        did not come on booked, as camps, where no danger is booked yet
--   at(si, p)         -- the booked group whose danger holds point `p` on surface si now, or nil
--   groups_near(si, box), group_among(near, p) -- the booked groups whose danger may hold a point of the box
--                        {x1, y1, x2, y2} now, in at's order; at's answer for a point of that box from them
--   centre(rec)       -- where the record's group is now: a group on its way (heading: its run per
--                        tick) carried on from where it was noted, one pursuit time; any other
--                        where it was seen
--   look(si, p, units, cid) -- companion `cid`'s look from `p` that sees the enemy units `units` (threat
--                        entries) in her watch: each group whose ground it sees left is gone, and
--                        the units in a camp's danger are its members (commands/roam_members.lua)
--   in_sight_along(si, way, margin, except) -- the booked group (but `except`, a record or a test of one)
--                        whose units' sight, widened by `margin` tiles, a leg of `way` enters at any point,
--                        or nil: a walk, a work area. `way` = {xs, ys, n, x1, y1, x2, y2}: its n points and
--                        their bounding box
--   way(points)       -- that record of the points {x, y} given; way_add(way, x, y): one more point
--   marked()          -- the booked groups that hold or refused base work, on every surface:
--                        {{rec, marks}...} (roam_marks.of)
--   camps(si)         -- the camps on surface si, each {id, x, y, gap, radius, units, names, looks,
--                        holds_work}: gap: cleared_tally.gap; holds_work: the first step it holds, else one
--                        it refused (roam_marks.of)
--   camp_at(si, p)    -- the camp whose danger holds point `p`, the nearest centre of those, or nil
--                        (camps_near(si, box), camp_among(near, p): as at's groups_near, group_among)
--   fight(si, at, on) -- the camp `at` names (its `id`, an order's camp; else its place: camp_at)
--                        marked fought or not (a fought one is never judged empty by a look)
--   units(surface, at) -- the units standing in that camp's danger now
--   cleared(surface, at) -- whether that camp has no unit left: none in its danger, and none it books
--                        lives elsewhere (then dropped); one that ran off is its own until the looks of
--                        those who fight there find it gone for its pursuit time (roam_members.look)
--   last_place(surface, at) -- with no unit in that camp's danger, where one it books was last seen, or nil
--   camp_with(unit)   -- the id of the camp that books the unit `unit`, or nil
--   joined(id, group) -- the units of `group` that stand in the danger of the camp of that id are its
--                        members: what a companion fled from there (nest_clear.fled)
--   on_ways(at, froms, to) -- whether the ground of a group at `at` ({x, y, spread}) comes within a watch
--                        of the place `to` ({x, y, spread}) or of a way there from one of `froms`
--   met_by(si, froms, to, seen) -- the unit counts by name and their total, each living unit once, of every
--                        camp and every group on its way so near (on_ways) and of the entities `seen` (nil:
--                        none): whom those who go there meet, whichever record holds them;
--                        met_on(si, from, to): whom one who goes there meets
--   id_of(rec)        -- the record's id (given on first ask)
--   camp_of(id)       -- the booked camp of that id, a row of `camps`, or nil: none, or no camp
--   members_of(id)    -- the living units that camp books ({[unit number] = roam_members' record: name, x, y:
--                        where it was last seen, away}); empty: no such camp
--   gone(si)          -- the ids of the camps on surface si destroyed lately (cleared, or a look
--                        that saw its whole place empty -- never one the full ring dropped: its
--                        units may still stand there), newest last (factorio-ai src/rl/nests_gone.py)
-- storage.roam_book = {{si, x, y, radius, ends, spread, looks, units, names, members, past, sight, pursue,
-- heading = {x, y} or nil, noted (its tick), id, empty_since, left, all_seen (roam_look), holds,
-- refused, past_holds (roam_marks)}, ...}; storage.roam_book_ids = the last id given;
-- storage.roam_book_gone = {{si, id}, ...} the destroyed camps' ids (the newest GONE_KEPT, last)
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")
local knots_of = require("commands.roam_knots")
local members = require("commands.roam_members")
local roam_look = require("commands.roam_look")
local marks = require("commands.roam_marks")
local motion = require("commands.roam_motion")
local cleared_tally = require("commands.cleared_tally")

local M = {}

M.ROAM_PURSUITS = 3 -- pursuit times a fled group's place stays a danger
M.RING = 32 -- groups kept
M.GONE_KEPT = 32 -- destroyed camps' ids kept for Python's read (it reads them every 600 ticks)

local function book()
  storage.roam_book = storage.roam_book or {}
  return storage.roam_book
end

-- The camp `rec` destroyed (no unit of it left where it was seen): its id booked for gone(), when
-- Python was told of it (an id is given when the camps are read), and its end tallied.
local function destroyed(rec)
  cleared_tally.camp_ended(rec.si, members.most_died(rec))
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

-- The records of the book that `gone`(record) names out of it, destroyed.
local function strike(gone)
  local list = book()
  for i = #list, 1, -1 do
    if gone(list[i]) then
      destroyed(table.remove(list, i))
    end
  end
end

local function is_camp(rec)
  return rec.still == true
end

-- Whether the record `rec` is a camp with none of its units left, whatever became of them: kept, it would
-- bar the base's ground with nobody there to fight. A fought one ends with its order (cleared).
local function deserted(rec)
  return is_camp(rec) and not rec.fought and members.none_left(rec)
end

-- Whether the record `rec` is a danger now: a camp until it is seen gone, a roaming group within
-- its life.
local function live(rec)
  return is_camp(rec) or rec.ends >= game.tick
end

local function centre(rec)
  local h, ticks = rec.heading, math.min(game.tick - (rec.noted or game.tick), rec.pursue or 0)
  if not h then
    return rec
  end
  return { x = rec.x + h.x * ticks, y = rec.y + h.y * ticks }
end
M.centre = centre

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

-- Whether the danger of the record `rec`, `d` tiles off its centre `at`, holds point `p` (of a camp: round
-- the ground of it not seen empty yet).
local function holds(rec, at, p, d)
  return d <= rec.radius
    and (rec.left == nil or roam_look.gap(rec, at, p.x, p.y, p.x, p.y) <= rec.radius - (rec.spread or 0))
end

function M.group_among(near, p)
  for _, group in ipairs(near) do
    if holds(group.rec, group.centre, p, u.distance(group.centre, p)) then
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

-- Whether the leg (ax, ay)-(bx, by) comes within `reach` of the ground of the record `rec`, at `at` now
-- (of a camp: of what of it was not seen empty yet); counted in M.leg_tests.
local function leg_near(rec, at, reach, ax, ay, bx, by)
  M.leg_tests = M.leg_tests + 1
  return near_leg(at.x, at.y, ax, ay, bx, by, reach + (rec.spread or 0))
    and (rec.left == nil or roam_look.gap(rec, at, ax, ay, bx, by) <= reach)
end

-- Whether a leg of `way` comes within `reach` of the ground of the record `rec` (leg_near).
local function along(rec, at, way, reach)
  local xs, ys = way.xs, way.ys
  if way.n == 1 then
    return leg_near(rec, at, reach, xs[1], ys[1], xs[1], ys[1])
  end
  for i = 2, way.n do
    if leg_near(rec, at, reach, xs[i - 1], ys[i - 1], xs[i], ys[i]) then
      return true
    end
  end
  return false
end

-- Whether the record `rec` is `except`, a record or a test of one.
local function passed(rec, except)
  return type(except) == "function" and except(rec) or rec == except
end

M.leg_tests = 0 -- (the legs tested so far: the cost of the walk checks, read by the tests)

function M.in_sight_along(si, way, margin, except)
  for i = #book(), 1, -1 do
    local rec = book()[i]
    local sight, at = (rec.sight or 0) + margin, centre(rec)
    local reach = (rec.spread or 0) + sight
    local boxed = rec.si == si and at.x >= way.x1 - reach and at.x <= way.x2 + reach
      and at.y >= way.y1 - reach and at.y <= way.y2 + reach
    if boxed and live(rec) and not passed(rec, except) and along(rec, at, way, sight) then
      return rec
    end
  end
  return nil
end

function M.marked()
  local out = {}
  for _, rec in ipairs(book()) do
    local held = marks.of(rec)
    if #held > 0 and live(rec) then
      out[#out + 1] = { rec = rec, marks = held }
    end
  end
  return out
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
    if d < nearest and holds(rec, rec, p, d) then
      best, nearest = rec, d
    end
  end
  return best
end

function M.camp_at(si, p)
  return M.camp_among(M.camps_near(si, point_box(p)), p)
end

function M.on_ways(at, froms, to)
  local reach = threat.WATCH + (at.spread or 0)
  for _, from in ipairs(froms) do
    if near_leg(at.x, at.y, from.x, from.y, to.x, to.y, reach) then
      return true
    end
  end
  return u.distance(at, to) <= reach + (to.spread or 0)
end

function M.met_by(si, froms, to, seen)
  local met = {}
  for _, rec in ipairs(book()) do
    local at = centre(rec)
    if rec.si == si and live(rec) and M.on_ways({ x = at.x, y = at.y, spread = rec.spread }, froms, to) then
      met[#met + 1] = rec
    end
  end
  return members.met(met, seen)
end

function M.met_on(si, from, to)
  return M.met_by(si, { from }, to)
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
-- whose danger holds the knot's centre, a camp before a group on its way, then the nearest first, each
-- knot and each record once --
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
    if is_camp(a.rec) ~= is_camp(b.rec) then
      return is_camp(a.rec) -- (its crowd stays one record)
    end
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
  rec.looks, rec.empty_since, rec.left, rec.all_seen = (rec.looks or 1) + 1, nil, nil, nil
  rec.still = rec.still or (still and true) or nil
  rec.sight = select(2, members.names_of(group))
  members.book(rec, group.units, list)
  local pursue = math.max(group.pursue_ticks or 0, 1)
  rec.pursue = pursue
  rec.heading = not is_camp(rec) and group.heading or nil
  rec.noted = game.tick
  rec.ends = game.tick + M.ROAM_PURSUITS * pursue -- (longer than her rest after a flight from it)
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

-- Companion `cid`'s look from `p` that sees `units` told to the camps (commands/roam_members.lua): each unit
-- in their dangers to the camp it belongs to (camp_among); a deserted one is gone.
local function tell_camps(cid, si, p, units)
  local watch = threat.WATCH
  local near = M.camps_near(si, { x1 = p.x - watch, y1 = p.y - watch, x2 = p.x + watch, y2 = p.y + watch })
  local there, seen = {}, {}
  for _, one in ipairs(#near > 0 and units or {}) do
    seen[one.entity.unit_number] = one.entity
    local rec = M.camp_among(near, one.entity.position)
    if rec then
      there[rec] = there[rec] or {}
      table.insert(there[rec], one)
    end
  end
  for _, rec in ipairs(near) do
    members.look(cid, rec, there[rec] or {}, p, seen)
  end
  strike(deserted)
end

function M.look(si, p, units, cid)
  local list = book()
  for i = #list, 1, -1 do
    local rec = list[i]
    if rec.si == si and is_camp(rec) then
      -- (a camp fought is never judged: it ends with its units, cleared)
      if not rec.fought and roam_look.seen_empty(rec, p, units) then
        table.remove(list, i)
        destroyed(rec)
      end
    elseif rec.si == si and roam_look.moved_on(rec, centre(rec), p, units) then
      table.remove(list, i)
    end
  end
  tell_camps(cid, si, p, units)
end

function M.joined(id, group)
  for _, rec in ipairs(book()) do
    if rec.id == id and is_camp(rec) then
      local there = {}
      for _, one in ipairs(group.units) do
        local p = one.entity.position
        there[#there + 1] = holds(rec, rec, p, u.distance(rec, p)) and one or nil
      end
      members.book(rec, there, book())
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

function M.last_place(surface, p)
  local rec = camp_of(surface.index, p)
  local none_there = rec and surface.count_entities_filtered(in_danger(rec)) == 0
  return none_there and members.last_place(rec) or nil
end

-- Whether the camp on surface `surface` whose danger holds `p` is cleared (module header; its danger: a
-- fight's live read where she fights). A camp gone already counts as cleared.
function M.cleared(surface, p)
  local rec = camp_of(surface.index, p)
  if rec and (members.any_lives(rec) or surface.count_entities_filtered(in_danger(rec)) > 0) then
    return false
  end
  strike(function(one)
    return one == rec
  end)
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

function M.camp_with(unit)
  for _, rec in ipairs(book()) do
    if is_camp(rec) and rec.members and rec.members[unit.unit_number] then
      return M.id_of(rec)
    end
  end
  return nil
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

-- The booked camp `rec` as `camps` and `camp_of` tell it.
local function row_of(rec)
  local first = marks.of(rec)[1]
  members.tally(rec)
  return { id = M.id_of(rec), x = rec.x, y = rec.y, gap = cleared_tally.gap(rec, rec.spread),
    radius = rec.radius, units = rec.units or 0, names = rec.names or {}, looks = rec.looks,
    holds_work = first and first.text }
end

function M.camps(si)
  local out = {}
  for _, rec in ipairs(book()) do
    if rec.si == si and is_camp(rec) and live(rec) then
      out[#out + 1] = row_of(rec)
    end
  end
  return out
end

function M.members_of(id)
  local out = {}
  for _, rec in ipairs(book()) do
    if rec.id == id and is_camp(rec) then
      for number, one in pairs(rec.members or {}) do
        out[number] = one.entity.valid and one or nil
      end
    end
  end
  return out
end

function M.camp_of(id)
  for _, rec in ipairs(book()) do
    if rec.id == id and is_camp(rec) and live(rec) then
      return row_of(rec)
    end
  end
  return nil
end

return M
