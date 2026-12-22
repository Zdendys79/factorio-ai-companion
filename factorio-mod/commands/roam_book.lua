-- The roaming groups a companion fled from (factorio-ai docs/combat.md 3.7; P28: a danger seen on
-- the way is known ground's danger for a while, P4: no step walks her back into it). A group of
-- units does not stay where it was seen: its place is a danger for its units' pursuit time
-- (the prototypes' min_pursue_time, the longest of the group) times ROAM_PURSUITS, round its
-- centre by its spread plus her watch (combat_threat.WATCH: out of its sight). A group fled from
-- again within a booked place's danger is the same group still there: its looks counted, its place
-- and units the newest; seen there CAMP_LOOKS times it is a camp -- a danger round its centre by
-- its spread plus its units' sight (the prototypes' vision_distance, the longest), for
-- CAMP_PURSUITS pursuit times from the last flight from it (that sight widened by its units' run
-- in one of her looks: names_of), cleared by the companions together
-- (commands/nest_clear.lua, a camp's order). A camp's danger is judged by every look whose watch
-- holds the whole of it: seen with no unit in it for EMPTY_PURSUITS of its units' pursuit times,
-- it is gone; a unit seen there renews it. A camp fought (fight) is never judged so: it ends when
-- no unit is left in its danger (cleared).
--   note(si, group, still) -- the group's place booked (a group with units; the newest RING kept,
--                        a danger no more dropped first); `still`: a camp at once (it did not come
--                        on in its pursuit time: combat_engage_rule.stays)
--   at(si, p)         -- the booked group whose danger holds point `p` on surface si now, or nil
--   look(si, p, units) -- a look from `p` that sees the enemy units `units` (threat entries) in
--                        her watch: each camp whose whole place it sees counted empty or not
--   in_sight_along(si, way, margin, except) -- the booked group (but `except`) whose units' sight,
--                        widened by `margin` tiles, a leg of `way` enters at any point, or nil: a
--                        walk, a work area. `way` = {xs, ys, n, x1, y1, x2, y2}: its n points and
--                        their bounding box (a group off the box by more than its sight is skipped)
--   past_hold(rec, cid, kind) -- the booked group `rec`'s hold of companion `cid` past its bound:
--                        "round" (she goes round its sight) or "fault" (no way round), set when
--                        `kind` is given; kept as long as the group is booked (camp_hold)
--   hold_work(rec, cid, text, until_tick) -- the booked group `rec` marked as holding companion
--                        `cid`'s base work (`text`: whose step, where; nil: no longer) until
--                        `until_tick` -- one mark per companion, the camp holding work while any
--                        mark lasts: camps() reports the first (holds_work), the
--                        clearing orders such a camp first (factorio-ai src/rl/clearing.py)
--   forget(cid)       -- companion `cid`'s marks and past holds dropped from every group (she is
--                        removed; work_held drops a mark of one no longer there too)
--   migrate()         -- a record of an older version (one holds_work / holds_until per group)
--                        carried over as its companion's mark (on_configuration_changed)
--   fled_on_sight(si, group) -- whether a group she cannot kill is fled from at first sight: any
--                        group with units, but a booked camp only once a unit of it stands in her
--                        SIGHT (idling farther it is a place to avoid, never a flight)
--   camps(si)         -- the camps on surface si, each {id, x, y, radius, units, names, looks,
--                        holds_work}: `id`
--                        the record's own number, kept while the group moves within its danger
--                        (Python keys its holds by it, not by the place)
--   camp_at(si, p)    -- the camp whose danger holds point `p`, or nil
--   fight(si, p, on)  -- that camp marked fought or not
--   units(surface, p) -- the units standing in that camp's danger now (none with no camp there):
--                        a camp fight tracks them, its progress their deaths
--   cleared(surface, p) -- whether that camp has no unit left in its danger (then dropped)
--   gone(si)          -- the ids of the camps on surface si destroyed lately (cleared, or a look
--                        that saw its whole place empty -- never one whose time ran out or that
--                        the full ring dropped: its units may still stand there), newest last:
--                        Python frees their ground (factorio-ai src/rl/ground_freed.py, P28)
-- storage.roam_book = {{si, x, y, radius, ends, spread, looks, units, names, sight, pursue,
-- empty_since, id, holds = {[cid] = {text, until_tick}}, past_holds = {[cid] = kind}}, ...};
-- storage.roam_book_ids = the last id given;
-- storage.roam_book_gone = {{si, id}, ...} the destroyed camps' ids (the newest GONE_KEPT)
-- (newest last)
local u = require("commands.init")
local threat = require("commands.combat_threat")

local M = {}

M.ROAM_PURSUITS = 3 -- pursuit times a fled group's place stays a danger
M.CAMP_PURSUITS = 30 -- pursuit times a camp stays a danger after the last flight from it
M.RING = 32 -- groups kept
M.CAMP_LOOKS = 2 -- flights from one place that make its group a camp
M.EMPTY_PURSUITS = 1 -- pursuit times a camp's place is seen empty before it is gone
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
  return (rec.looks or 1) >= M.CAMP_LOOKS
end

-- Whether the record `rec` is a danger now (within its life).
local function live(rec)
  return rec.ends >= game.tick
end

-- The unit counts of `group` by name, and the longest reach at which its units see her before her
-- next look: a unit's sight (vision_distance) plus its run in one look (speed x
-- combat_threat.LOOK_TICKS) -- seen, she is caught (every biter outruns her, and a chase does not
-- end while it gains on her), so her keep-off ends where no unit of it can see her by then.
local function names_of(group)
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

function M.at(si, p)
  for i = #book(), 1, -1 do
    local rec = book()[i]
    if rec.si == si and live(rec) and u.distance(rec, p) <= rec.radius then
      return rec
    end
  end
  return nil
end

-- Whether the point (px, py) lies within `reach` of the segment (ax, ay)-(bx, by) (squared
-- distances: no table, no root).
local function near_leg(px, py, ax, ay, bx, by, reach)
  local dx, dy = bx - ax, by - ay
  local length2 = dx * dx + dy * dy
  local t = length2 > 0 and ((px - ax) * dx + (py - ay) * dy) / length2 or 0
  t = t < 0 and 0 or (t > 1 and 1 or t)
  local ox, oy = ax + dx * t - px, ay + dy * t - py
  return ox * ox + oy * oy <= reach * reach
end

-- Whether a leg of `way` comes within `reach` of the record `rec` (its centre); each leg tested
-- counted in M.leg_tests.
local function along(rec, way, reach)
  local xs, ys = way.xs, way.ys
  if way.n == 1 then
    M.leg_tests = M.leg_tests + 1
    return near_leg(rec.x, rec.y, xs[1], ys[1], xs[1], ys[1], reach)
  end
  for i = 2, way.n do
    M.leg_tests = M.leg_tests + 1
    if near_leg(rec.x, rec.y, xs[i - 1], ys[i - 1], xs[i], ys[i], reach) then
      return true
    end
  end
  return false
end

M.leg_tests = 0 -- (the legs tested so far: the cost of the walk checks, read by the tests)

function M.in_sight_along(si, way, margin, except)
  for i = #book(), 1, -1 do
    local rec = book()[i]
    local reach = (rec.spread or 0) + (rec.sight or 0) + margin
    local boxed = rec.x >= way.x1 - reach and rec.x <= way.x2 + reach and rec.y >= way.y1 - reach
      and rec.y <= way.y2 + reach
    if boxed and rec ~= except and rec.si == si and live(rec) and along(rec, way, reach) then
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

function M.hold_work(rec, cid, text, until_tick)
  rec.holds = rec.holds or {}
  rec.holds[cid] = text and { text = text, until_tick = until_tick } or nil
end

-- The text of the first companion's mark on `rec` that lasts now (hold_work), or nil; a mark of a
-- companion no longer there (removed, dead) dropped.
local function work_held(rec)
  local first
  for cid, mark in pairs(rec.holds or {}) do
    if not (storage.companions and storage.companions[cid]) then
      rec.holds[cid] = nil
    elseif mark.until_tick >= game.tick and (not first or cid < first) then
      first = cid
    end
  end
  return first and rec.holds[first].text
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

function M.fled_on_sight(si, group)
  if #group.units == 0 then
    return false
  end
  return threat.sighted(group) or M.camp_at(si, group) == nil
end

function M.camp_at(si, p)
  for _, rec in ipairs(book()) do
    if rec.si == si and is_camp(rec) and live(rec) and u.distance(rec, p) <= rec.radius then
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

function M.note(si, group, still)
  if not (group and group.x and group.units and #group.units > 0) then
    return
  end
  local list = book()
  local same = M.at(si, group)
  local rec = same or { si = si, looks = 0 }
  rec.x, rec.y, rec.spread = group.x, group.y, group.spread or 0
  rec.looks, rec.empty_since = (rec.looks or 1) + 1, nil
  rec.looks = still and math.max(rec.looks, M.CAMP_LOOKS) or rec.looks
  rec.units = #group.units
  rec.names, rec.sight = names_of(group)
  local pursue = math.max(group.pursue_ticks or 0, 1)
  rec.pursue = pursue
  if is_camp(rec) then
    rec.radius = rec.spread + rec.sight
    rec.ends = game.tick + M.CAMP_PURSUITS * pursue
  else
    rec.radius = rec.spread + threat.WATCH
    rec.ends = game.tick + M.ROAM_PURSUITS * pursue
  end
  if not same then
    list[#list + 1] = rec
  end
  trim(list)
end

-- Whether one of `units` (threat entries) stands in the camp `rec`'s danger (its spread plus its
-- units' sight round its centre: the radius it was noted with -- a unit idling off the centre is
-- still the camp's).
local function occupied(rec, units)
  for _, one in ipairs(units) do
    local e = one.entity
    if e and e.valid and u.distance(e.position, rec) <= rec.radius then
      return true
    end
  end
  return false
end

function M.look(si, p, units)
  local list = book()
  for i = #list, 1, -1 do
    local rec = list[i]
    -- (only a look whose watch holds the whole danger judges it; a camp fought is never judged:
    -- it ends with its units, cleared)
    local whole = u.distance(rec, p) + rec.radius <= threat.WATCH
    if rec.si == si and is_camp(rec) and whole and not rec.fought then
      if occupied(rec, units) then
        rec.empty_since = nil
      else
        rec.empty_since = rec.empty_since or game.tick
        if game.tick - rec.empty_since >= M.EMPTY_PURSUITS * (rec.pursue or 1) then
          table.remove(list, i)
          destroyed(rec)
        end
      end
    end
  end
end

-- The camp on surface si whose danger holds `p`, marked fought (`on`) or not: a fought camp is
-- never judged empty by a look.
function M.fight(si, p, on)
  local rec = M.camp_at(si, p)
  if rec then
    rec.fought = on or nil
  end
end

-- The query of the units standing in the camp `rec`'s danger (a fight's live read where she
-- fights).
local function in_danger(rec)
  return { type = "unit", force = "enemy", position = { x = rec.x, y = rec.y }, radius = rec.radius }
end

local function units_in(surface, rec)
  return surface.count_entities_filtered(in_danger(rec))
end

function M.units(surface, p)
  local rec = M.camp_at(surface.index, p)
  return rec and surface.find_entities_filtered(in_danger(rec)) or {}
end

-- Whether the camp on surface `surface` whose danger holds `p` is cleared: no enemy unit stands in
-- its danger any more (a fight's live read where she fights) -- then it is dropped. A camp gone
-- already counts as cleared.
function M.cleared(surface, p)
  local list = book()
  for i, rec in ipairs(list) do
    if rec.si == surface.index and is_camp(rec) and live(rec) and u.distance(rec, p) <= rec.radius then
      if units_in(surface, rec) > 0 then
        return false
      end
      table.remove(list, i)
      destroyed(rec)
      return true
    end
  end
  return true
end

-- The record's id, given on first ask (a record from before ids existed gets one then too).
local function id_of(rec)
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
      out[#out + 1] = {
        id = id_of(rec),
        x = rec.x,
        y = rec.y,
        radius = rec.radius,
        units = rec.units or 0,
        names = rec.names or {},
        looks = rec.looks,
        holds_work = work_held(rec),
      }
    end
  end
  return out
end

return M
