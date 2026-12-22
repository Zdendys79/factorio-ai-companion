-- The arc a companion fights a worm on (factorio-ai docs/combat.md 3.5; P28, his words: a worm is
-- fought on the move -- circles and arcs).
--
-- Why: worms stand close in most nests, so the whole circle at her gun's range round one passes
-- through its neighbours' reach; the outermost worm keeps a part of that circle out of every other
-- worm's reach, and she zigzags along that arc; once it is dead the next outermost has one.
-- What:
-- - clear(e, p, others): whether point `p` lies off every worm of `others` by its keep-off
--   (combat_threat.structure_keep) and her turns' sway (one look's run across her line at 45
--   degrees: how far her zigzag strays off the arc);
-- - arc(e, worm, others, off): the longest clear arc `off` tiles round `worm` (its points one
--   look's run apart): {from, span, length, middle} (radians from the +x axis; span 2 pi: the
--   whole circle), or nil when no point of it is clear;
-- - radii(range): the circles she may fight a worm on with a gun of `range`: every whole tile
--   from her stand (the range less her walk's arrival) out to the range itself -- a wider circle
--   reaches farther off the neighbours on the worm's far side;
-- - best(e, worm, others, radii): the arc on the smallest of `radii` (ascending) long enough for
--   her zigzag (`needed`) -- she stays as far inside her gun's range as the neighbours allow, a
--   lone worm's whole circle at her stand; none so long: the widest arc by its angle, or nil (its
--   `off` the radius);
-- - needed(e): the arc her zigzag needs -- one period of her turns along her line;
-- - order(e, worms, radii): the worms in their kill order, each time the one with the longest arc
--   (at any of `radii`) among those still standing, that arc at least `needed`; or nil and the
--   longest arc found short of it ({worm, length, left}: `left` the worms still standing then; no
--   arc at all: length 0).
local u = require("commands.init")
local threat = require("commands.combat_threat")

local M = {}

local SWAY = math.sin(math.rad(45)) -- her turns' leg across her line, per tile run (combat_dodge)

local function at(w)
  return w.position or w
end

local function unit_of(w)
  return w.unit or w.unit_number
end

function M.clear(e, p, others)
  local sway = threat.look_run(e) * SWAY
  for _, other in ipairs(others) do
    if u.distance(p, at(other)) <= threat.structure_keep(other.name) + sway then
      return false
    end
  end
  return true
end

-- The clear points of the circle `off` round `worm` ({bool}, the step angle between them).
local function sampled(e, worm, others, off)
  local centre = at(worm)
  local points = math.max(8, math.ceil(2 * math.pi * off / threat.look_run(e)))
  local step = 2 * math.pi / points
  local clear = {}
  for i = 1, points do
    local angle = (i - 1) * step
    local p = { x = centre.x + off * math.cos(angle), y = centre.y + off * math.sin(angle) }
    clear[i] = M.clear(e, p, others)
  end
  return clear, step
end

function M.arc(e, worm, others, off)
  local clear, step = sampled(e, worm, others, off)
  local points = #clear
  local start = nil
  for i = 1, points do
    start = start or (not clear[i] and i) or nil
  end
  if not start then
    return { from = 0, span = 2 * math.pi, length = 2 * math.pi * off, middle = 0 }
  end
  local best_from, best_count, run_from, count = nil, 0, nil, 0
  for k = 1, points do
    local i = (start + k - 1) % points + 1
    if clear[i] then
      run_from, count = run_from or i, count + 1
      if count > best_count then
        best_from, best_count = run_from, count
      end
    else
      run_from, count = nil, 0
    end
  end
  if not best_from then
    return nil
  end
  local from, span = (best_from - 1) * step, (best_count - 1) * step
  return { from = from, span = span, length = span * off, middle = from + span / 2 }
end

function M.radii(range)
  local out = {}
  for off = range - u.ARRIVE, range do
    out[#out + 1] = off
  end
  return out
end

function M.best(e, worm, others, radii)
  local need, best = M.needed(e), nil
  for _, off in ipairs(radii) do
    local arc = M.arc(e, worm, others, off)
    if arc then
      arc.off = off
      if arc.length >= need then
        return arc
      end
      best = (not best or arc.span > best.span) and arc or best
    end
  end
  return best
end

function M.needed(e)
  return 2 * threat.LOOK_TICKS * threat.run_speed(e) * math.cos(math.rad(45))
end

-- The worms of `left` but the `i`-th.
local function without(left, i)
  local others = {}
  for k, w in ipairs(left) do
    others[#others + 1] = k ~= i and w or nil
  end
  return others
end

-- The one of `left` with the longest arc of best (the lower unit on a tie), its index and its
-- length.
local function outermost(e, left, radii)
  local best, best_length = nil, -1
  for i, w in ipairs(left) do
    local arc = M.best(e, w, without(left, i), radii)
    local length = arc and arc.length or 0
    local better = length > best_length
      or (length == best_length and unit_of(w) < unit_of(left[best]))
    if better then
      best, best_length = i, length
    end
  end
  return best, best_length
end

function M.order(e, worms, radii)
  local left, out, need = {}, {}, M.needed(e)
  for i, w in ipairs(worms) do
    left[i] = w
  end
  while #left > 0 do
    local i, length = outermost(e, left, radii)
    if length < need then
      return nil, { worm = left[i], length = length, left = #left }
    end
    out[#out + 1] = left[i]
    table.remove(left, i)
  end
  return out
end

return M
