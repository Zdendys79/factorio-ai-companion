-- AI Companion -- task pool step targeting + readiness (2026-07-19 size-refactor
-- split out of task_pool.lua). Verbatim move -- see task_pool.lua's own header
-- comment block for the full step-vocabulary background these two functions
-- serve (distance-priority scheduling in M.tick/pick_next, which stay in
-- task_pool.lua).

local ledger = require("commands.task_pool_ledger")
local R = require("commands.reservations")

local M = {}

M.WALK_REACH = 2 -- mirrors MINE_ADJACENT_RANGE-class "close enough" used elsewhere
-- tiles kept inside her reach from a wire's far end (where she stops is read in whole ticks)
local HOP_MARGIN = 0.5
-- a wire step's walk reach is never less than this (a tile centre always lies within it of
-- the hop's middle); a hop that would need less is too long for one stop -- the planner splits it
-- (factorio-ai sushi_wires), the wire step fails with its own out-of-reach reason
local HOP_MIN_REACH = 1

-- The steps that act on an entity from where she stands: within the character's own
-- reach (prototype: build_distance 10, reach_distance 10 -- Zdendys: building, taking,
-- filling and emptying all reach 10 tiles) she need not come closer. A walk to within
-- WALK_REACH of an enclosed burner's centre never arrived (a smoke: an upkeep fuel step
-- timed out 8 times with her 2.5 tiles from the furnace). A place step's own build
-- queue approaches to build_distance itself (queues_build.find_approach_pos).
-- set_position (it only sets ctx.px/py) and read_drop_position (it only reads a
-- drill's drop_position) need no walk at all (independent review: with x/y they still
-- walked her to within 2 tiles of a boxed-in drill -- the same timeout).
local REACH_KIND = {
  place = "build",
  lay = "build",
  fuel = "reach",
  remove = "reach",
  insert = "reach",
  set_recipe = "reach",
  take = "reach",
  fill = "reach",
  take_out = "reach",
  take_belt = "reach",
  module_swap = "reach",
  replace = "build",
  swap_belt = "build",
  wire = "hop",
  wire_chain = "own",
  walk = "own",
  set_position = "none",
  read_drop_position = "none",
}

-- A walk step's own reach: its `reach` (WALK_REACH when not a number), at least WALK_REACH /
-- 4 and at most her reach distance -- a walk ends within the reach she acts from.
local function own_reach(entity, step)
  local reach = tonumber(step.reach) or M.WALK_REACH
  return math.max(M.WALK_REACH / 4, math.min(reach, entity.reach_distance or 10))
end

-- A wire step's two ends (the inserter at x, y and its target at tx, ty): she walks toward
-- their midpoint until both lie within her reach -- never to a fixed distance of one end, which
-- left a far-side target beyond it.
local function hop(step)
  local tx, ty = tonumber(step.tx), tonumber(step.ty)
  if not (tx and ty and tonumber(step.x) and tonumber(step.y)) then
    return nil
  end
  local mx, my = (step.x + tx) / 2, (step.y + ty) / 2
  return { x = mx, y = my }, math.sqrt((step.x - tx) ^ 2 + (step.y - ty) ^ 2) / 2
end

-- The distance within which `step` acts without walking closer: the character's
-- build / reach distance for the steps above, no limit for the two data steps, a walk
-- step's own reach, WALK_REACH for every other step.
-- @param entity LuaEntity the companion's character
-- @param step table the task step
-- @return number tiles
function M.step_reach(entity, step)
  local kind = REACH_KIND[step.type]
  if kind == "own" then
    return own_reach(entity, step)
  end
  if kind == "build" then
    return entity.build_distance or 10
  end
  if kind == "hop" then
    local _, half = hop(step)
    return math.max(HOP_MIN_REACH, (entity.reach_distance or 10) - (half or 0) - HOP_MARGIN)
  end
  if kind == "reach" then
    return entity.reach_distance or 10
  end
  if kind == "none" then
    return math.huge
  end
  return M.WALK_REACH
end

-- The positions a wire step acts on -- a wire's inserter and its target, every link's two ends
-- of a wire chain -- or nil for any other step (or one whose ends are not all numbers). Why: a
-- wire is connected from anywhere all its ends lie within her reach (Zdendys), so where she may
-- stand is judged by those ends, never by her distance to one spot (a spot the ground laid since
-- Python read it may have left with no free tile near).
function M.wire_ends(step)
  local pairs_of = {}
  if step.type == "wire" then
    pairs_of = { { step.x, step.y }, { step.tx, step.ty } }
  elseif step.type == "wire_chain" and type(step.links) == "table" then
    for _, link in ipairs(step.links) do
      pairs_of[#pairs_of + 1] = { link.fx, link.fy }
      pairs_of[#pairs_of + 1] = { link.x, link.y }
    end
  end
  if #pairs_of == 0 then
    return nil
  end
  local ends = {}
  for i, xy in ipairs(pairs_of) do
    local x, y = tonumber(xy[1]), tonumber(xy[2])
    if not (x and y) then
      return nil
    end
    ends[i] = { x = x, y = y }
  end
  return ends
end

-- How near every end of a wire step her stand must lie: her reach, the bound the wiring itself
-- checks to each end's entity (inserter_circuit.out_of_reach); where her walk stops round its
-- goal is stand_spot.serves's own margin.
local function wire_reach(entity)
  return entity.reach_distance or 10
end

-- The one answer to where `step` may be done from: whether she acts on it from `at` without
-- walking closer -- a wire step once every end of it lies within her reach of `at`
-- (wire_ends); any other step within its step_reach of `pos`, its target (none: at once).
-- Her walk's goal (stand_spot.fix_goal), her stop on the way (task_pool_walk_step), her step
-- off a belt while acting (stand_spot.step_off) and the act's "Too far" (task_pool_act) all ask it.
function M.in_reach(entity, step, pos, at)
  local ends = M.wire_ends(step)
  if not ends then
    return not pos or math.sqrt((pos.x - at.x) ^ 2 + (pos.y - at.y) ^ 2) <= M.step_reach(entity, step)
  end
  local reach = wire_reach(entity)
  for _, p in ipairs(ends) do
    if math.sqrt((p.x - at.x) ^ 2 + (p.y - at.y) ^ 2) > reach then
      return false
    end
  end
  return true
end

-- How far from the step's target a spot `in_reach` may lie: a wire step's her reach (from its
-- spot among its ends), any other step's step_reach -- the radius a stand is searched in.
function M.stand_radius(entity, step)
  return M.wire_ends(step) and wire_reach(entity) or M.step_reach(entity, step)
end

-- ---- step readiness + target position (for distance-priority scheduling) ----

-- A step's position by its which= ("primary" / "secondary": the task's ctx.px/py or
-- ctx.sx/sy); nil when the step has none.
local function which_pos(t, step)
  -- 2026-07-07, live-caught: "read_drop_position" was missing from this type
  -- list, so its which="primary"/"secondary" never resolved (fell straight
  -- through to `return nil`) -- failed with "no source position resolved" on
  -- its very first live run despite drills placing correctly just before it.
  if
    step.type == "place"
    or step.type == "fuel"
    or step.type == "remove"
    or step.type == "read_drop_position"
  then
    if step.which == "primary" and t.ctx.px then
      return { x = t.ctx.px, y = t.ctx.py }
    end
    if step.which == "secondary" and t.ctx.sx then
      return { x = t.ctx.sx, y = t.ctx.sy }
    end
  end
  return nil
end

-- Returns the world position a given step will act at (nil if the step doesn't
-- need a specific position -- e.g. find_patch/verify_tile run instantly wherever the
-- companion currently stands).
--
-- Absolute x/y (2026-07-07, coal_pair upgrade task): a step MAY specify its own
-- explicit {x=, y=} instead of relying on ctx.px/py or ctx.sx/sy -- lets the
-- PYTHON side precompute a whole multi-entity layout itself (e.g. a drill's
-- known drop_position, queried once and reused for several later steps). Checked FIRST
-- so it overrides which= when both
-- are present (they never should be, but explicit coordinates are the more
-- specific/intentional choice if a step somehow carries both).
function M.step_target_pos(t, step)
  if REACH_KIND[step.type] == "hop" then
    local mid = hop(step)
    if mid then
      return mid
    end
  end
  if step.x and step.y then
    return { x = step.x, y = step.y }
  end
  -- a lay (task_pool_lay.lua): its next piece to lay
  if step.type == "lay" then
    local p = step.pieces and step.pieces[(step.laid or 0) + 1]
    return p and { x = p.x, y = p.y } or nil
  end
  -- candidates (2026-07-07): use the FIRST candidate as the nominal walking/
  -- scheduling target -- they cluster close together (fallback alternatives
  -- for the SAME intended spot), so any one of them is a fine approximation
  -- for "is the companion roughly there yet" even though which candidate actually
  -- gets placed is only resolved once the "acting" state is reached.
  if step.candidates and step.candidates[1] then
    return { x = step.candidates[1].x, y = step.candidates[1].y }
  end
  -- ref (2026-07-07, coal_pair upgrade task): a step MAY target a position saved
  -- earlier in ctx.saved by a "read_drop_position" step (e.g. a drill's engine-
  -- computed, already-rotated drop_position -- see that step's own comment for
  -- why this is queried live instead of reimplementing vector_to_place_result
  -- rotation math on the Python side).
  if step.ref and t.ctx.saved and t.ctx.saved[step.ref] then
    return t.ctx.saved[step.ref]
  end
  return which_pos(t, step)
end

-- Where a task's current step ranks from (the scheduler's distance): its own target;
-- an ensure_item step (it gathers or crafts wherever she is) ranks from the next step
-- that has a target -- where what it gets is delivered (a feed task's furnace; else a
-- far feed counted distance 0, full priority, ahead of every near build -- factorio-ai
-- docs/mod_upkeep_supply.md). nil: no step ahead has a target (distance 0).
function M.rank_pos(t)
  local step = t.steps[t.cursor]
  local pos = M.step_target_pos(t, step)
  if pos or not step or step.type ~= "ensure_item" then
    return pos
  end
  for i = t.cursor + 1, #t.steps do
    local p = M.step_target_pos(t, t.steps[i])
    if p then
      return p
    end
  end
  return nil
end

-- A task's CURRENT step is ready to run if every item consumed by steps UP TO AND
-- INCLUDING the current cursor is already reserved for THIS task -- since 0.16.173 for
-- the place / remove steps; a fuel / insert step by its own unused reservation, see
-- the 0.16.173 paragraph below (2026-07-10,
-- root-caused via live reproduction: get_diag()/task_status() polling of a
-- deliberately-starved, UNCONTESTED single submission -- scripts/
-- repro_starved_upgrade.py-class test -- showed a task sit at cursor=1
-- ('find_existing', which consumes nothing at all) for 60+ real seconds with
-- active_step=nil and every busy_* flag False: genuinely idle, not blocked by
-- ANY other queue or task -- while t.needs showed {coal=10}, a requirement that
-- belongs ONLY to the task's LAST step, 'fuel'). The PREVIOUS version of this
-- function gated readiness on `next(t.needs) == nil` -- t.needs is the WHOLE
-- TASK's aggregate deficit across EVERY step, so a task whose LAST step needs a
-- still-scarce item could never even attempt its FIRST step, no matter how
-- unrelated that first step's own requirements are. Recomputing the deficit for
-- only steps[1..cursor] and comparing against t.reserved (this task's own
-- cumulative claim, monotonically non-decreasing until release_reservations() at
-- completion/failure -- unaffected by this change) lets a task make every bit of
-- progress it genuinely can right now, and block ONLY once it reaches the
-- specific step that needs the still-missing item -- exactly how a real
-- single-threaded worker would behave. This is a DIFFERENT bug from the
-- concurrent-submission race fixed earlier the same day (spatial_bc.py's
-- task_pool_busy / reactive_expert.py's is_task_pool guard, which stops a SECOND
-- task from being submitted while another is active) -- this one reproduces with
-- exactly ONE task submitted, no competing submission at all.
--
-- 0.16.173 (Zdendys's best-effort fills, two reviews): the place / remove steps keep the
-- cumulative rule above (their entities); a fuel / insert step at the cursor is ready
-- when its task's own unused reservation (reserved less consumed) covers its count --
-- the cumulative sums no longer meet once a step put in less than its count, or an
-- optional one used reservation the counts do not include -- and an OPTIONAL one is
-- never held back (it runs with what she holds free, ledger.free_count).
function M.task_ready(t)
  local needed_so_far = ledger.derive_needs(t.steps, t.cursor, "places")
  for item, count in pairs(needed_so_far) do
    if (t.reserved[item] or 0) < count then
      return false
    end
  end
  local step = t.steps[t.cursor]
  if step and (step.type == "fuel" or step.type == "insert") and not step.optional then
    local own = R.own_unused(t, step.item)
    if own < (step.count or 1) then
      return false
    end
  end
  return true
end

return M
