-- AI Companion -- BUILD queue (2026-07-19 size-refactor split out of
-- queues.lua). Verbatim move.

local u = require("commands.init")
local inserter_filter = require("commands.inserter_filter")
local splitter_settings = require("commands.splitter_settings")
local chest_roles = require("commands.chest_roles")
local core = require("commands.queues_core")
local inv_watch = require("commands.inventory_watch")
local clearing = require("commands.clearing")
local body_collision = require("commands.body_collision")
local escape = require("commands.escape")
local build_area = require("commands.build_area")
local rail_parts = require("commands.rail_parts")

local valid_companion = core.valid_companion
local process_queue = core.process_queue

local M = {}

local BUILD_TICKS = 60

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
local function find_approach_pos(surf, char_pos, build_pos, reach)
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
local function footprint_radius(entity_name)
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
-- the BUILDING state below will attempt before falling through to the existing failure
-- path, same order of magnitude as this file's other bounded retries (place_verified's
-- tries=3, direction_achieved's tries=5).
local MAX_SELF_COLLISION_STEP_AWAY = 2
-- moves to a spot that keeps her way out before a build fails (escape.lua; the spot is
-- computed with the piece standing, so one move should do -- a second covers her walk
-- stopping short of it)
local MAX_ESCAPE_MOVES = 2
-- re-approaches after she drifted out of reach in the BUILDING state, each with a fresh
-- deadline -- bounded so a build cannot loop approaching/clearing/building forever
local MAX_REAPPROACH = 3

-- Her body off the footprint before a placement (Zdendys: "the companion must never block
-- her own construction, whatever the building is"): when her body overlaps it
-- (commands/body_collision.lua, a read of the prototypes), she walks to a step-away spot
-- (`counted`: it counts against MAX_SELF_COLLISION_STEP_AWAY); false when no spot exists.
local function step_off_footprint(cid, c, q, surf, counted)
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
local MIN_BELT_BUILD_DIST = 4.5

-- How far the belt under her (if any) carries her during the BUILD_TICKS wait, plus
-- half a tile: 0 off a belt. The tile under her read by area (a 1x1 belt's position is
-- its tile's centre); a yellow belt (belt_speed 0.03125 tiles/tick) gives ~2.4.
local function belt_drift(surf, pos)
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
  return speed * BUILD_TICKS + 0.5
end

-- Start a smart build: auto-approach + auto-clear + place
-- State machine: approaching -> clearing -> building -> done

-- `filter` (0.16.186, optional): an inserter's item filter -- one item or several, "a|b"
-- (inserter_filter.items) -- set as it is placed.
-- `ug` (0.16.191, optional): an underground belt's side, "input" or "output" (a raw
-- place step can carry it too, so it is checked here, not only by build_plan.lua).
-- The keep-off owners whose ground no build takes but their own pieces (Python's
-- keep_off.PLANT_GROWTH_KEEP_OFF: the steam plant's next columns -- smokes 1124u-y, a belt, two
-- poles and a coal tap's inserter took a column's spot, one placer after another); the
-- entities each owner's own builds place there.
M.STRICT_KEEP_OFF = { ["plant-growth"] = { boiler = true, ["steam-engine"] = true, pipe = true } }

-- The strict keep-off owner whose ground (x, y) lies on and that `entity_name` is not one of
-- its own pieces of, or nil.
local function kept_off(entity_name, x, y)
  for owner, own in pairs(M.STRICT_KEEP_OFF) do
    if not own[entity_name] then
      for _, r in ipairs((storage.keep_off or {})[owner] or {}) do
        if x >= r[1] - 0.5 and x <= r[3] + 0.5 and y >= r[2] - 0.5 and y <= r[4] + 0.5 then
          return owner
        end
      end
    end
  end
  return nil
end

function M.start_build(cid, entity_name, position, direction, mirror, filter, ug, chest, bounds, splitter)
  local c = valid_companion(cid)
  if not c then
    return { error = "Invalid companion" }
  end
  if position then
    local owner = kept_off(entity_name, position.x or position[1], position.y or position[2])
    if owner then
      return { error = "kept off: the ground of " .. owner .. " takes no " .. entity_name }
    end
  end
  if ug ~= nil then
    local proto = prototypes.entity[entity_name]
    if ug ~= "input" and ug ~= "output" then
      return { error = "ug must be input or output, not " .. tostring(ug) }
    end
    if not proto or proto.type ~= "underground-belt" then
      return { error = entity_name .. " is no underground belt (ug)" }
    end
  end

  local dir = direction or defines.direction.north
  if position then
    local at = { x = position.x or position[1], y = position.y or position[2] }
    -- (a rail, signal or stop has no bound: factorio-ai game rules 105, 106)
    local outside = not rail_parts.is_rail(entity_name) and build_area.refusal(entity_name, at, dir)
    if outside then
      u.log_error("build queue: " .. outside, "build_queue")
      return { error = outside }
    end
  end
  -- (the item that places it: its own, or a rail's "rail", several for a curved one)
  local item, item_count = rail_parts.item_of(entity_name)
  local inv = c.entity.get_main_inventory()
  if inv.get_item_count(item) < item_count then
    if item == entity_name then
      return { error = "No " .. entity_name .. " in inventory" }
    end
    return {
      error = string.format("No %s in inventory (%d for %s)", item, item_count, entity_name),
    }
  end

  -- Find safe approach position and start walking there
  local approach =
    find_approach_pos(c.entity.surface, c.entity.position, position, c.entity.build_distance or 10)
  storage.walking_queues[cid] = { target = approach }

  storage.build_queues[cid] = {
    entity = entity_name,
    -- item, item_count: what one placement spends (rail_parts.item_of)
    item = item,
    item_count = item_count,
    position = position,
    direction = dir,
    -- mirror (2026-07-18, coal-mining-row task): horizontal mirroring for
    -- directional entities that support it (live-verified: burner-mining-
    -- drill's own drop_position flips to the opposite side of its footprint
    -- when mirror=true, same direction otherwise -- needed so a drill tapping
    -- a shared belt from the OPPOSITE side still ejects onto the same
    -- absolute side as one tapping from the near side, instead of the plain
    -- 180-degree rotation's mirrored-through-center result). nil for every
    -- OTHER existing caller (never set) -- Factorio's own create_entity/
    -- can_place_entity treat a nil mirror field identically to omitting it,
    -- so this is a no-op for all pre-existing build_queues use.
    mirror = mirror or nil,
    filter = filter,
    -- splitter: {input, output, filter} -- a splitter's settings (splitter_settings)
    splitter = splitter,
    -- chest: {role, item} -- a chest's role, registered as it is placed (chest_roles)
    chest = chest,
    -- ug: an underground belt's side ("input" | "output" | nil) -- create_entity's
    -- type only (can_place_entity takes none); nil for every other build
    ug = ug,
    -- bounds: the build's bounds (escape.lua) a placed piece must not close her in; nil for
    -- a single build (its own box and a ring are used)
    escape_bounds = bounds,
    approach = approach,
    state = "approaching",
    tick_start = game.tick,
    -- run_start_tick (2026-07-28, action-timing instrumentation, batch 2): a
    -- SEPARATE field from tick_start, which this domain reuses/resets at
    -- several state transitions (clearing->building, approaching-retry) to
    -- drive get_build_status's own progress percentage -- unusable as a
    -- stable whole-run marker. This domain already has a "done"/"failed"
    -- freeze grace period (get_build_status consumes it exactly once before
    -- deleting), so run_end_tick (set at each terminal transition below) is
    -- reliably readable by the next poll.
    run_start_tick = game.tick,
    -- Bounded deadline for the approach walk (2026-07-07, live-caught via
    -- task_pool.lua: a companion that couldn't physically reach the build target
    -- left this queue stuck in "approaching" forever -- CLAUDE.md checklist item
    -- #3, this was the ONE async queue in this file missing the deadline every
    -- other one (tick_gather_queues/tick_fuel_queues/belt_connect) already has).
    -- Same distance-scaled formula as those: 25 ticks/tile, floor 1800.
    approach_deadline = u.approach_deadline(c.entity.position, approach),
  }

  return { started = true, entity = entity_name, position = position, state = "approaching" }
end

function M.tick_build_queues()
  process_queue("build_queues", function(cid, q, c)
    local surf = c.entity.surface
    local reach = c.entity.build_distance or 10

    -- TERMINAL: sit here (do nothing more) until get_build_status consumes+clears this entry.
    -- Returning true immediately on failure used to delete the queue in the SAME tick it was set,
    -- so a Python poll a moment later saw plain "active:false" -- indistinguishable from success
    -- (place_smart then reported {"placed": true} for a build that never happened; the entity was
    -- never created, e.g. collision or item consumed mid-walk). Now the failure reason survives
    -- until it is actually read.
    if q.state == "done" or q.state == "failed" then
      return false
    end

    -- STEPPING_AWAY (2026-07-13, self-collision fix): walk a short distance away from
    -- the build target so the companion's own body clears the footprint, then hand off
    -- to the existing "approaching" state to walk back within reach for a fresh
    -- collision-check retry window. Bounded deadline (mirrors every other movement-
    -- waiting state in this file, CLAUDE.md checklist item 3) so a companion that
    -- somehow can't even reach the nearby step-away point doesn't hang here forever --
    -- either way (arrived or timed out) falls through to "approaching" and from there a
    -- normal build attempt, since ANY distance away from where she was already helps.
    -- ESCAPING (game rule 93): she walks to the spot from which the piece keeps her way out,
    -- then the build goes on from there (approaching: she is within reach of it)
    if q.state == "escaping" then
      local dir = u.get_direction(c.entity.position, q.step_away_target)
      -- (on the spot's tile: get_direction answers nil within half a tile)
      local arrived = dir == nil or u.distance(c.entity.position, q.step_away_target) <= 0.5
      if not arrived and game.tick < q.step_away_deadline then
        c.entity.walking_state = { walking = true, direction = dir }
        return false
      end
      if arrived or game.tick >= q.step_away_deadline then
        storage.walking_queues[cid] = nil
        c.entity.walking_state = { walking = false }
        q.approach = c.entity.position
        q.state = "approaching"
        q.escape_checked = nil
        q.last_pos = nil
        q.approach_deadline = u.approach_deadline(c.entity.position, q.position)
      end
      return false
    end

    if q.state == "stepping_away" then
      -- arrived: the walker stops her up to 2 tiles short of a target and drops its
      -- queue, so <= 1 never held and every step-away waited out its deadline (review)
      local arrived = storage.walking_queues[cid] == nil
        or u.distance(c.entity.position, q.step_away_target) <= 2
      if arrived or game.tick >= q.step_away_deadline then
        storage.walking_queues[cid] = nil
        c.entity.walking_state = { walking = false }
        local approach = find_approach_pos(surf, c.entity.position, q.position, reach)
        storage.walking_queues[cid] = { target = approach }
        q.approach = approach
        q.state = "approaching"
        q.escape_checked = nil
        q.last_pos = nil
        q.approach_deadline = u.approach_deadline(c.entity.position, approach)
      end
      return false
    end

    -- APPROACHING: wait until character is within build reach of target
    if q.state == "approaching" then
      -- Nil-safe heal for a build_queues entry persisted by an OLDER mod version
      -- (before approach_deadline existed): give it a fresh deadline instead of
      -- either failing it instantly (bare "or 0" would make game.tick>=0 true on
      -- the very next check) or leaving it to hang forever (mirrors the identical
      -- fix already applied to belt_connect's own walking-with-deadline entries).
      if not q.approach_deadline then
        q.approach_deadline = u.approach_deadline(c.entity.position, q.position)
      end
      -- in reach off a belt (as always), or on a belt once she is as far inside her
      -- reach as that belt can carry her during the BUILD_TICKS wait (belt_drift) or
      -- she stands still (pushed against something: the belt does not carry her --
      -- review). She used to build from the reach edge on a belt too, which carried her
      -- out of reach during the wait, every re-approach the same: "cannot stay within
      -- reach" (live 2026-11-09). On a belt with her walk over (the walker stops up to
      -- 2 tiles short of its spot), she walks on toward the target.
      local pos = c.entity.position
      local dist = u.distance(pos, q.position)
      local still = q.last_pos ~= nil and u.distance(q.last_pos, pos) < 0.01
      q.last_pos = { x = pos.x, y = pos.y }
      local ready = false
      if dist <= reach then
        local drift = belt_drift(surf, pos)
        ready = drift == 0 or still or dist <= math.max(reach - drift, MIN_BELT_BUILD_DIST)
        if not ready and storage.walking_queues[cid] == nil then
          storage.walking_queues[cid] = { target = { x = q.position.x, y = q.position.y } }
        end
      end
      if ready then
        storage.walking_queues[cid] = nil
        c.entity.walking_state = { walking = false }
        q.state = "clearing"
      elseif game.tick >= q.approach_deadline + u.clearing_grace(cid) then
        storage.walking_queues[cid] = nil
        c.entity.walking_state = { walking = false }
        q.failed = "cannot reach build target (" .. q.position.x .. "," .. q.position.y .. ")"
        q.run_end_tick = game.tick
        q.state = "failed"
      end
      return false
    end

    -- CLEARING: remove trees/rocks from build footprint
    if q.state == "clearing" then
      -- she clears the footprint herself (commands/clearing.lua: walks to each tree, rock
      -- or loose item, stands within reach and mines it in real time -- Zdendys: the
      -- trees were removed from afar without her moving: cheating)
      q.clear_skip = q.clear_skip or {} -- (what she gave up on stays given up)
      if not q.clear then
        q.clear = { skip = q.clear_skip }
        -- (the step-offs a clearing that walked her onto the footprint may cost without
        -- counting: one for each tree, rock or loose item on it at the build's first
        -- clearing -- each is cleared or given up once)
        q.free_step_offs = q.free_step_offs or clearing.count_on(surf, q.entity, q.position, q.direction)
      end
      if q.clear.target then
        q.clear_worked = true
      end
      if clearing.step(cid, c, q.clear, q.entity, q.position, q.direction) == "busy" then
        -- (she is making room in her inventory for what she mines: a wait the clearing
        -- itself bounds -- clearing.ROOM_TICKS -- not a stall for the stale backstop)
        if q.clear and q.clear.relief then
          q._stale_ticks = 0
        end
        return false
      end
      q.clear = nil
      inv_watch.gained(c.entity)
      -- (the clearing walked her onto the footprint: off it before the placement -- free
      -- while the clearing worked on something there, within q.free_step_offs; else
      -- counted, the building state below failing the build once they are spent)
      local worked = q.clear_worked and (q.free_step_offs or 0) > 0
      q.clear_worked = nil
      if
        body_collision.blocks(c.entity, q.entity, q.position, q.direction)
        and (worked or (q.self_collision_step_away_count or 0) < MAX_SELF_COLLISION_STEP_AWAY)
        and step_off_footprint(cid, c, q, surf, not worked)
      then
        if worked then
          q.free_step_offs = q.free_step_offs - 1
        end
        return false
      end
      q.state = "building"
      q.tick_start = game.tick
      -- Fresh collision-retry window for THIS building attempt (2026-07-13): without
      -- this reset, a stale collision_retry_deadline left over from an EARLIER failed
      -- attempt (e.g. the one that just triggered a self-collision step-away and
      -- re-approach below) would already be in the past the moment we re-enter
      -- BUILDING, making the very next can_place_entity check think its 60-tick
      -- retry budget is already exhausted -- defeating the step-away fix entirely
      -- (it would immediately re-evaluate self-collision/fail again with zero actual
      -- retry ticks elapsed).
      q.collision_retry_deadline = nil
      q.collision_clear_until, q.clear_target, q.collision_clear_left = nil, nil, nil
      return false
    end

    -- BUILDING: wait BUILD_TICKS then place
    if q.state == "building" then
      if game.tick - q.tick_start < BUILD_TICKS then
        return false
      end

      -- Re-check reach (companion may have drifted)
      if u.distance(c.entity.position, q.position) > reach then
        -- a fresh deadline: the first approach's may be long past (independent review);
        -- bounded, so something that keeps pushing her out of reach ends the build
        q.reapproach_count = (q.reapproach_count or 0) + 1
        if q.reapproach_count > MAX_REAPPROACH then
          storage.walking_queues[cid] = nil
          q.failed = "cannot stay within reach of the build target ("
            .. q.position.x
            .. ","
            .. q.position.y
            .. ")"
          q.run_end_tick = game.tick
          q.state = "failed"
          return false
        end
        -- (a collision retry's clearing under way ends here: its walk, mining and target)
        if q.clear then
          clearing.release(cid, c)
          q.clear = nil
        end
        local approach = find_approach_pos(surf, c.entity.position, q.position, reach)
        storage.walking_queues[cid] = { target = approach }
        q.approach = approach
        q.state = "approaching"
        q.escape_checked = nil
        q.last_pos = nil
        q.approach_deadline = u.approach_deadline(c.entity.position, approach)
        return false
      end

      -- COLLISION CHECK (same guard the game applies to a player): create_entity does
      -- NOT reject overlaps, so without this the async build could stack a building on
      -- top of another (observed: output furnace overlapping the drill by one row).
      -- Refuse instead of force-overlapping; the caller verifies via entity presence.
      -- This check already runs IMMEDIATELY before create_entity below (same tick, same
      -- function call, zero movement in between) -- the gap task #35 actually needed
      -- closed was never "check happens too early", it was "check fails once -> give up
      -- immediately, no retry at all" (unlike task_pool.lua's OWN candidates check,
      -- which already retries for 60 ticks -- see that fix, commit 464185f -- this was
      -- the one remaining unprotected collision check task #35's own investigation
      -- found). 2026-07-08, Zdendys: "let the check be immediately before the build,
      -- without any movement" (the check IS already right before the build with no movement -- what
      -- was missing was giving a TRANSIENT collision a chance to clear before failing
      -- the whole task over it). Bounded retry IN PLACE first (same 60-tick budget as
      -- the task_pool.lua candidates fix) -- if STILL blocked once that expires, a
      -- SELF-collision (her own body overlapping the footprint) additionally gets a
      -- bounded step-away-and-retry below (2026-07-13 fix, see step_away_distance's own
      -- docstring) -- superseding the older "no re-approach, no step-away, she's already
      -- within reach and isn't moved here" design, which assumed the collision was
      -- always something else and could never be cleared by an in-place wait alone. A
      -- genuinely permanent OTHER-cause collision still correctly fails, just after a
      -- few retries instead of the very first check, exactly as before.
      -- HER OWN BODY on the footprint: she steps off it first (step_off_footprint) --
      -- no collision retry, no clearing and no way-out check while she is the blocker;
      -- after MAX_SELF_COLLISION_STEP_AWAY step-aways that left her on it, the build fails
      -- (not while the collision retry's clearing works: it may walk her across the
      -- footprint to what lies on it -- once it is done, this check comes next)
      if not q.clear and body_collision.blocks(c.entity, q.entity, q.position, q.direction) then
        local count = q.self_collision_step_away_count or 0
        if count < MAX_SELF_COLLISION_STEP_AWAY and step_off_footprint(cid, c, q, surf, true) then
          return false
        end
        local why = count >= MAX_SELF_COLLISION_STEP_AWAY
            and string.format("%d step-away(s) made, she is on it again", count)
          or "no dry step-away spot"
        u.log_error(
          string.format(
            "build queue: %s at (%.1f,%.1f): her own body is on the " .. "footprint, %s (she at (%.1f,%.1f))",
            q.entity,
            q.position.x,
            q.position.y,
            why,
            c.entity.position.x,
            c.entity.position.y
          ),
          "build_queue"
        )
        q.failed = string.format(
          "Cannot place (collision): her own body, %s, %s at (%.1f,%.1f)",
          why,
          q.entity,
          q.position.x,
          q.position.y
        )
        q.run_end_tick = game.tick
        q.state = "failed"
        return false
      end
      -- KEEP THE WAY OUT (factorio-ai game rule 93, escape.lua): a piece that would close
      -- her in the build is placed from a spot that keeps her way out -- she walks there
      -- first (at most MAX_ESCAPE_MOVES times, then the build fails, logged)
      local b = q.escape_bounds
        or escape.bounds(nil, {
          body_collision.box_at(prototypes.entity[q.entity], q.position, q.direction),
        })
      -- (once per placement attempt -- not again on every collision-retry tick)
      if not q.escape_checked and escape.traps(c.entity, q.entity, q.position, q.direction, b) then
        q.escape_moves = (q.escape_moves or 0) + 1
        local spot = q.escape_moves <= MAX_ESCAPE_MOVES
          and escape.safe_spot(c.entity, q.entity, q.position, q.direction, b, reach)
        if spot then
          -- (she walks there step by step herself: the walker stops up to 2 tiles short, and
          -- the spot may be one tile across the closing gap)
          storage.walking_queues[cid] = nil
          q.step_away_target = spot
          q.state = "escaping"
          q.step_away_deadline = u.approach_deadline(c.entity.position, spot)
          return false
        end
        local why = q.escape_moves > MAX_ESCAPE_MOVES
            and (MAX_ESCAPE_MOVES .. " move(s) made, still closed in")
          or (escape.last_miss or "no spot found")
        u.log_error(
          string.format(
            "build queue: %s at (%.1f,%.1f) would close her in the build "
              .. "and no spot within reach keeps her way out (%s)",
            q.entity,
            q.position.x,
            q.position.y,
            why
          ),
          "build_queue"
        )
        q.failed = "would close her in: no spot within reach keeps her way out (" .. why .. ")"
        q.run_end_tick = game.tick
        q.state = "failed"
        return false
      end
      q.escape_checked = true
      if
        not surf.can_place_entity {
          name = q.entity,
          position = q.position,
          direction = q.direction,
          force = c.entity.force,
          mirror = q.mirror,
        }
      then
        q.collision_retry_deadline = q.collision_retry_deadline or (game.tick + 60)
        if game.tick < q.collision_retry_deadline then
          -- Re-sweep the footprint on every retry tick (2026-07-27), not just once
          -- during the earlier CLEARING state -- a dropped item can reappear on the
          -- same tile between retries (e.g. a full-inventory mine dropping the
          -- excess right back where it was picked up), and a passive wait alone
          -- would never clear it before the 60-tick budget runs out.
          q.clear_skip = q.clear_skip or {}
          q.clear = q.clear or { skip = q.clear_skip }
          -- (she is still clearing: the window grows by the clearing's own bound of one
          -- target -- clearing.TARGET_TICKS -- for each tree, rock or loose item that lay on
          -- the footprint when the retry began, so a clearing that stays busy ends here)
          if not q.collision_clear_until then
            -- (+1: the first target's start renews the window too)
            q.collision_clear_left = clearing.count_on(surf, q.entity, q.position, q.direction) + 1
            q.collision_clear_until = game.tick + clearing.TARGET_TICKS
          elseif q.clear.target ~= q.clear_target and (q.collision_clear_left or 0) > 1 then
            q.collision_clear_left = q.collision_clear_left - 1
            q.collision_clear_until = game.tick + clearing.TARGET_TICKS
          end
          q.clear_target = q.clear.target
          if
            game.tick < q.collision_clear_until
            and clearing.step(cid, c, q.clear, q.entity, q.position, q.direction) == "busy"
          then
            q.collision_retry_deadline = game.tick + 60
            -- (a wait for room in her inventory: bounded by the clearing, not a stall for
            -- the stale backstop -- as in the clearing state)
            if q.clear and q.clear.relief then
              q._stale_ticks = 0
            end
            return false
          end
          clearing.release(cid, c) -- (its walk and mining end with it)
          q.escape_checked = nil -- (she may stand elsewhere: the way out again)
          q.clear = nil
          inv_watch.gained(c.entity)
          return false
        end
        clearing.release(cid, c)
        local on_her = body_collision.blocks(c.entity, q.entity, q.position, q.direction)
        -- Diagnostic (2026-07-08, task #35): a bare "Cannot place (collision)" carried
        -- zero forensic info in every prior occurrence -- log what's ACTUALLY at the
        -- target once retries are exhausted, including whether the companion's own
        -- body (collision_box {{-0.2,-0.2},{0.2,0.2}}, verified in base game prototype
        -- data) is the culprit, same "log every retry" lesson as place_pipe()'s own
        -- diagnostic in demonstrator.py. Tile check (2026-07-08, live-caught same
        -- night as this fix): a first live occurrence showed NO entity/companion
        -- overlap at all (AABB boxes computed by hand, 0.44-tile gap) --
        -- can_place_entity also rejects unbuildable TILES (water, out-of-map), which
        -- find_entities_filtered can never reveal since tiles aren't entities.
        -- Logging the tile name closes that blind spot.
        -- (the nearby-name dump and the tile check come from the shared u.dump_context())
        -- (the search covers the whole footprint, its corners too)
        local diag = u.dump_context(
          surf,
          q.position,
          { radius = footprint_radius(q.entity), companion = c.entity }
        )
        u.log_error(
          string.format(
            "build queue: Cannot place %s at (%.1f,%.1f) tile=%s after %d ticks of retries "
              .. "(her body on it=%s, step-aways made=%d) -- nearby: %s",
            q.entity,
            q.position.x,
            q.position.y,
            diag.tile,
            game.tick - q.tick_start - BUILD_TICKS,
            tostring(on_her),
            q.self_collision_step_away_count or 0,
            table.concat(diag.nearby, ",")
          ),
          "build_queue"
        )
        -- (what stands there travels with the failure: Python logs it at the task's end)
        q.failed = "Cannot place (collision)"
          .. string.format(
            " %s at (%.1f,%.1f) tile=%s nearby: %s",
            q.entity,
            q.position.x,
            q.position.y,
            diag.tile,
            table.concat(diag.nearby, ","):sub(1, 200)
          )
        q.run_end_tick = game.tick
        q.state = "failed"
        return false
      end

      -- (placeable now while the retry's clearing still works beside the box: it ends)
      if q.clear then
        clearing.release(cid, c)
        q.clear = nil
      end
      -- Re-check the item is STILL in inventory right before placing (it may have been consumed
      -- during the walk -- crafted away / dropped). Never create a building for free.
      local item, item_count = q.item or q.entity, q.item_count or 1
      if c.entity.get_main_inventory().get_item_count(item) < item_count then
        q.failed = "No " .. item .. " in inventory"
        q.run_end_tick = game.tick
        q.state = "failed"
        return false
      end
      local placed = surf.create_entity {
        name = q.entity,
        position = q.position,
        direction = q.direction,
        force = c.entity.force,
        mirror = q.mirror,
        type = q.ug,
      }
      -- an underground belt must stand on the asked side (the item not yet taken)
      if placed and q.ug and placed.belt_to_ground_type ~= q.ug then
        local got = placed.belt_to_ground_type
        placed.destroy()
        q.failed = "underground belt stood as " .. tostring(got) .. ", not " .. q.ug
        q.run_end_tick = game.tick
        q.state = "failed"
        return false
      end
      -- Only keep the building if its real items were consumed; else remove it (no free
      -- build) and give back what was taken.
      local destroyed = false
      if placed then
        local got = c.entity.remove_item { name = item, count = item_count }
        if got < item_count then
          if got > 0 and c.entity.insert { name = item, count = got } < got then
            u.log_error(
              string.format("build queue: %d %s taken for %s not all given back", got, item, q.entity),
              "build_queue"
            )
          end
          placed.destroy()
          destroyed = true
        end
      end
      if not placed then
        q.failed = "create_entity returned nil"
        q.run_end_tick = game.tick
        q.state = "failed"
        return false
      end
      if destroyed then
        q.failed = "item consumed before placement could complete"
        q.run_end_tick = game.tick
        q.state = "failed"
        return false
      end
      -- Capture the REAL post-snap position (2026-07-07, live-caught via task_pool.lua):
      -- create_entity does NOT always place at the exact requested q.position -- Factorio
      -- snaps an entity to its own valid grid alignment (e.g. a 2x2 drill requested at a
      -- 1x1 ore tile's half-tile-centered position (46.5,-185.5) actually landed at
      -- (47,-185), a 0.5-tile shift in both axes). A caller that computes a SECOND
      -- entity's position as an offset from the ORIGINAL requested q.position (not the
      -- real one) can end up overlapping the first entity's real footprint. (placed is
      -- guaranteed valid here -- the destroyed case returned above already.)
      q.placed_position = { x = placed.position.x, y = placed.position.y }
      q.placed_direction = placed.direction
      -- an inserter's filter (0.16.186; commands/inserter_filter.lua)
      if q.filter then
        local why = inserter_filter.apply(placed, q.filter, c.entity)
        if why then
          q.failed = why
          q.run_end_tick = game.tick
          q.state = "failed"
          return false
        end
      end
      -- a splitter's priorities and filter (factorio-ai game rule 96)
      if q.splitter then
        local why = splitter_settings.apply(placed, q.splitter, c.entity)
        if why then
          q.failed = why
          q.run_end_tick = game.tick
          q.state = "failed"
          return false
        end
      end
      -- a chest's role (factorio-ai docs/stores_and_buffers.md stage 1b)
      if q.chest then
        local _, err = chest_roles.set(placed, q.chest.role, q.chest.item, q.chest.at)
        if err then
          u.log_error("build queue: chest role not set on " .. placed.name .. ": " .. err, "build_queue")
        end
      end
      q.run_end_tick = game.tick
      q.state = "done"
      return false
    end

    q.run_end_tick = game.tick
    return true
  end)
end

function M.get_build_status(cid)
  local q = storage.build_queues[cid]
  if not q then
    return { active = false }
  end
  -- Terminal states are consumed HERE (not by tick_build_queues) so the result -- success OR the
  -- failure reason -- survives long enough for a Python poll to actually read it. Previously the
  -- queue was deleted the same tick a failure was detected, so the NEXT poll just saw plain
  -- "active:false" (indistinguishable from success) and place_smart reported a build that never
  -- happened as {"placed": true}.
  if q.state == "done" then
    storage.build_queues[cid] = nil
    return {
      active = false,
      placed = true,
      position = q.placed_position,
      direction = q.placed_direction,
      run_start_tick = q.run_start_tick,
      run_end_tick = q.run_end_tick,
    }
  end
  if q.state == "failed" then
    storage.build_queues[cid] = nil
    return {
      active = false,
      placed = false,
      error = q.failed,
      run_start_tick = q.run_start_tick,
      run_end_tick = q.run_end_tick,
    }
  end
  local progress = 0
  if q.state == "approaching" then
    progress = 10
  elseif q.state == "stepping_away" then
    progress = 55 -- self-collision fix, 2026-07-13
  elseif q.state == "escaping" then
    progress = 55 -- the way out kept (escape.lua)
  elseif q.state == "clearing" then
    progress = 50
  elseif q.state == "building" then
    progress = 60 + math.floor((game.tick - q.tick_start) / BUILD_TICKS * 40)
  end
  return {
    active = true,
    entity = q.entity,
    position = q.position,
    state = q.state,
    progress = progress,
  }
end

return M
