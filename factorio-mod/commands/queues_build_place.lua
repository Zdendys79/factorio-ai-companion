-- The build queue's BUILDING state (queues_build.lua): after BUILD_TICKS in reach, the
-- piece is placed -- her body off its footprint, her way out kept, a transient collision
-- given a bounded retry with its footprint cleared, the item spent and the piece's
-- settings applied.
local u = require("commands.init")
local inserter_filter = require("commands.inserter_filter")
local splitter_settings = require("commands.splitter_settings")
local chest_roles = require("commands.chest_roles")
local inv_watch = require("commands.inventory_watch")
local clearing = require("commands.clearing")
local body_collision = require("commands.body_collision")
local escape = require("commands.escape")
local spots = require("commands.queues_build_spots")
local base_map = require("commands.base_map")
local piece_adopt = require("commands.piece_adopt")
local walks = require("commands.walk")

local M = {}

-- Re-check reach (companion may have drifted): she walks back within it (true), or the
-- build fails after MAX_REAPPROACH re-approaches.
local function drifted_off(cid, c, q, surf, reach)
  if u.distance(c.entity.position, q.position) <= reach then
    return false
  end
  -- a fresh deadline: the first approach's may be long past (independent review);
  -- bounded, so something that keeps pushing her out of reach ends the build
  q.reapproach_count = (q.reapproach_count or 0) + 1
  if q.reapproach_count > spots.MAX_REAPPROACH then
    walks.stop(cid)
    spots.fail(
      q,
      "cannot stay within reach of the build target (" .. q.position.x .. "," .. q.position.y .. ")"
    )
    return true
  end
  -- (a collision retry's clearing under way ends here: its walk, mining and target)
  if q.clear then
    clearing.release(cid, c)
    q.clear = nil
  end
  spots.reapproach(cid, c, q, surf, reach)
  return true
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
local function own_body_blocks(cid, c, q, surf)
  if q.clear or not body_collision.blocks(c.entity, q.entity, q.position, q.direction) then
    return false
  end
  local count = q.self_collision_step_away_count or 0
  if count < spots.MAX_SELF_COLLISION_STEP_AWAY and spots.step_off_footprint(cid, c, q, surf, true) then
    return true
  end
  local why = count >= spots.MAX_SELF_COLLISION_STEP_AWAY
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
  spots.fail(
    q,
    string.format(
      "Cannot place (collision): her own body, %s, %s at (%.1f,%.1f)",
      why,
      q.entity,
      q.position.x,
      q.position.y
    )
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
    -- (she walks there step by step herself: the walker stops up to 2 tiles short, and
    -- the spot may be one tile across the closing gap)
    walks.stop(cid)
    q.step_away_target = spot
    q.state = "escaping"
    q.step_away_deadline = u.approach_deadline(c.entity.position, spot)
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
    q.collision_retry_deadline = game.tick + 60
    -- (a wait for room in her inventory: bounded by the clearing, not a stall for
    -- the stale backstop -- as in the clearing state)
    if q.clear and q.clear.relief then
      q._stale_ticks = 0
    end
    return
  end
  clearing.release(cid, c) -- (its walk and mining end with it)
  q.escape_checked = nil -- (she may stand elsewhere: the way out again)
  q.clear = nil
  inv_watch.gained(c.entity)
end

-- The collision retries ran out: the build fails, what stands there logged with it.
local function fail_collision(cid, c, q, surf)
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
  -- (the search covers the whole footprint: every entity whose box overlaps it)
  local area = spots.footprint_area(q.entity, q.position)
  local diag = u.dump_context(surf, q.position, { area = area, companion = c.entity })
  u.log_error(
    string.format(
      "build queue: Cannot place %s at (%.1f,%.1f) tile=%s after %d ticks of retries "
        .. "(her body on it=%s, step-aways made=%d) -- nearby: %s",
      q.entity,
      q.position.x,
      q.position.y,
      diag.tile,
      game.tick - q.tick_start - spots.BUILD_TICKS,
      tostring(on_her),
      q.self_collision_step_away_count or 0,
      table.concat(diag.nearby, ",")
    ),
    "build_queue"
  )
  -- (what stands there travels with the failure: Python logs it at the task's end)
  spots.fail(
    q,
    "Cannot place (collision)"
      .. string.format(
        " %s at (%.1f,%.1f) tile=%s body=%s nearby: %s",
        q.entity,
        q.position.x,
        q.position.y,
        diag.tile,
        tostring(on_her),
        table.concat(diag.nearby, ","):sub(1, 200)
      )
  )
end

-- Whether the piece cannot be placed now (a collision): retried in place with its
-- footprint cleared for 60 ticks, then failed. True when the tick ends.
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
  if game.tick < q.collision_retry_deadline then
    retry_clearing(cid, c, q, surf)
  else
    fail_collision(cid, c, q, surf)
  end
  return true
end

-- The piece placed for her item(s): nil and the failure, or the entity (an underground
-- belt on the wrong side, or a piece whose items could not all be taken, destroyed).
local function create(c, q, surf, item, item_count)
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
    return nil, "underground belt stood as " .. tostring(got) .. ", not " .. q.ug
  end
  -- Only keep the building if its real items were consumed; else remove it (no free
  -- build) and give back what was taken.
  if not placed then
    return nil, "create_entity returned nil"
  end
  local got = c.entity.remove_item { name = item, count = item_count }
  if got < item_count then
    if got > 0 and c.entity.insert { name = item, count = got } < got then
      u.log_error(
        string.format("build queue: %d %s taken for %s not all given back", got, item, q.entity),
        "build_queue"
      )
    end
    placed.destroy()
    return nil, "item consumed before placement could complete"
  end
  base_map.add(placed)
  return placed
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
    local _, err = chest_roles.set(placed, q.chest.role, q.chest.item, q.chest.at)
    if err then
      u.log_error("build queue: chest role not set on " .. placed.name .. ": " .. err, "build_queue")
    end
  end
  return nil
end

-- The piece placed (the item re-checked first), its real position kept and its settings
-- applied: done or failed.
local function place(cid, c, q, surf)
  -- (placeable now while the retry's clearing still works beside the box: it ends)
  if q.clear then
    clearing.release(cid, c)
    q.clear = nil
  end
  -- Re-check the item is STILL in inventory right before placing (it may have been consumed
  -- during the walk -- crafted away / dropped). Never create a building for free.
  local item, item_count = q.item or q.entity, q.item_count or 1
  if c.entity.get_main_inventory().get_item_count(item) < item_count then
    spots.fail(q, "No " .. item .. " in inventory")
    return
  end
  local placed, err = create(c, q, surf, item, item_count)
  if not placed then
    spots.fail(q, err)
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
  if drifted_off(cid, c, q, surf, reach) or own_body_blocks(cid, c, q, surf) then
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
  if closes_her_in(cid, c, q, reach) or collides(cid, c, q, surf) then
    return
  end
  place(cid, c, q, surf)
end

return M
