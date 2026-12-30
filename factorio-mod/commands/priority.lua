-- Nyara's queue priorities (Zdendys's model; factorio-ai docs/architecture_roles.md and
-- docs/companion_task_queue.md).
--
-- A step's effective priority = p ^ (1 / (distance / NEARNESS_SCALE + 1)): standing next to it gives the
-- full p, a far one converges to 1. The scheduler runs the highest, the older task on a
-- tie. Base p by the kind of task (Zdendys: build < relocation < dismantling); the
-- mod's upkeep tasks compute their own p on the same scale (commands/upkeep.lua: log2
-- of the target time over the time a burner's fuel lasts, lowered by a full output).
local M = {}

-- a task's base priority by its kind
M.BASE = { build = 2, relocate = 3, dismantle = 4 }
M.DEFAULT_KIND = "build"
M.TAKE_DOWN_KIND = "dismantle"
-- the highest a build request may be raised to (/fac_task_submit "priority"): just below
-- the plain relocation, so a build ranks below a relocation or a dismantling at equal
-- distance and age (but after one of this rank whose turn is due: task_pool_pick.build_below)
M.BUILD_MAX = 2.9
-- the rank from which a build goes before one half built (half_built.lua): the defence in an attack with
-- the kit of the nest that sends it, the restart of a dead plate and the plant's repair (factorio-ai
-- request_ranks.WAVE_DEAD_KIND, the lowest of them)
M.FIRST_RANK = 2.88
-- the mod's own upkeep tasks (commands/upkeep.lua): their priority is computed (the
-- time a burner's fuel lasts, its output's fill) and kept up to date by the upkeep
M.UPKEEP_KIND = "upkeep"
-- what an upkeep chore's comes_first names (upkeep_need.comes_first): the plant's own fuel
-- (P15), a burner about to go dry (P25), and such a burner while a dead plate's restart is open that
-- it does not feed (restart_fires.gives_way)
M.FIRST_PLANT = "plant"
M.FIRST_DRY = "dry"
M.FIRST_DRY_YIELDS = "dry_yields"

-- how long a build of hers lets nearer work of a lower rank go first (some walks across the base): work near
-- her is done together (factorio-ai P2) till then, never a stream of it for good (P25); so long at most, too,
-- the fuel trips wait for the unit she is at (upkeep_fetch.between_pieces)
M.PATIENCE_TICKS = 3600

-- The base priority of a task kind (nil for an unknown kind).
-- @param kind string|nil
-- @return number|nil
function M.base(kind)
  return M.BASE[kind or M.DEFAULT_KIND]
end

-- A build request's own priority, validated and clamped to [BASE.build, BUILD_MAX].
-- @param kind string|nil the task's kind
-- @param p any the requested value
-- @return number|nil the priority; nil and an error text when refused
function M.build_request(kind, p)
  if (kind or M.DEFAULT_KIND) ~= "build" then
    return nil, '"priority" is only for kind "build" tasks'
  end
  if type(p) ~= "number" or p ~= p or p == math.huge or p == -math.huge then
    return nil, '"priority" must be a finite number'
  end
  return math.min(M.BUILD_MAX, math.max(M.BASE.build, p))
end

-- A priority aged: p times log2 of the ticks since `since` (Zdendys: every command and
-- task ages, so one that keeps losing to other steps gains on them (effective_aged also
-- shortens its distance); a fresh
-- one -- under 2 ticks -- counts below p, at most the lowest priority, and is still
-- done when nothing else waits).
-- @param p number the base priority
-- @param since number the tick the task or command was given
-- @return number
function M.aged(p, since)
  local age = math.max(1, game.tick - since)
  return p * math.log(age, 2)
end

-- The most doublings M.doubled counts: only to keep the number finite for the logs' JSON
-- (2^100 lies far beyond every other step's priority).
local MAX_DOUBLINGS = 100

-- A priority that doubles every `doubling_ticks` since `since` (factorio-ai P8: the put-away
-- of her surplus grows exponentially while the surplus lasts, until it wins over every
-- other step).
-- @param p number the priority at `since`
-- @param since number the tick the growth counts from
-- @param doubling_ticks number ticks per doubling
-- @return number
function M.doubled(p, since, doubling_ticks)
  local age = math.max(0, game.tick - since)
  return p * 2 ^ math.min(MAX_DOUBLINGS, age / doubling_ticks)
end

-- A task's aged priority and its age in ticks -- one aging rule a task: a task with
-- `aged_from` carries its own aging in its priority, kept up to date by its submitter
-- (upkeep_surplus: doubled since its surplus rose), its age counted from that tick; any
-- other task is aged by M.aged since its creation, a later stage of a build the controller hands over
-- in stages by the time the earlier ones were in the mod too (`given_tick`, /fac_task_submit "since" --
-- a build begun would else lose its age at each stage, and its last pole to every nearer work).
-- @param t table the task
-- @return number, number
function M.task_aged(t)
  if t.aged_from then
    return t.priority, math.max(0, game.tick - t.aged_from)
  end
  local since = t.given_tick or t.created_tick
  return M.aged(t.priority, since), game.tick - since
end

-- A task's rank for her held items: its base priority (a defence build's above the other builds,
-- factorio-ai src/rl/build_queue.py REQUEST_PRIORITY), else its kind's.
-- @param t table the task
-- @return number
function M.task_rank(t)
  return t.priority
end

-- the ranks of the base's supply and of its growth, bounds beside them (factorio-ai src/rl/request_ranks.py
-- "supply", "iron_covering"): what grows and what feeds it, two ten-thousandths apart
local GROWTH_LOW, GROWTH_HIGH = 2.65345, 2.65375

-- Why: by the last ten-thousandths of a rank she crossed the base for each next build, and most of her time
-- is walking (factorio-ai P25). What: the rank a build of `rank` is taken up by: its own, one and the same
-- for the base's growth and its supply -- of those she ends what she began, then takes the nearest.
function M.turn_of(rank)
  return rank >= GROWTH_LOW and rank <= GROWTH_HIGH and GROWTH_LOW or rank
end

-- The rank the task `t` is taken up by (turn_of).
function M.turn_rank(t)
  return M.turn_of(M.task_rank(t))
end

-- Whether the burners the chore `chore` feeds run dry (chore.dry_tick: upkeep_need.dry_tick)
-- within the steps the task `due` has left, at its own pace so far (its ticks since its submit a
-- step done, its first step's time when none is done).
function M.runs_dry_within(chore, due)
  if not chore.dry_tick then
    return false
  end
  local cursor = due.cursor or 1
  local pace = (game.tick - (due.created_tick or game.tick)) / math.max(1, cursor - 1)
  return chore.dry_tick <= game.tick + pace * (#due.steps - cursor + 1)
end

-- Why: a turret without a magazine guards nothing, and its load of a minute waited behind take-downs and
-- begun builds till the next wave came (factorio-ai P28). What: whether the task `t` loads such a turret
-- (upkeep_turret's fill, `empty` on its insert).
function M.loads_empty(t)
  return t.kind == M.UPKEEP_KIND and t.steps ~= nil and #t.steps > 0 and t.steps[#t.steps].empty == true
end

-- Whether the load of an empty turret goes before the task `t`, no chore: any but the restart of an item
-- nobody makes, the defence in an attack and the plant's repair.
function M.load_before(t)
  local build = (t.kind or M.DEFAULT_KIND) == M.DEFAULT_KIND
  return t.restarts == nil and not (build and M.task_rank(t) >= M.FIRST_RANK)
end

-- The one order of her upkeep chores against a task whose turn is due (/fac_task_turn: it waited
-- for its turn past its submitter's bound; factorio-ai src/rl/power_first.py): first a burner
-- about to go dry (t.comes_first "dry", P25) -- never held, unless it feeds neither the plant nor
-- the open restart of an item nobody makes (t.comes_first "dry_yields"): it goes after that restart
-- (t.restarts: dead_restart.keep), before every other task --; then a task marked over the chores
-- (t.turn_over_chores: P23's power, lab and first research -- the plant's build and repair, the
-- first lab, the coal line that ends her hand-mining for the plant); then the plant's own fuel
-- (t.comes_first "plant", P15) -- served first until such a task's wait reached its bound, one
-- window of her time: past it a hand-mining that cannot keep the boilers up would hold the lab
-- and the coal line, the real remedy, for good -- but once a chore was ended for such a task
-- (due.chore_ended), one whose burners would run dry within the task's steps left (runs_dry_within)
-- goes before its next step: a restart of many steps would end the boilers' fuelling at each turn
-- until the power failed -- that trip alone, her other chores stay below the task; then by base
-- priority (task_rank). Whether `chore` is an upkeep chore
-- that goes below the due task `due`, and why not when it does not: the one judge of it, its
-- reason told to the task's submitter (task_pool_pick.mark_turn_due).
-- @param chore table the chore's task
-- @param due table the task whose turn is due
-- @return boolean, string|nil, boolean|nil whether it goes below; when it does not, the reason and
--   whether it goes first for this one trip only (the task's turn is given all the same)
function M.chore_below(chore, due)
  if chore.kind ~= M.UPKEEP_KIND then
    return false, "is no upkeep chore"
  end
  if M.loads_empty(chore) and M.load_before(due) then
    return false, "loads an empty turret", true
  end
  local first, over = chore.comes_first, due.turn_over_chores == true
  local yields = first == M.FIRST_DRY_YIELDS and over and due.restarts ~= nil
  if yields then
    return true
  end
  if first == M.FIRST_DRY or first == M.FIRST_DRY_YIELDS then
    return false, "is fuel that comes first (a burner about to go dry)"
  end
  if over then
    if due.chore_ended and M.runs_dry_within(chore, due) then
      return false, "feeds burners that would run dry within the task's steps left", true
    end
    return true
  end
  if first then
    return false, "is the plant's own fuel, first but for power, the lab, its coal line and a restart"
  end
  local rank = M.task_rank(chore)
  if rank >= M.task_rank(due) then
    return false, string.format("ranks %g, not below it", rank)
  end
  return true
end

-- Tiles that count as one unit of distance in the nearness root (Zdendys: the nearness was too
-- strong: a task 100 tiles away lost to every near one whatever its age). With 25 a step 25 tiles
-- away has the root 1/2, 100 tiles away 1/5 (was 1/26 and 1/101).
M.NEARNESS_SCALE = 25

-- A priority raised by nearness.
-- @param p number the priority (>= 1; below 1 the formula inverts -- clamped)
-- @param distance number tiles to where the step acts (0 for an in-place step)
-- @return number
function M.effective(p, distance)
  return math.max(1, p) ^ (1 / ((distance or 0) / M.NEARNESS_SCALE + 1))
end

-- The distance of a step is divided by (1 + age / DISTANCE_AGE_TICKS): a step that keeps losing to
-- nearer ones comes ever closer to winning (Zdendys: the priority of an unfinished task must rise
-- extremely with time). At 600 ticks of age the distance is halved, at 6000 it is an eleventh.
M.DISTANCE_AGE_TICKS = 600

-- A priority raised by nearness, the distance shortened by the step's waiting time.
-- @param p number the (aged) priority
-- @param distance number tiles to where the step acts
-- @param age number|nil ticks since the task was given (nil: fresh)
-- @return number
function M.effective_aged(p, distance, age)
  local shrink = 1 + math.max(0, age or 0) / M.DISTANCE_AGE_TICKS
  return M.effective(p, (distance or 0) / shrink)
end

return M
