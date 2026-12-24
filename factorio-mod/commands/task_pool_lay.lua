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
-- its own runs), walk_for (the number of the piece it leads to), approach_deadline,
-- approach_tries, and the record of its no-progress clock (stale: queues_core.advance_stale).

local u = require("commands.init")
local build_area = require("commands.build_area")
local landfill_tile = require("commands.landfill_tile")
local ledger = require("commands.task_pool_ledger")
local clearing = require("commands.clearing")
local piece_place = require("commands.piece_place")
local stand_spot = require("commands.stand_spot")
local lane_check = require("commands.lane_check")
local piece_adopt = require("commands.piece_adopt")
local walks = require("commands.walk")
local walk_path = require("commands.walk_path")
local nest_way = require("commands.walk_nest_way")
local core = require("commands.queues_core")
local step_cause = require("commands.step_cause")
local still_line = require("commands.combat_still_line")

-- place()'s answer while she is still clearing the piece's tile herself (not a failure)
local CLEARING = {}

local M = {}

M.APPROACH_RETRIES = 2 -- fresh walks to a piece before the step fails (as the belt queue)
M.LOOKAHEAD = 8 -- pieces ahead she walks toward while laying (walk_ahead)
-- tiles beyond her reach from which on a walk to a piece is planned round the seen nests and camps:
-- the few steps to a nearer one bring her into no danger she does not lay in already
local PLAN_BEYOND = 5

-- Stop a walk of the lay's own (the step ends or is cancelled, a deadline ran out).
function M.stop_walk(cid, c, active)
  if c and active.clear_state then
    clearing.release(cid, c)
  end -- (mid-clearing)
  if active.walking then
    walks.stop(cid, c and c.entity)
    active.walking = false
  end
end

-- The waypoints of her walk to `aim`, a piece or a spot short of it: planned round the seen nests and camps
-- when it leads far (PLAN_BEYOND), or nil and why no safe way leads there, in
-- words and as its cause (step_cause.lua).
local function way_to(c, aim)
  if u.distance(c.entity.position, aim) <= (c.entity.build_distance or 10) + PLAN_BEYOND then
    return {}
  end
  return nest_way.plan(c.entity, aim)
end

-- Start a walk of the lay's own toward `aim` for the piece `number` (the walker takes her to ground she
-- can stand on beside it: stand_spot.fix_goal). Its length, or nil, why no safe way leads there and
-- that cause (no walk started).
local function start_walk(cid, c, active, aim, number)
  local ways, refused, cause = way_to(c, aim)
  if not ways then
    return nil, refused, cause
  end
  walks.set(cid, nest_way.routed(ways, { target = aim }), "pool lay")
  active.walking, active.walk_for = true, number
  return walks.way_length(c.entity.position, ways, aim)
end

-- Why the walk to the piece `number` is over before its deadline, or nil: no route leads to it
-- (walk_path.no_route). A walk toward another piece (walk_ahead) that finds none only ends: the
-- piece she needs now gets a walk of its own.
local function no_route(cid, c, active, number)
  local why = active.walking and walk_path.no_route(walks.get(cid)) or nil
  if not why then
    return nil
  end
  M.stop_walk(cid, c, active)
  return active.walk_for == number and why or nil
end

-- The spot she walks to for the piece `p`: the piece, or after a try that failed one between her and
-- it, reach - 2 short of it.
local function aim_at(c, active, p, reach)
  local aim = { x = p.x, y = p.y }
  local pos = c.entity.position
  local d = u.distance(pos, aim)
  if (active.approach_tries or 0) == 0 or d == 0 then
    return aim
  end
  local back = math.min(d, math.max(0, reach - 2))
  return { x = aim.x + (pos.x - aim.x) / d * back, y = aim.y + (pos.y - aim.y) / d * back }
end

-- Walk toward the piece `p` out of her reach. Returns nil while walking, or the
-- step's failure reason and its cause: no safe way leads there, or its tries are spent. Its deadline
-- counts from the first walk to this piece (a walk the walker ended short of reach is started again under the
-- same deadline); at the deadline (moved on by the walk's grace), or once no route leads there, a
-- fresh try, APPROACH_RETRIES times (aim_at), then the step fails with the last try's cause.
local function approach(cid, c, active, p, reach, done, total)
  local missing = no_route(cid, c, active, done + 1)
  if missing or (active.approach_deadline and game.tick >= active.approach_deadline + u.walk_grace(cid)) then
    M.stop_walk(cid, c, active)
    active.approach_deadline = nil
    if (active.approach_tries or 0) >= M.APPROACH_RETRIES then
      local last = missing and ": " .. missing or ""
      local text = "cannot reach belt tile (%s,%s)%s -- %d/%d laid before giving up"
      return string.format(text, p.x, p.y, last, done, total)
    end
    active.approach_tries = (active.approach_tries or 0) + 1
  end
  local length, refused, cause
  if not active.walking then
    length, refused, cause = start_walk(cid, c, active, aim_at(c, active, p, reach), done + 1)
    if refused then
      return string.format("%s (%d/%d laid)", refused, done, total), cause
    end
  end
  if not active.approach_deadline then
    active.approach_deadline = u.approach_deadline(c.entity.position, { x = p.x, y = p.y }, length)
  end
  return nil
end

-- Keep her walking along the run while she lays (no stop at each piece: a stop and a
-- fresh walk per piece made a lay slower than the belt queue, live): with no walk of
-- its own running, one toward the piece LOOKAHEAD ahead, once that piece is farther
-- than reach - 2. No deadline of its own -- the no-progress check covers it, and a
-- piece out of reach gets approach's, as does the refusal of one no safe way leads to.
local function walk_ahead(cid, c, active, step, done)
  if active.walking then
    return
  end
  local number = math.min(#step.pieces, done + M.LOOKAHEAD)
  local q = step.pieces[number]
  local reach = c.entity.build_distance or 10
  if q and u.distance(c.entity.position, { x = q.x, y = q.y }) > reach - 2 then
    start_walk(cid, c, active, { x = q.x, y = q.y }, number)
  end
end

-- The failure of a run whose pieces ran out, in words and as its cause.
local function out_of(item, done, total)
  return string.format("Out of %s mid-build (%d/%d placed)", item, done, total),
    step_cause.short(item, total - done)
end

-- Fill the tile under the tile piece `p` (Step above) where she stands within reach.
-- Returns nil when it is ground (filled now: its item used, its reservation consumed;
-- or no water there any more: nothing used, its reservation let go), or the failure
-- reason (out_of's with its cause).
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
    return out_of(p.entity, done, total)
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
-- adopted), or the failure reason and its cause (nil: none known).
local function place(cid, c, t, p, done, total, st)
  if p.tile then
    return place_tile(c, t, p, done, total)
  end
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
  if c.entity.get_main_inventory().get_item_count(p.entity) < 1 then
    return out_of(p.entity, done, total)
  end
  local placed, why, cause = piece_place.put(c.entity, {
    name = p.entity,
    position = pos,
    direction = dir,
    type = p.ug,
  }, p.entity, 1)
  if not placed then
    return why, cause
  end
  ledger.put_down(t, placed)
  return nil
end

-- Whether the lay made no progress for the queues' own limit (queues_core.advance_stale). Its
-- progress is what she holds AND the pieces laid, both in the key: a walk through a forest brings
-- wood, a piece adopted costs no item, and a sum of the two would not change when a piece is laid.
local function stalled(c, active, laid)
  local held = c.entity.get_main_inventory().get_item_count()
  active.stale = active.stale or {}
  core.advance_stale(active.stale, held .. ":" .. laid, c.entity.position)
  return active.stale._stale_ticks >= core.UNIVERSAL_STALE_TICKS
end

-- What held a stalled lay, for its failure: where she stands, the piece `p` she needs now and how far off
-- it is, her walk (its goal, setter, route and steering: combat_still_line.walk_of).
local function stall_text(cid, c, active, p, done, total)
  local at = c.entity.position
  local text = "lay made no progress for %d ticks (%d/%d laid): she stands at (%.1f,%.1f), the next piece %s "
    .. "at (%.1f,%.1f) is %.1f tiles off, %s"
  return string.format(text, active.stale._stale_ticks, done, total, at.x, at.y, p.entity, p.x, p.y,
    u.distance(at, p), still_line.walk_of(cid))
end

-- A walk the walker ended (arrived or given up) is no walk of hers any more; the reason it
-- ended with no spot to stop on near its goal, or nil.
local function walk_ended(cid, active)
  if not active.walking or walks.get(cid) then
    return nil
  end
  active.walking = false
  return stand_spot.no_stand_of(cid)
end

-- Why: the clearing of a piece's tile walks her itself, and the end of that walk is none of the lay's
-- (walk_ended). What: the lay's walk is over once another job's walk has taken its place.
local function note_taken_over(cid, active)
  local running = walks.get(cid)
  if running and running.by ~= "pool lay" then
    active.walking = false
  end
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

-- One pass of a lay step (task_pool.lua M.tick, state "laying"). Returns "running",
-- "done", or nil, the failure reason and its cause (nil: none known).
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
    local why = stall_text(cid, c, active, p, done, total) -- (read before her walk is stopped)
    M.stop_walk(cid, c, active)
    return nil, why
  end
  local no_stand = walk_ended(cid, active)
  if no_stand then
    return nil, string.format("%s (%d/%d laid)", no_stand, done, total)
  end
  local reach = c.entity.build_distance or 10
  if u.distance(c.entity.position, { x = p.x, y = p.y }) > reach then
    local why, cause = approach(cid, c, active, p, reach, done, total)
    if why then
      return nil, why, cause
    end
    return "running"
  end
  local refused = lane_refused(cid, c, active, step, done)
  if refused then
    return nil, refused
  end
  active.clear_state = active.clear_state or {}
  local why, cause = place(cid, c, t, p, done, total, active.clear_state)
  if why == CLEARING then
    note_taken_over(cid, active)
    active.stale = nil -- (mining a tree is progress: no stall meanwhile)
    return "running"
  end
  if why then
    M.stop_walk(cid, c, active)
    return nil, why, cause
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
