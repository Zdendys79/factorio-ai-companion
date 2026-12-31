-- The build queue's BUILDING state (queues_build.lua): after BUILD_TICKS in reach, the
-- piece is placed -- her body off its footprint, her way out kept, a transient collision
-- given a bounded retry with its footprint cleared, the item spent and the piece's
-- settings applied.
local u = require("commands.init")
local inserter_filter = require("commands.inserter_filter")
local splitter_settings = require("commands.splitter_settings")
local chest_roles = require("commands.chest_roles")
local clearing = require("commands.clearing")
local job_release = require("commands.job_release")
local body_collision = require("commands.body_collision")
local escape = require("commands.escape")
local spots = require("commands.queues_build_spots")
local piece_place = require("commands.piece_place")
local piece_adopt = require("commands.piece_adopt")
local step_cause = require("commands.step_cause")
local make_room = require("commands.make_room")

local M = {}

-- How long a refused placement waits for the one who makes room (ticks): a few tiles' walk, its route
-- asked for first.
local ROOM_TICKS = 300

-- Re-check reach (companion may have drifted): she walks back within it (true), or the
-- build fails after MAX_REAPPROACH re-approaches.
local function drifted_off(cid, c, q, reach)
  if u.distance(c.entity.position, q.position) <= reach then
    return false
  end
  -- a fresh deadline: the first approach's may be long past (independent review);
  -- bounded, so something that keeps pushing her out of reach ends the build
  q.reapproach_count = (q.reapproach_count or 0) + 1
  if q.reapproach_count > spots.MAX_REAPPROACH then
    spots.fail(
      q,
      "cannot stay within reach of the build target (" .. q.position.x .. "," .. q.position.y .. ")",
      step_cause.carried_off(q.position)
    )
    return true
  end
  -- (a collision retry's clearing under way ends here: its walk, mining and target)
  if q.clear then
    job_release.release(cid, c.entity, "build")
    q.clear = nil
  end
  spots.reapproach(cid, c, q, reach)
  return true
end

-- HER OWN BODY on the footprint: she steps off it first (step_off_footprint) --
-- no collision retry, no clearing and no way-out check while she is the blocker;
-- after MAX_SELF_COLLISION_STEP_AWAY step-aways that left her on it, the build fails
-- (not while the collision retry's clearing works: it may walk her across the
-- footprint to what lies on it -- once it is done, this check comes next)
local function own_body_blocks(cid, c, q)
  if q.clear or not body_collision.blocks(c.entity, q.entity, q.position, q.direction) then
    return false
  end
  local count = q.self_collision_step_away_count or 0
  if count < spots.MAX_SELF_COLLISION_STEP_AWAY and spots.step_off_footprint(cid, c, q, true) then
    return true
  end
  local why = count >= spots.MAX_SELF_COLLISION_STEP_AWAY
      and string.format("%d step-away(s) made, she is on it again", count)
    or "no dry step-away spot"
  u.log_error(
    string.format(
      "build queue: %s at (%.1f,%.1f): her own body is on the footprint, %s "
        .. "(she at (%.1f,%.1f); her steps aside ended: %s)",
      q.entity,
      q.position.x,
      q.position.y,
      why,
      c.entity.position.x,
      c.entity.position.y,
      q.step_ends or "none made"
    ),
    "build_queue"
  )
  spots.fail(
    q,
    string.format(
      "Cannot place (collision): her own body, %s, %s at (%.1f,%.1f)",
      why,
      q.entity,
      q.position.x,
      q.position.y
    ),
    step_cause.collision(q.entity, q.position, step_cause.HERS)
  )
  return true
end

-- KEEP THE WAY OUT (factorio-ai game rule 93, escape.lua): a piece that would close
-- her in the build is placed from a spot that keeps her way out -- she walks there
-- first (at most MAX_ESCAPE_MOVES times, then the build fails, logged)
local function closes_her_in(cid, c, q, reach)
  local b = q.escape_bounds
    or escape.bounds(nil, {
      body_collision.box_at(prototypes.entity[q.entity], q.position, q.direction),
    })
  -- (once per placement attempt -- not again on every collision-retry tick)
  if q.escape_checked or not escape.traps(c.entity, q.entity, q.position, q.direction, b) then
    q.escape_checked = true
    return false
  end
  q.escape_moves = (q.escape_moves or 0) + 1
  local spot = q.escape_moves <= spots.MAX_ESCAPE_MOVES
    and escape.safe_spot(c.entity, q.entity, q.position, q.direction, b, reach)
  if spot then
    -- (onto the spot itself: it may be one tile across the closing gap)
    spots.step_to(cid, c, q, spot, "escaping")
    return true
  end
  local why = q.escape_moves > spots.MAX_ESCAPE_MOVES
      and (spots.MAX_ESCAPE_MOVES .. " move(s) made, still closed in")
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
  spots.fail(q, "would close her in: no spot within reach keeps her way out (" .. why .. ")")
  return true
end

-- One tick of the collision retry's clearing of the footprint (within its 60-tick
-- window): she goes on clearing, or the clearing ends and the placement is tried again.
local function retry_clearing(cid, c, q, surf)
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
    q.collision_retry_deadline = math.max(q.collision_retry_deadline, game.tick + 60)
    -- (a wait for room in her inventory: bounded by the clearing, not a stall for
    -- the stale backstop -- as in the clearing state)
    if q.clear and q.clear.relief then
      q._stale_ticks = 0
    end
    return
  end
  job_release.release(cid, c.entity, "build") -- (its walk and mining end with it)
  q.escape_checked = nil -- (she may stand elsewhere: the way out again)
  q.clear = nil
end

-- The collision retries ran out: she steps off a footprint refused for her own body alone (the step-aways of
-- own_body_blocks, one bound for both) and it is tried afresh; else the build fails, what stands there
-- logged with it and sent with the failure, its cause naming a body on the footprint (Python:
-- body_block.py).
local function collision_stays(cid, c, q)
  local spot, cause = piece_place.refused_spot(c.entity, q.entity, q.position, q.direction)
  local step_aways = q.self_collision_step_away_count or 0
  if
    cause.body == step_cause.HERS
    and step_aways < spots.MAX_SELF_COLLISION_STEP_AWAY
    and spots.step_off_footprint(cid, c, q, true)
  then
    log("[ai-companion] build queue: she steps off a refused footprint: " .. spot)
    return
  end
  u.log_error(
    string.format(
      "build queue: Cannot place %s -- after %d ticks of retries, step-aways made=%d",
      spot,
      game.tick - q.tick_start - spots.BUILD_TICKS,
      step_aways
    ),
    "build_queue"
  )
  spots.fail(q, "Cannot place (collision) " .. spot, cause)
end

-- Whether the piece cannot be placed now (a collision): retried in place with its footprint
-- cleared for 60 ticks -- longer while another companion on it makes room (make_room.lua) --, then
-- collision_stays. True when the tick ends. Asked before the placing's own test (piece_place.put),
-- because a passing thing on the footprint is no reason to fail a build.
local function collides(cid, c, q, surf)
  if
    surf.can_place_entity {
      name = q.entity,
      position = q.position,
      direction = q.direction,
      force = c.entity.force,
      mirror = q.mirror,
    }
  then
    return false
  end
  q.collision_retry_deadline = q.collision_retry_deadline or (game.tick + 60)
  if q.room_asked == nil then -- (once a build: one who comes back on it for ever does not hold it)
    q.room_asked = make_room.ask(cid, q)
    if q.room_asked then
      q.collision_retry_deadline = game.tick + ROOM_TICKS
    end
  end
  if game.tick < q.collision_retry_deadline then
    retry_clearing(cid, c, q, surf)
  else
    collision_stays(cid, c, q)
  end
  return true
end

-- The placed piece's settings: an inserter's filter (0.16.186; commands/inserter_filter.lua),
-- a splitter's priorities and filter (factorio-ai game rule 96) -- a failure's reason, or
-- nil; a chest's role (factorio-ai docs/stores_and_buffers.md stage 1b) only logged.
local function apply_settings(c, q, placed)
  if q.filter then
    local why = inserter_filter.apply(placed, q.filter, c.entity)
    if why then
      return why
    end
  end
  if q.splitter then
    local why = splitter_settings.apply(placed, q.splitter, c.entity)
    if why then
      return why
    end
  end
  if q.chest then
    local _, err = chest_roles.apply(placed, q.chest)
    if err then
      u.log_error("build queue: chest role not set on " .. placed.name .. ": " .. err, "build_queue")
    end
  end
  return nil
end

-- The piece placed for her item(s) (they may be gone since the build began: crafted away or
-- dropped on her walk), its real position kept and its settings applied: done or failed.
local function place(cid, c, q)
  -- (placeable now while the retry's clearing still works beside the box: it ends)
  if q.clear then
    job_release.release(cid, c.entity, "build")
    q.clear = nil
  end
  local placed, err, cause = piece_place.put(c.entity, {
    name = q.entity,
    position = q.position,
    direction = q.direction,
    mirror = q.mirror,
    type = q.ug,
  }, q.item or q.entity, q.item_count or 1)
  if not placed then
    spots.fail(q, err, cause)
    return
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
  local why = apply_settings(c, q, placed)
  if why then
    spots.fail(q, why)
    return
  end
  q.run_end_tick = game.tick
  q.state = "done"
end

-- The standing piece taken as the step's own (no item spent: it was spent when it stood), its
-- settings applied as a placed one's: done, or failed for its settings. It is marked adopted:
-- the task did not put it down, so a pick-up after the task fails never takes it.
local function adopt(c, q, placed)
  log(string.format("[ai-companion] build queue: %s at (%.1f,%.1f) stands already, ours -- taken "
    .. "as placed", q.entity, q.position.x, q.position.y))
  q.placed_position = { x = placed.position.x, y = placed.position.y }
  q.placed_direction = placed.direction
  q.adopted = true -- (the task's record marks it: a failed task's pick-up leaves it standing)
  local why = apply_settings(c, q, placed)
  if why then
    spots.fail(q, why)
    return
  end
  q.run_end_tick = game.tick
  q.state = "done"
end

-- BUILDING: wait BUILD_TICKS then place
function M.tick(cid, q, c, surf, reach)
  if game.tick - q.tick_start < spots.BUILD_TICKS then
    return
  end
  if drifted_off(cid, c, q, reach) or own_body_blocks(cid, c, q) then
    return
  end
  local standing, not_taken = piece_adopt.standing(cid, c, q, surf)
  if standing then
    adopt(c, q, standing)
    return
  end
  if not_taken and not q.adopt_told then
    q.adopt_told = true
    log(string.format("[ai-companion] build queue: %s at (%.1f,%.1f) stands already, not taken: %s",
      q.entity, q.position.x, q.position.y, not_taken))
  end
  spots.note_lain(surf, q)
  if closes_her_in(cid, c, q, reach) then
    return
  end
  clearing.take_lying(c.entity, q.entity, q.position, q.direction)
  if collides(cid, c, q, surf) then
    return
  end
  place(cid, c, q)
end

return M
