-- What the worms' spit costs a companion who fights them on the move (factorio-ai docs/combat.md 3.5, 7.6;
-- P28: a worm is fought on the move or by grenades and a timely retreat, never in its acid) -- the one
-- reckoning of it: the judge of the techniques (nest_technique), her look in the fight (nest_fight) and the
-- order's reads (nest_clear_reads, by the plan's fires) ask it, so none refuses or flees what the other took.
--
-- Why: a worm's rate, its hit and its acid come from the prototypes (combat_numbers), but which share of
-- its spits lands on her and how long she then stands in their puddle hang on her turns, her shots and the
-- slow of the acid together: no prototype tells it, so it is measured in the combat arena.
-- What (`row`: the worm kind's numbers against her, combat_numbers):
-- - at_stand(row): the damage a second it does to her while she circles it or a neighbour and shoots: slowed
--   by her gun and the acid, she is long in a puddle;
-- - on_the_run(row): the same while she runs in its range by turns with no shot (her way in and out, a
--   throw);
-- - way_out(rows): the health her way out of the range of the worms `rows` may cost, no matter how deep she
--   stands: a spit of the hardest one before her next look sees it, then one of each on her way, of the
--   OUT_OF_MOST that hit hardest where more reach her: she is out before all of them have spat at her;
-- - leaves_at(e, rows): the health below which her body `e` goes out of their range: her reserve, or their
--   way_out where that is more;
-- - throw(e, nums, worm, worms, grenade): what one throw of `grenade` (combat_tools.grenade) at `worm` takes
--   of her body `e` with the `nums` of her gun and armour, from the edge of its range less her walk's
--   arrival: {out = the seconds of her way between the worm's range and there, inside = those she is in its
--   range for until it is thrown, fire = the damage a second those of `worms` ({name, x, y}, `worm` among
--   them) that reach her there do to her, needs = the health she goes in with at least: thrown, she has what
--   she leaves with, one spit of the hardest at least taken off: it lands whole or not at all} -- the judge's
--   bar for the fight and her own for each go in it;
-- - survives(e, nums, points): whether her body `e` runs along `points` ({x, y}..., the first where she
--   stands) past every booked worm and has more left than one spit of the hardest takes: the run is reckoned
--   by the share that lands, a spit whole or not at all (`nums` nil, unarmed: no armour on);
-- - hold(e, nums, worms): the place of the worm of `worms` (entities) she is deepest in the range of (nil: in
--   none's) and her leaves_at there (`nums` nil: a worm's cost not known, her reserve);
-- - booked(e): the booked worms whose range she may stand in, as hold takes them.
local u = require("commands.init")
local geometry = require("commands.geometry")
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")

local M = {}

-- of the spits of a kind, all it can fire counted as fired at her: `lands` the share that hits her, `acid`
-- the seconds she stands in the puddle of each that does (as long as one spit's puddle burns; one spit into
-- another's counts as more seconds): with which the judge's damage is at least 0.8 of what the worst hit
-- member lost in the arena, at one to three medium worms, whose puddles overlap, and at four to nine small
-- ones
local AT_STAND = {
  ["small-worm-turret"] = { lands = 0.20, acid = 0.28 },
  ["medium-worm-turret"] = { lands = 0.29, acid = 1.83 },
}
local UNMEASURED = AT_STAND["medium-worm-turret"] -- (the worst of all kinds)
local ON_THE_RUN = { lands = 0.12, acid = 0.4 } -- (the worst of the kinds measured)
-- the fewest worms with which way_out is no less than any of the ways out measured, at one to nine worms of
-- either kind
local OUT_OF_MOST = 4

local function landed(row, acid)
  return (row.hit or 0) + (row.burn or 0) * acid
end

local function per_second(row, took)
  return (row.per_second or 0) * took.lands * landed(row, took.acid)
end

function M.at_stand(row)
  return per_second(row, AT_STAND[row.name] or UNMEASURED)
end

function M.on_the_run(row)
  return per_second(row, ON_THE_RUN)
end

function M.way_out(rows)
  local hardest, spits, all = 0, {}, 0
  for i, row in ipairs(rows) do
    hardest, spits[i] = math.max(hardest, row.hit or 0), landed(row, ON_THE_RUN.acid)
  end
  table.sort(spits, function(a, b)
    return a > b
  end)
  for i = 1, math.min(#spits, OUT_OF_MOST) do
    all = all + spits[i]
  end
  return hardest + all
end

function M.leaves_at(e, rows)
  return math.max(threat.RESERVE_SHARE * e.max_health, M.way_out(rows))
end

function M.throw(e, nums, worm, worms, grenade)
  local stand = grenade.range - u.ARRIVE
  local out = math.max(0, numbers.reach(worm.name) - stand) / (threat.run_speed(e) * 60)
  local inside, rows, fire, hardest = out + grenade.cooldown / 60, {}, 0, 0
  for _, other in ipairs(worms) do
    if u.distance(worm, other) <= numbers.reach(other.name) + stand then
      local row = nums.by_name[other.name] or {}
      rows[#rows + 1], fire = row, fire + M.on_the_run(row)
      hardest = math.max(hardest, landed(row, ON_THE_RUN.acid))
    end
  end
  local needs = math.max(hardest, fire * inside) + M.leaves_at(e, rows)
  return { out = out, inside = inside, fire = fire, needs = needs }
end

-- The tiles of the leg `a` -> `b` within `reach` of `s`.
local function tiles_inside(a, b, s, reach)
  local ux, uy, length = geometry.unit(b.x - a.x, b.y - a.y)
  local along = (s.x - a.x) * ux + (s.y - a.y) * uy
  local off = (s.x - a.x) * uy - (s.y - a.y) * ux
  local half = math.sqrt(math.max(0, reach * reach - off * off))
  return math.max(0, math.min(length, along + half) - math.max(0, along - half))
end

function M.survives(e, nums, points)
  nums = nums or numbers.for_her("pistol", "firearm-magazine", nil, e.force)
  local hardest, damage = 0, 0
  for i = 2, #points do
    local a, b = points[i - 1], points[i]
    local mid = geometry.point_on(a, b, 0.5)
    local span = u.distance(a, b) / 2 + threat.widest_reach(e)
    nest_book.each_near(e.surface.index, mid.x, mid.y, span, function(rec)
      local tiles = rec.type == "turret" and tiles_inside(a, b, rec, numbers.reach(rec.name)) or 0
      if tiles > 0 then
        local row = nums and nums.by_name[rec.name] or {}
        damage = damage + M.on_the_run(row) * tiles / (threat.run_speed(e) * 60)
        hardest = math.max(hardest, landed(row, ON_THE_RUN.acid))
      end
    end)
  end
  return damage == 0 or e.health - damage > hardest
end

function M.hold(e, nums, worms)
  local rows, depth, deepest = {}, 0, nil
  for _, worm in ipairs(worms) do
    local inside = numbers.reach(worm.name) - u.distance(e.position, worm.position)
    if inside > 0 then
      rows[#rows + 1] = nums and nums.by_name[worm.name]
      if inside > depth then
        depth, deepest = inside, worm.position
      end
    end
  end
  return deepest, M.leaves_at(e, rows)
end

function M.booked(e)
  local p, out = e.position, {}
  nest_book.each_near(e.surface.index, p.x, p.y, threat.widest_reach(e), function(rec)
    out[#out + 1] = rec.type == "turret" and { name = rec.name, position = { x = rec.x, y = rec.y } } or nil
  end)
  return out
end

return M
