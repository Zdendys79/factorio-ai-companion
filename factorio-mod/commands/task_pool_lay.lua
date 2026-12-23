-- AI Companion -- the task pool's "lay" step: a run of belt pieces laid as she walks
-- along (factorio-ai docs/belt_planning.md step 1b). A build plan's pieces each wait
-- BUILD_TICKS after their approach (queues_build.lua); a belt route of 200 pieces would
-- cost 12000 ticks of waits alone. A lay places each piece as soon as its tile is in
-- her build reach, at the task pool's rate (one piece per pass of the pool,
-- on_nth_tick(5)), while she keeps walking along the run (walk_ahead). The pieces, their
-- positions, directions and underground sides are the plan's (Python's); the mod only
-- lays them.
--
-- Step: {type = "lay", pieces = {{entity, x, y, dir = 0-3, ug = "input"|"output"|nil,
--        tile = true|nil, lanes = {left, right, accepts}|nil -- lane_check.lua}, ...}, laid = N
--        (pieces laid so far; nil = 0, set by this module)}. A tile piece (build_plan.lua's
--        landfill, factorio-ai game rule 98 (e): the water under a build filled first) is
--        the item `entity` placed as its tile on the tile under (x, y), only where that tile
--        is water.
-- The task's active step carries the lay's walk: state "laying", walking (a walk of
-- its own runs), approach_deadline, approach_tries, and the no-progress sample
-- (lay_since, lay_pos, lay_inv, lay_laid).

local u = require("commands.init")
local build_area = require("commands.build_area")
local landfill_tile = require("commands.landfill_tile")
local ledger = require("commands.task_pool_ledger")
local clearing = require("commands.clearing")
local base_map = require("commands.base_map")
local stand_spot = require("commands.stand_spot")
local lane_check = require("commands.lane_check")
local piece_adopt = require("commands.piece_adopt")

-- place()'s answer while she is still clearing the piece's tile herself (not a failure)
local CLEARING = {}

local M = {}

M.APPROACH_RETRIES = 2 -- fresh walks to a piece before the step fails (as the belt queue)
M.STALL_TICKS = 600 -- no progress this long fails the step (queues_core's backstop)
M.STALL_MOVE = 5 -- tiles she must move to count as progress (bypass shuffles)
M.LOOKAHEAD = 8 -- pieces ahead she walks toward while laying (walk_ahead)

-- Stop a walk of the lay's own (the step ends or is cancelled, a deadline ran out).
function M.stop_walk(cid, c, active)
  if c and active.clear_state then
    clearing.release(cid, c)
  end -- (mid-clearing)
  if active.walking then
    storage.walking_queues[cid] = nil
    if c then
      c.entity.walking_state = { walking = false }
    end
    active.walking = false
  end
end

-- Start a walk of the lay's own toward `aim` (a free spot for her near it).
local function start_walk(cid, c, active, aim)
  storage.walking_queues[cid] = {
    target = c.entity.surface.find_non_colliding_position("character", aim, 3, 0.5) or aim,
  }
  active.walking = true
end

-- Walk toward the piece `p` out of her reach. Returns nil while walking, or the
-- step's failure reason. Its deadline counts from the first walk to this piece (a walk
-- the walker ended short of reach is started again under the same deadline); at the
-- deadline a fresh try, APPROACH_RETRIES times, aims at a spot between her and the
-- tile, reach - 2 short of it (as the belt queue), then the step fails.
local function approach(cid, c, active, p, reach, done, total)
  if active.approach_deadline and game.tick >= active.approach_deadline then
    M.stop_walk(cid, c, active)
    active.approach_deadline = nil
    if (active.approach_tries or 0) >= M.APPROACH_RETRIES then
      return string.format(
        "cannot reach belt tile (%s,%s) -- %d/%d laid before giving up",
        p.x,
        p.y,
        done,
        total
      )
    end
    active.approach_tries = (active.approach_tries or 0) + 1
  end
  if not active.approach_deadline then
    active.approach_deadline = u.approach_deadline(c.entity.position, { x = p.x, y = p.y })
  end
  if not active.walking then
    local aim = { x = p.x, y = p.y }
    if (active.approach_tries or 0) > 0 then
      local pos = c.entity.position
      local d = u.distance(pos, aim)
      local back = math.min(d, math.max(0, reach - 2))
      if d > 0 then
        aim = { x = aim.x + (pos.x - aim.x) / d * back, y = aim.y + (pos.y - aim.y) / d * back }
      end
    end
    start_walk(cid, c, active, aim)
  end
  return nil
end

-- Keep her walking along the run while she lays (no stop at each piece: a stop and a
-- fresh walk per piece made a lay slower than the belt queue, live): with no walk of
-- its own running, one toward the piece LOOKAHEAD ahead, once that piece is farther
-- than reach - 2. No deadline of its own -- the no-progress check covers it, and a
-- piece out of reach gets approach's.
local function walk_ahead(cid, c, active, step, done)
  if active.walking then
    return
  end
  local q = step.pieces[math.min(#step.pieces, done + M.LOOKAHEAD)]
  local reach = c.entity.build_distance or 10
  if q and u.distance(c.entity.position, { x = q.x, y = q.y }) > reach - 2 then
    start_walk(cid, c, active, { x = q.x, y = q.y })
  end
end

-- Fill the tile under the tile piece `p` (Step above) where she stands within reach.
-- Returns nil when it is ground (filled now: its item used, its reservation consumed;
-- or no water there any more: nothing used, its reservation let go), or the failure
-- reason.
local function place_tile(c, t, p, done, total)
  local surf = c.entity.surface
  local tx, ty = math.floor(p.x), math.floor(p.y)
  if build_area.tile_outside(tx, ty) then
    return string.format("outside the build area (+-%d): %s at (%s,%s)", build_area.BOUND, p.entity, tx, ty)
  end
  local item = prototypes.item[p.entity]
  local result = item and item.place_as_tile_result
  if not result then
    return p.entity .. " places no tile"
  end
  local tile = surf.get_tile(tx, ty)
  if not tile.collides_with("water_tile") then
    -- (ground already: nothing used, its reservation let go)
    ledger.consume(t, p.entity, 1)
    return nil
  end
  if p.entity == landfill_tile.ITEM and not landfill_tile.fillable(tile, result) then
    return string.format("%s cannot fill the %s at (%s,%s)", p.entity, tile.name, tx, ty)
  end
  if c.entity.get_main_inventory().get_item_count(p.entity) < 1 then
    return string.format("Out of %s mid-build (%d/%d placed)", p.entity, done, total)
  end
  -- never a free build: the real item used first, given back if the tile did not take
  if c.entity.remove_item { name = p.entity, count = 1 } < 1 then
    return "item vanished before consuming"
  end
  -- (fish swim off as a player's landfill makes them; anything else on the water --
  -- a building -- keeps the tile water)
  local fish_only = true
  for _, e in pairs(surf.find_entities_filtered { area = { { tx, ty }, { tx + 1, ty + 1 } } }) do
    if e.type ~= "fish" then
      fish_only = false
      break
    end
  end
  surf.set_tiles(
    { { name = result.result.name, position = { tx, ty } } },
    true,
    fish_only or "abort_on_collision",
    true,
    true
  )
  if surf.get_tile(tx, ty).name ~= result.result.name then
    c.entity.insert { name = p.entity, count = 1 }
    return string.format("%s not placed at (%s,%s): something stands on the water", p.entity, tx, ty)
  end
  ledger.consume(t, p.entity, 1)
  return nil
end

-- Whether task `t` holds a record of `e` in its placed list (a piece its resumed try laid,
-- handed to it at its submit: task_resumes.keep).
local function laid_by_own_try(t, e)
  for _, rec in ipairs(t.placed or {}) do
    if rec.entity == e.name and math.abs(rec.x - e.position.x) <= 0.01
      and math.abs(rec.y - e.position.y) <= 0.01 then
      return true
    end
  end
  return false
end

-- Why: a task taken back and resumed lays its plan again over what its earlier try laid; that
-- piece collides with every new try of it. What: the piece standing on `p`'s spot, of its kind,
-- turn and underground side, nobody else's (piece_adopt.standing, the build steps' one rule),
-- that this build's own resumed try laid (its record handed over: laid_by_own_try) taken as
-- laid -- no item spent, its reservation ended; it stays this build's (a failure's pick-up takes
-- it). A piece of any other build or of none is not taken: it collides. Whether it was taken.
local function adopted(cid, c, t, p, pos, dir)
  local q = { entity = p.entity, position = pos, direction = dir, ug = p.ug }
  local standing, not_taken = piece_adopt.standing(cid, c, q, c.entity.surface)
  if standing and not laid_by_own_try(t, standing) then
    standing, not_taken = nil, "no earlier try of this build laid it"
  end
  if not standing then
    if not_taken then
      log(string.format("[ai-companion] lay: %s at (%.1f,%.1f) stands already, not taken: %s",
        p.entity, pos.x, pos.y, not_taken))
    end
    return false
  end
  log(string.format("[ai-companion] lay: %s at (%.1f,%.1f) stands already, laid by this build's "
    .. "earlier try -- taken as laid", p.entity, pos.x, pos.y))
  ledger.consume(t, p.entity, 1)
  return true
end

-- Place the piece `p` where she stands within reach. Returns nil when it stands (its
-- item used, its reservation consumed, recorded in t.placed; or ours standing there already,
-- adopted), or the failure reason.
local function place(cid, c, t, p, done, total, st)
  if p.tile then
    return place_tile(c, t, p, done, total)
  end
  local surf = c.entity.surface
  local inv = c.entity.get_main_inventory()
  local pos = { x = p.x, y = p.y }
  local dir = u.dir_map[p.dir or 0] or defines.direction.north
  local outside = build_area.refusal(p.entity, pos, dir)
  if outside then
    return outside
  end
  if adopted(cid, c, t, p, pos, dir) then
    return nil
  end
  -- (the tile cleared by her, in real time: commands/clearing.lua -- not from afar)
  if clearing.step(cid, c, st, p.entity, pos, dir) == "busy" then
    return CLEARING
  end
  if inv.get_item_count(p.entity) < 1 then
    return string.format("Out of %s mid-build (%d/%d placed)", p.entity, done, total)
  end
  -- (create_entity's type -- the underground side -- is not a can_place_entity field)
  if
    not surf.can_place_entity {
      name = p.entity,
      position = pos,
      direction = dir,
      force = c.entity.force,
    }
  then
    -- (what stands there travels with the failure, as a build step's: its cause is read from it)
    local diag = u.dump_context(surf, pos, { radius = 0.7, companion = c.entity })
    return string.format(
      "Cannot place %s at (%s,%s) tile=%s nearby: %s",
      p.entity,
      p.x,
      p.y,
      diag.tile,
      table.concat(diag.nearby, ","):sub(1, 200)
    )
  end
  local placed = surf.create_entity {
    name = p.entity,
    position = pos,
    direction = dir,
    force = c.entity.force,
    type = p.ug,
  }
  if not placed then
    return "create_entity returned nil"
  end
  if p.ug and placed.belt_to_ground_type ~= p.ug then
    local got = placed.belt_to_ground_type
    placed.destroy()
    return "underground belt stood as " .. tostring(got) .. ", not " .. p.ug
  end
  -- never a free build: the real item used, undone if it is gone
  if c.entity.remove_item { name = p.entity, count = 1 } < 1 then
    placed.destroy()
    return "item vanished before consuming"
  end
  ledger.consume(t, p.entity, 1)
  base_map.add(placed)
  t.placed = t.placed or {}
  t.placed[#t.placed + 1] = { entity = p.entity, x = placed.position.x, y = placed.position.y }
  return nil
end

-- Whether the lay made no progress for STALL_TICKS: her inventory total unchanged, she
-- within STALL_MOVE tiles of the sample's spot and no piece laid (queues_core's
-- backstop rule -- the move threshold because the walker's bypass shuffles reset an
-- exact compare, the inventory because a walk through a forest brings wood).
local function stalled(c, active, laid)
  local inv = c.entity.get_main_inventory().get_item_count()
  local pos = c.entity.position
  if
    not active.lay_since
    or active.lay_laid ~= laid
    or active.lay_inv ~= inv
    or u.distance(pos, active.lay_pos) > M.STALL_MOVE
  then
    active.lay_since, active.lay_laid, active.lay_inv = game.tick, laid, inv
    active.lay_pos = { x = pos.x, y = pos.y }
    return false
  end
  return game.tick - active.lay_since >= M.STALL_TICKS
end

-- One pass of a lay step (task_pool.lua M.tick, state "laying"). Returns "running",
-- "done", or nil and the failure reason.
-- A walk the walker ended (arrived or given up) is no walk of hers any more; the reason it
-- ended with no spot to stop on near its goal, or nil.
local function walk_ended(cid, active)
  if not (active.walking and not storage.walking_queues[cid]) then
    return nil
  end
  active.walking = false
  return stand_spot.no_stand_of(cid)
end

-- The lane check where she places (lane_check.lua): the whole run before its first piece, so
-- a refused run places nothing, then each piece (a belt come ahead of it meanwhile). The
-- failure reason, the refusal kept on the step for the task's status; nil when it passes.
local function lane_refused(cid, c, active, step, done)
  local lane = lane_check.first(c.entity.surface, done == 0 and step.pieces or { step.pieces[done + 1] })
  if not lane then
    return nil
  end
  step.lane_refusal = lane
  M.stop_walk(cid, c, active)
  return lane_check.reason(lane)
end

function M.tick(cid, c, t, step, active)
  -- (a raw /fac_task_submit lay without pieces: refused, not an error in the tick)
  if type(step.pieces) ~= "table" or #step.pieces == 0 then
    M.stop_walk(cid, c, active)
    return nil, "lay step without pieces"
  end
  local total = #step.pieces
  local done = step.laid or 0
  local p = step.pieces[done + 1]
  if not p then
    M.stop_walk(cid, c, active)
    return "done"
  end
  if stalled(c, active, done) then
    M.stop_walk(cid, c, active)
    return nil, string.format("lay made no progress for %d ticks (%d/%d laid)", M.STALL_TICKS, done, total)
  end
  local no_stand = walk_ended(cid, active)
  if no_stand then
    return nil, string.format("%s (%d/%d laid)", no_stand, done, total)
  end
  local reach = c.entity.build_distance or 10
  if u.distance(c.entity.position, { x = p.x, y = p.y }) > reach then
    local why = approach(cid, c, active, p, reach, done, total)
    if why then
      return nil, why
    end
    return "running"
  end
  local refused = lane_refused(cid, c, active, step, done)
  if refused then
    return nil, refused
  end
  active.clear_state = active.clear_state or {}
  local why = place(cid, c, t, p, done, total, active.clear_state)
  if why == CLEARING then
    active.lay_since = nil -- (mining a tree is progress: no stall meanwhile)
    return "running"
  end
  if why then
    M.stop_walk(cid, c, active)
    return nil, why
  end
  active.clear_state = nil
  step.laid = done + 1
  active.approach_tries, active.approach_deadline = nil, nil
  if step.laid >= total then
    M.stop_walk(cid, c, active)
    return "done"
  end
  walk_ahead(cid, c, active, step, step.laid)
  return "running"
end

return M
