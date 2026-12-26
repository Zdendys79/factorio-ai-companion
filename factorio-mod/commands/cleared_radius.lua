-- The cleared radius (factorio-ai docs/base_score.md, "The cleared radius"; P28): how far round the map's
-- centre the companions hold the ground seen and free of enemies -- the main measure of a run.
--
-- Why: only the mod holds what was seen; a measure that read the game itself would tell enemies nobody
-- saw. It reads the books alone: the seen chunks (seen_map), the structures (nest_book), the camps
-- (roam_book) and what of them is gone (cleared_tally). One look proves no ground clean for ever: the
-- enemies settle anew (old_ground).
--
-- /fac_cleared_radius [surface_index] -> {surface, peaceful = true} on a peaceful map, which has no such
--   number, else {surface, peaceful = false, radius (the largest circle round [0, 0] wholly seen with no
--   living enemy known in it, none of it seen so long ago that a party of the enemies has set out since),
--   ends_at (what ends it: "unseen", "structure", "camp" or "not seen lately"), nearest (the distance of the
--   nearest structure ever seen, living or dead; none: absent), nests, camps = {destroyed, seen} (seen: those
--   that stand and those that ended), holes (the chunks nobody saw nearer than the nearest living enemy, the
--   nearest first, at most HOLES of them: {cx, cy, gap (its distance from the centre), x, y (seen ground she
--   can stand on and see it from: look_stand; none known: absent)}), clouded (as holes: the chunks nobody saw
--   beside seen ground the pollution lies on, however far, while a nest nobody saw absorbs it: that nest
--   sends its waves next; else none), old (the chunks on which a nest may stand since they were last seen,
--   inside that circle or polluted: as holes, with age (ticks since that sight) and lost (a party has surely
--   set out since, so the circle ends there: old_ground))}
local u = require("commands.init")
local cleared_tally = require("commands.cleared_tally")
local nest_book = require("commands.nest_book")
local roam_book = require("commands.roam_book")
local hold_refusal = require("commands.task_pool_hold_refusal")
local look_stand = require("commands.look_stand")
local old_ground = require("commands.old_ground")
local pollution_wave = require("commands.pollution_wave")
local seen_map = require("commands.seen_map")

local M = {}

M.HOLES = 8 -- the chunks nobody saw one list names: a look at one shows most of its neighbours too

-- How far from the map's centre the nearest of `targets` begins, nests or camps as their books tell them
-- (cleared_tally.gap), or nil.
local function nearest_of(targets)
  local nearest
  for _, target in ipairs(targets) do
    nearest = math.min(nearest or target.gap, target.gap)
  end
  return nearest
end

-- The distance of the nearest living enemy known on surface `si` and what it is, or nil.
local function nearest_enemy(structure, camp)
  if camp and camp < (structure or math.huge) then
    return camp, "camp"
  end
  return structure, structure and "structure"
end

-- The chunks of `unseen` (seen_map.unseen_near) somebody has to look at (module header: holes); one seen
-- and not read yet needs no look, one off the map holds nothing.
local function holes_of(surface, unseen, centre)
  local holes = {}
  for _, chunk in ipairs(unseen) do
    if not chunk.unread and seen_map.on_map(surface, chunk.cx, chunk.cy) then
      local spot = look_stand.toward(surface, chunk, centre) or {}
      holes[#holes + 1] = { cx = chunk.cx, cy = chunk.cy, gap = chunk.gap, x = spot.x, y = spot.y }
    end
  end
  return holes
end

-- The chunks `old` (old_ground.of) as the reply names them (module header). One in a known danger is seen
-- from outside it where it lies in the `circle`, which would end there while that nest stands; farther out
-- it has no place to see it from: what sends its attacks is known.
local function old_told(surface, old, centre, circle)
  local told = {}
  for _, chunk in ipairs(old) do
    local middle = { x = chunk.cx * 32 + 16, y = chunk.cy * 32 + 16 }
    local spot = look_stand.within(surface, chunk)
    if not spot and (chunk.gap < circle or not hold_refusal.point_danger(surface.index, middle)) then
      spot = look_stand.toward(surface, chunk, centre)
    end
    chunk.x, chunk.y = spot and spot.x, spot and spot.y
    told[#told + 1] = chunk
  end
  return told
end

-- The circle of `radius` (nil: no end) ended by `kind`, or nearer by the ground of `old` a party may have
-- settled on.
local function known_clean(radius, kind, old)
  for _, chunk in ipairs(old) do
    if chunk.lost and chunk.gap < (radius or math.huge) then
      radius, kind = chunk.gap, "not seen lately"
    end
  end
  return radius, kind
end

function M.read(si)
  local surface = game.surfaces[si]
  if not surface then
    return { error = "no surface " .. si }
  end
  if surface.peaceful_mode then
    return { surface = si, peaceful = true }
  end
  local centre, tally = cleared_tally.CENTRE, cleared_tally.of(si)
  local nests, camps = nest_book.nests(si), roam_book.camps(si)
  local structure = nearest_of(nests)
  local enemy, kind = nearest_enemy(structure, nearest_of(camps))
  local unseen = seen_map.unseen_near(si, centre, enemy, M.HOLES)
  local circle, ends_at = enemy, kind
  if unseen[1] then
    circle, ends_at = unseen[1].gap, "unseen"
  end
  local within = circle or math.huge
  local old = old_ground.of(surface, centre, within)
  local clouded = pollution_wave.clouded(surface, centre)
  local radius, end_kind = known_clean(circle, ends_at, old)
  return {
    surface = si,
    peaceful = false,
    radius = radius,
    ends_at = end_kind,
    nearest = tally.nearest and math.min(tally.nearest, structure or math.huge) or structure,
    nests = { destroyed = tally.nests, seen = tally.nests + #nests },
    camps = { destroyed = tally.camps, seen = tally.camps_ended + #camps },
    holes = holes_of(surface, unseen, centre),
    clouded = holes_of(surface, { table.unpack(clouded, 1, M.HOLES) }, centre),
    old = old_told(surface, old, centre, within),
  }
end

commands.add_command("fac_cleared_radius", nil, function(cmd)
  u.safe_command(function()
    u.json_response(M.read(tonumber(u.words(cmd.parameter)[1]) or 1))
  end)
end)

return M
