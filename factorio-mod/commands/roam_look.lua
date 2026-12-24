-- Where the units of a booked group may still stand, and whether its ground was seen empty
-- (commands/roam_book.lua: a group stays a danger until a look sees it gone, one on its way or fled from
-- at most its life; factorio-ai docs/combat.md 3.7).
--
-- Why: no one look need see a camp's whole ground, and a camp judged by a part of it alone would be
-- dropped while its units stand beside. But ground her look saw empty since the booking holds none of
-- them: it is free at once, so that she can come nearer and see the rest, however wide the camp is.
-- What: a camp's ground is the circle of its spread round its centre, in square cells of CELL tiles;
-- `rec.left` = {{x, y}...}, the middles of the cells not seen empty yet (nil: none was) --
-- - gap(rec, at, ax, ay, bx, by): how far the leg a -> b keeps from the ground of the group `rec`, at `at`
--   now, its units may stand on: its circle, and of that only the cells left (negative inside it);
-- - seen_empty(rec, p, units): the camp record `rec` judged by a look from `p` that sees the enemy units
--   `units` (threat entries): each cell whole within her watch is seen, every one by a look that holds
--   the whole circle; true by a look that sees the last of them EMPTY_PURSUITS of its units' pursuit
--   times after the first (rec.empty_since). A unit seen in its danger: that look frees nothing, and
--   the time begins afresh -- what was seen empty stays free until the units are booked anew
--   (roam_book.note), where they stand then;
-- - sees_more(rec, p, off): whether a look from any point within `off` tiles of `p` sees a cell left;
-- - waits(rec): whether every cell was seen empty and only that time is not over: no look tells more;
-- - whole_circle(rec, at, p): whether a look from `p` holds the whole circle of the group `rec` at `at`;
-- - moved_on(rec, at, p, units): the same of a group that is no camp, believed at `at` now: one look
--   that sees its whole place and no unit in its danger is enough -- it is not where it was thought.
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")

local M = {}

M.CELL = 8 -- tiles: small beside her watch, so a look from outside a camp's sight sees whole ones
M.EMPTY_PURSUITS = 1 -- pursuit times a camp's place is seen empty before it is gone
local ROUND = M.CELL / math.sqrt(2) -- the circle round a cell's middle that holds the cell

-- Whether the circle of the group `rec` at `at` lies whole within her watch from `p`.
function M.whole_circle(rec, at, p)
  return u.distance(at, p) + (rec.spread or 0) <= threat.WATCH
end

-- The middles of the cells of the camp `rec`'s whole ground.
local function ground(rec)
  local out, r = {}, rec.spread or 0
  for cx = math.floor((rec.x - r) / M.CELL), math.floor((rec.x + r) / M.CELL) do
    for cy = math.floor((rec.y - r) / M.CELL), math.floor((rec.y + r) / M.CELL) do
      local cell = { x1 = cx * M.CELL, y1 = cy * M.CELL, x2 = (cx + 1) * M.CELL, y2 = (cy + 1) * M.CELL }
      if geometry.box_gap(cell, rec) <= r then
        out[#out + 1] = geometry.box_middle(cell)
      end
    end
  end
  return out
end

-- Whether a look from any point within `off` tiles of `p` sees the cell round `middle` whole.
local function sees_cell(middle, p, off)
  return u.distance(middle, p) + ROUND + off <= threat.WATCH
end

function M.gap(rec, at, ax, ay, bx, by)
  local function off(p)
    local _, distance2 = geometry.leg_share(p.x, p.y, ax, ay, bx, by)
    return math.sqrt(distance2)
  end
  local circle, nearest = off(at) - (rec.spread or 0), math.huge
  if not rec.left then
    return circle
  end
  for _, middle in ipairs(rec.left) do
    nearest = math.min(nearest, off(middle) - ROUND)
  end
  return math.max(circle, nearest)
end

-- Whether one of `units` (threat entries) stands in the danger of the group `rec` at `at`: its own,
-- drifted off its ground or not.
local function occupied(rec, at, units)
  local sight = rec.radius - (rec.spread or 0)
  for _, one in ipairs(units) do
    local e = one.entity
    local p = e and e.valid and e.position
    if p and M.gap(rec, at, p.x, p.y, p.x, p.y) <= sight then
      return true
    end
  end
  return false
end

function M.moved_on(rec, at, p, units)
  return M.whole_circle(rec, at, p) and not occupied(rec, at, units)
end

-- Whether the camp `rec`, seen empty first at rec.empty_since, has been so for its time.
local function empty_long(rec)
  return game.tick - rec.empty_since >= M.EMPTY_PURSUITS * (rec.pursue or 1)
end

function M.waits(rec)
  return rec.all_seen == true and not empty_long(rec)
end

function M.sees_more(rec, p, off)
  for _, middle in ipairs(rec.left or ground(rec)) do
    if sees_cell(middle, p, off) then
      return true
    end
  end
  return false
end

-- The cells of `rec`'s ground still not seen after a look from `p`, and whether it saw any.
local function rest_after(rec, p)
  local rest, before = {}, rec.left or ground(rec)
  if M.whole_circle(rec, rec, p) then
    return rest, true
  end
  for _, middle in ipairs(before) do
    if not sees_cell(middle, p, 0) then
      rest[#rest + 1] = middle
    end
  end
  return rest, #rest < #before
end

function M.seen_empty(rec, p, units)
  if u.distance(rec, p) - (rec.spread or 0) > threat.WATCH then
    return false
  end
  local rest, any = rest_after(rec, p)
  if not any then
    return false
  end
  if occupied(rec, rec, units) then
    rec.empty_since, rec.all_seen = nil, nil
    return false
  end
  rec.empty_since = rec.empty_since or game.tick
  if #rest > 0 then
    rec.left = rest
    return false
  end
  rec.all_seen = true -- (the last ones stay left: seen again once their time is over, the camp is gone)
  return empty_long(rec)
end

return M
