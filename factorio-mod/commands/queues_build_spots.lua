-- Where the build queue (queues_build.lua) has her stand: the approach spot within reach
-- of a build, the step-away spot off its footprint, and how far a belt under her carries
-- her during the build wait; with the bounds of those moves and the failure record.
local u = require("commands.init")
local clearing = require("commands.clearing")

local M = {}

M.BUILD_TICKS = 60

-- Entity types that block character movement (used for approach-position search).
-- These MUST be valid Factorio 2.0 prototype TYPE names, not entity names -- a
-- single invalid string makes find_entities_filtered{type=...} raise and (without
-- the pcall in control.lua) would crash the whole tick scheduler. Notably:
-- steam-engine's type is "generator"; chests are "container"/"logistic-container".
local SOLID_TYPES = {
  "offshore-pump",
  "boiler",
  "generator",
  "pipe",
  "pipe-to-ground",
  "mining-drill",
  "furnace",
  "assembling-machine",
  "inserter",
  "transport-belt",
  "splitter",
  "underground-belt",
  "lab",
  "wall",
  "gate",
  "electric-pole",
  "container",
  "logistic-container",
  "storage-tank",
  "beacon",
  "radar",
  "solar-panel",
  "accumulator",
  "roboport",
  "pump",
  "cliff",
}

-- Find a walkable tile near build_pos from which the character can reach it
--
-- Minimum distance raised 3->4 (2026-07-16, Zdendys: "aby companion pri stavbe byl
-- alespon 4 ctverce daleko od plochy, kterou bude budova zabirat... aby ho snap
-- nezachytil" -- a placed entity can land up to ~0.5 tile from its requested position
-- due to Factorio's own snap_to_grid behavior on grid-aligned entity types, already
-- root-caused for the bridge-pipe case, see task_pool.lua's own "sub-tile snap
-- variance" comments; margin against her own body ending up inside the final
-- footprint). Flat distance from `build_pos` (not per-entity footprint-aware) --
-- Zdendys explicitly asked for the simple version, flagging a valid concern first
-- (checked directly against this Factorio install's own prototype data, not assumed):
-- `position` is the collision_box CENTER for every entity type this project places
-- EXCEPT offshore-pump (asymmetric collision_box, position offset ~0.375 tiles from
-- its true center) -- a full 1-tile margin increase here comfortably covers that one
-- outlier too (4 - 0.375 = 3.625, still well above the old 3-tile floor). 3 dropped
-- from the candidate list entirely (not just de-prioritized) so it can never be
-- chosen even as a last resort among these candidates; the all-candidates-blocked
-- fallback below has its own check too. Candidates on tiles that
-- block characters (u.char_spot_blocked: water, out-of-map) are skipped too. Since
-- 0.16.175 every candidate is a tile centre checked over its tile's area (a belt is
-- found), and one whose real distance after that snap is under 4 is skipped: the
-- candidates lie 4 to ~7.7 tiles from build_pos.
function M.find_approach_pos(surf, char_pos, build_pos, reach)
  local candidates = {}
  for _, dist in ipairs({ 5, 4, 6, 7 }) do
    for _, angle in ipairs({ 0, 45, 90, 135, 180, 225, 270, 315 }) do
      local rad = math.rad(angle)
      -- the TILE CENTRE and its tile's area (live 2026-11-09: a tile corner with a
      -- radius-0.5 search never found a 1x1 belt -- its centre is 0.71 from any corner
      -- -- so she was sent to stand on a belt field, which carried her out of reach)
      local p = {
        x = math.floor(build_pos.x + dist * math.sin(rad)) + 0.5,
        y = math.floor(build_pos.y - dist * math.cos(rad)) + 0.5,
      }
      local blocked = surf.find_entities_filtered {
        area = { { p.x - 0.45, p.y - 0.45 }, { p.x + 0.45, p.y + 0.45 } },
        type = SOLID_TYPES,
      }
      -- (the snap to a tile centre can bring a spot up to ~0.7 nearer: one under the
      -- 4-tile minimum is skipped -- review)
      if #blocked == 0 and u.distance(p, build_pos) >= 4 and not u.char_spot_blocked(surf, p) then
        candidates[#candidates + 1] = { pos = p, dist = u.distance(char_pos, p) }
      end
    end
  end
  if #candidates > 0 then
    table.sort(candidates, function(a, b)
      return a.dist < b.dist
    end)
    return candidates[1].pos
  end
  -- every candidate blocked: the dry free spot round the old fallback, kept between 4
  -- tiles from the build (her body off any footprint) and reach-2 (independent review:
  -- an unbounded search could leave her out of reach, or inside a big footprint)
  local fallback = { x = build_pos.x, y = build_pos.y - 5 }
  local free = u.dry_char_spot(surf, fallback, 5)
  local dist = free and u.distance(free, build_pos)
  if free and dist >= 4 and dist <= (reach or 10) - 2 then
    return free
  end
  return fallback
end

-- The step-away target after a self-collision (the old fixed south-east diagonal could
-- lie in a lake -- a power-plant piece on the shore). For each diagonal at distance d,
-- then d+1: the spot itself if it is dry land, else the nearest free dry tile centre
-- within 2 that still keeps at least d-0.5 from the build. Entities on the spot are NOT
-- a reason to skip it: belts are walked over, and the walk-target fix moves her round
-- the rest (independent review: a belt-dense base rejected every diagonal and failed the
-- build). nil only when none of these exists.
local function step_away_spot(surf, build_pos, d, her_pos)
  for _, dd in ipairs({ d, d + 1 }) do
    -- the diagonals nearest to her first (not a fixed order: checklist first-vs-nearest)
    local diag = {}
    for _, s in ipairs({ { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }) do
      local p = { x = build_pos.x + s[1] * dd, y = build_pos.y + s[2] * dd }
      diag[#diag + 1] = { p = p, dist = u.distance(her_pos, p) }
    end
    table.sort(diag, function(a, b)
      return a.dist < b.dist
    end)
    for _, c in ipairs(diag) do
      if not u.char_spot_blocked(surf, c.p) then
        return c.p
      end
      local free = u.dry_char_spot(surf, c.p, 2)
      if free and u.distance(free, build_pos) >= d - 0.5 then
        return free
      end
    end
  end
  return nil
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

-- The radius round a build's centre that covers its whole footprint (its collision box's
-- half diagonal plus her body's half side): a failure's dump of what stands there.
function M.footprint_radius(entity_name)
  local proto = prototypes.entity[entity_name]
  if not proto or not proto.collision_box then
    return 1.5
  end
  local bb = proto.collision_box
  local hx = math.max(math.abs(bb.left_top.x), math.abs(bb.right_bottom.x))
  local hy = math.max(math.abs(bb.left_top.y), math.abs(bb.right_bottom.y))
  return math.sqrt(hx * hx + hy * hy) + 0.2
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

-- Her body off the footprint before a placement (Zdendys: "the companion must never block
-- her own construction, whatever the building is"): when her body overlaps it
-- (commands/body_collision.lua, a read of the prototypes), she walks to a step-away spot
-- (`counted`: it counts against M.MAX_SELF_COLLISION_STEP_AWAY); false when no spot exists.
function M.step_off_footprint(cid, c, q, surf, counted)
  local spot = step_away_spot(surf, q.position, step_away_distance(q.entity), c.entity.position)
  if not spot then
    return false
  end
  if counted then
    q.self_collision_step_away_count = (q.self_collision_step_away_count or 0) + 1
  end
  clearing.release(cid, c) -- (a clearing's walk or mining ends here)
  q.clear = nil
  storage.walking_queues[cid] = { target = spot }
  q.step_away_target = spot
  q.state = "stepping_away"
  q.step_away_deadline = u.approach_deadline(c.entity.position, spot)
  return true
end

-- the entity types that carry a character standing on them
local BELT_TYPES = {
  "transport-belt",
  "underground-belt",
  "splitter",
  "linked-belt",
  "loader",
  "loader-1x1",
  "lane-splitter",
}
-- where a walk toward the target on a belt stops, from the build's centre (Zdendys: at
-- least 4 tiles from what is built; the 5-tick checks can overshoot it by under a
-- tile); a belt faster than the room this leaves can still carry her out of reach --
-- the bounded re-approaches end the build
M.MIN_BELT_BUILD_DIST = 4.5

-- How far the belt under her (if any) carries her during the BUILD_TICKS wait, plus
-- half a tile: 0 off a belt. The tile under her read by area (a 1x1 belt's position is
-- its tile's centre); a yellow belt (belt_speed 0.03125 tiles/tick) gives ~2.4.
function M.belt_drift(surf, pos)
  local tx, ty = math.floor(pos.x), math.floor(pos.y)
  local belts = surf.find_entities_filtered {
    area = { { tx + 0.05, ty + 0.05 }, { tx + 0.95, ty + 0.95 } },
    type = BELT_TYPES,
  }
  local speed = 0
  for _, b in ipairs(belts) do
    speed = math.max(speed, b.prototype.belt_speed or 0)
  end
  if speed == 0 then
    return 0
  end
  return speed * M.BUILD_TICKS + 0.5
end

-- She walks to a fresh approach spot within reach of the build (a new deadline): the
-- build goes on from "approaching".
function M.reapproach(cid, c, q, surf, reach)
  local approach = M.find_approach_pos(surf, c.entity.position, q.position, reach)
  storage.walking_queues[cid] = { target = approach }
  q.approach = approach
  q.state = "approaching"
  q.escape_checked = nil
  q.last_pos = nil
  q.approach_deadline = u.approach_deadline(c.entity.position, approach)
end

-- The build ends failed with `why` (kept until get_build_status reads it).
function M.fail(q, why)
  q.failed = why
  q.run_end_tick = game.tick
  q.state = "failed"
end

return M
