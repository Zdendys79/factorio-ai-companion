-- Where the build queue (queues_build.lua) has her stand: the approach spot within reach
-- of a build, the step-away spot off its footprint, and her walk onto one very spot; with the
-- bounds of those moves and the failure record.
local u = require("commands.init")
local body_collision = require("commands.body_collision")
local clearing = require("commands.clearing")
local felling = require("commands.felling")
local job_release = require("commands.job_release")
local stand_spot = require("commands.stand_spot")
local walks = require("commands.walk")

local M = {}

M.BUILD_TICKS = 60
-- how far off the footprint a step aside ends (tiles): at its very rim the game may still refuse the piece
-- for her body
M.STEP_CLEAR = 0.5
-- how far from her a spot aside in reach of what lay on the footprint is looked for (tiles): the reach on
-- either side of it
local LAIN_RADIUS = 2 * felling.REACH

-- The ring of spots she builds from, in tiles from the build: never nearer than MIN_APPROACH -- a placed
-- entity lands up to half a tile off its spot and must not catch her body.
local MIN_APPROACH = 4
local APPROACH_RING = { 5, 4, 6, 7 }
-- how far inside her build reach the fallback's spot lies
local REACH_SPARE = 2

-- Why: a build's approach on a building, a belt or water sends her walk elsewhere, out of her reach.
-- What: the spot `e` (her character) walks to for a build at `build_pos` -- the tile centre of
-- the ring nearest to her where she can stand and may stop (stand_spot.stands_free), else the nearest
-- one round the build's north side between MIN_APPROACH and `reach` less REACH_SPARE of it, else that
-- north side itself (the walker's own goal check moves her off what stands there).
function M.find_approach_pos(e, build_pos, reach)
  local surf, best, best_dist = e.surface, nil, math.huge
  for _, dist in ipairs(APPROACH_RING) do
    for _, angle in ipairs({ 0, 45, 90, 135, 180, 225, 270, 315 }) do
      local rad = math.rad(angle)
      local p = {
        x = math.floor(build_pos.x + dist * math.sin(rad)) + 0.5,
        y = math.floor(build_pos.y - dist * math.cos(rad)) + 0.5,
      }
      local from_her = u.distance(e.position, p)
      local nearer = from_her < best_dist and u.distance(p, build_pos) >= MIN_APPROACH
      if nearer and stand_spot.stands_free(surf, p, e) then
        best, best_dist = p, from_her
      end
    end
  end
  if best then
    return best
  end
  local north = { x = build_pos.x, y = build_pos.y - 5 }
  local function in_ring(spot)
    local dist = u.distance(spot, build_pos)
    return dist >= MIN_APPROACH and dist <= (reach or 10) - REACH_SPARE
  end
  return stand_spot.free(surf, north, 5, in_ring, e) or north
end

-- The step-away target after a self-collision (`e`: her character): the nearest spot to one of the
-- build's diagonals at distance d, then d + 1, where she can stand and may stop, within 2 tiles of the
-- diagonal and no nearer to the build than d - 0.5 -- the diagonal nearest to her first; with none, the
-- nearest such spot farther off (stand_spot.free_widening), or nil.
local function step_away_spot(e, build_pos, d)
  local surf = e.surface
  local function clear_of_build(spot)
    return u.distance(spot, build_pos) >= d - 0.5
  end
  for _, dd in ipairs({ d, d + 1 }) do
    local diagonals = {}
    for _, s in ipairs({ { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }) do
      diagonals[#diagonals + 1] = { x = build_pos.x + s[1] * dd, y = build_pos.y + s[2] * dd }
    end
    table.sort(diagonals, function(a, b)
      return u.distance(e.position, a) < u.distance(e.position, b)
    end)
    for _, diagonal in ipairs(diagonals) do
      local free = stand_spot.free(surf, diagonal, 2, clear_of_build, e)
      if free then
        return free
      end
    end
  end
  return (stand_spot.free_widening(surf, build_pos, d, clear_of_build, e))
end

-- (The footprint's trees, rocks and loose items are cleared by her own hands, in real
-- time: commands/clearing.lua. The instant obs.mine{} of every obstacle from afar that
-- stood here was cheating -- Zdendys saw trees vanish from beyond 5 tiles without her
-- moving. The history of the clearing's rules -- items on the ground block placement
-- (live A/B 2026-07-27), the footprint turned by the build direction (2026-11-05), wood
-- never refused (2026-08-02) -- lives on in that file's footprint and step.)

-- Self-collision step-away distance (2026-07-13, universal own-body-blocks-own-build
-- fix): how far to physically walk the companion away from a build target whose
-- collision check keeps failing because HER OWN body overlaps the footprint. Derived
-- from the ENTITY'S OWN collision_box (same prototypes.entity lookup already used by
-- clear_build_area above) rather than a fixed guess -- this is now the SHARED path for
-- EVERY building type placed through start_build/place_smart/task-pool "place" steps,
-- and a fixed offset proven fine for a small building (burner-mining-drill,
-- stone-furnace) can be too SHORT for a much larger one. Confirmed live for
-- steam-engine (collision_box {{-1.25,-2.35},{1.25,2.35}}): demonstrator_power.py's own
-- place_dir had to widen its step-away from (x+3,y+3) to (x+5,y+5) after the smaller
-- offset still left her inside the ~3.34-tile padded danger radius (see that file's own
-- place_dir docstring for the exact math) -- computing the real per-entity corner
-- distance here avoids guessing at all. Matches building.lua's own self-collision
-- padding (+-0.5 tile each side, per that same analysis) plus a flat +2 tile safety
-- margin beyond the padded corner.
local function step_away_distance(entity_name)
  local proto = prototypes.entity[entity_name]
  if not proto or not proto.collision_box then
    return 3
  end
  local bb = proto.collision_box
  local hx = math.max(math.abs(bb.left_top.x), math.abs(bb.right_bottom.x)) + 0.5
  local hy = math.max(math.abs(bb.left_top.y), math.abs(bb.right_bottom.y)) + 0.5
  return math.sqrt(hx * hx + hy * hy) + 2
end

-- Bounded retry count (2026-07-13): a genuinely-blocked tile (occupied by something
-- OTHER than the companion herself) must still fail normally rather than looping
-- forever stepping away pointlessly -- this caps how many step-away-and-retry cycles
-- the BUILDING state (queues_build_place.lua) will attempt before falling through to the
-- existing failure path, same order of magnitude as this file's other bounded retries (place_verified's
-- tries=3, direction_achieved's tries=5).
M.MAX_SELF_COLLISION_STEP_AWAY = 2
-- moves to a spot that keeps her way out before a build fails (escape.lua; the spot is
-- computed with the piece standing, so one move should do -- a second covers her walk
-- stopping short of it)
M.MAX_ESCAPE_MOVES = 2
-- re-approaches after she drifted out of reach in the BUILDING state, each with a fresh
-- deadline -- bounded so a build cannot loop approaching/clearing/building forever
M.MAX_REAPPROACH = 3

-- Why: a build that needs her at one very spot -- off its footprint, on the open side of the gap it
-- closes -- goes on only once she stands there. What: her walk onto `spot` (stand_spot.walk_onto) starts;
-- the build's `state` (stepping_away, escaping: queues_build.lua) waits for its end or its deadline.
function M.step_to(cid, c, q, spot, state)
  walks.set(cid, stand_spot.walk_onto(c.entity, spot), "build step-away")
  q.step_away_target = spot
  q.state = state
  q.step_away_deadline = u.approach_deadline(c.entity.position, spot)
end

-- The spots of the build's footprint loose items lie on now, kept for the whole build (q.lain).
function M.note_lain(surf, q)
  q.lain = q.lain or {}
  clearing.note_lying(surf, q.lain, q.entity, q.position, q.direction)
end

-- Whether every spot of the footprint a loose item lay on (note_lain) is in her reach from `at`.
local function reaches_lain(q, at)
  for _, spot in pairs(q.lain or {}) do
    if u.distance(at, spot) > felling.REACH then
      return false
    end
  end
  return true
end

-- Whether her step aside is still to bring what lay on the footprint into her reach: its spot does
-- (spot_by_lain), and where she is now does not.
function M.steps_on_for_lain(q, at)
  return q.step_away_target ~= nil and reaches_lain(q, q.step_away_target) and not reaches_lain(q, at)
end

-- Why: what laid an item on the footprint -- an inserter that fed the machine that stood here -- lays the
-- next one while she steps aside; out of her reach there it leads her onto the footprint again, for ever.
-- What: the free spot nearest to her off the footprint from which she reaches all that lay there, or nil:
-- none lay there, or no such spot is free.
local function spot_by_lain(e, q)
  if next(q.lain or {}) == nil then
    return nil
  end
  local box, at = e.bounding_box, e.position
  return stand_spot.free(e.surface, at, LAIN_RADIUS, function(spot)
    local dx, dy = spot.x - at.x, spot.y - at.y
    local body = { prototype = e.prototype, bounding_box = {
      left_top = { x = box.left_top.x + dx, y = box.left_top.y + dy },
      right_bottom = { x = box.right_bottom.x + dx, y = box.right_bottom.y + dy },
    } }
    return reaches_lain(q, spot)
      and not body_collision.blocks(body, q.entity, q.position, q.direction, M.STEP_CLEAR)
  end, e)
end

-- Her body off the footprint before a placement (Zdendys: "the companion must never block
-- her own construction, whatever the building is"): when her body overlaps it
-- (commands/body_collision.lua, a read of the prototypes), she walks to a spot in reach of
-- what lies on it (spot_by_lain), else to a step-away spot (`counted`: it counts against
-- M.MAX_SELF_COLLISION_STEP_AWAY); false when no spot exists.
function M.step_off_footprint(cid, c, q, counted)
  local spot = spot_by_lain(c.entity, q)
    or step_away_spot(c.entity, q.position, step_away_distance(q.entity))
  if not spot then
    return false
  end
  if counted then
    q.self_collision_step_away_count = (q.self_collision_step_away_count or 0) + 1
  end
  job_release.release(cid, c.entity, "build") -- (a clearing's walk or mining ends here)
  q.clear = nil
  M.step_to(cid, c, q, spot, "stepping_away")
  return true
end

-- She walks to a fresh approach spot within reach of the build (a new deadline): the
-- build goes on from "approaching".
function M.reapproach(cid, c, q, reach)
  local approach = M.find_approach_pos(c.entity, q.position, reach)
  walks.set(cid, stand_spot.walk(approach, reach, q.position), "build approach")
  q.approach = approach
  q.state = "approaching"
  q.escape_checked = nil
  q.approach_deadline = u.approach_deadline(c.entity.position, approach)
end

-- The build ends failed with `why` and its `cause` (step_cause.lua; nil: none known), kept until
-- get_build_status reads them.
function M.fail(q, why, cause)
  q.failed, q.cause = why, cause
  q.run_end_tick = game.tick
  q.state = "failed"
end

return M
