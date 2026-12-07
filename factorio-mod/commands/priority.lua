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
M.BASE = {build = 2, relocate = 3, dismantle = 4}
M.DEFAULT_KIND = "build"
-- the highest a build request may be raised to (/fac_task_submit "priority"): just below
-- the plain relocation, so a build ranks below a relocation or a dismantling at equal
-- distance and age
M.BUILD_MAX = 2.9
-- the mod's own upkeep tasks (commands/upkeep.lua): their priority is computed (the
-- time a burner's fuel lasts, its output's fill) and kept up to date by the upkeep
M.UPKEEP_KIND = "upkeep"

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
    return nil, "\"priority\" is only for kind \"build\" tasks"
  end
  if type(p) ~= "number" or p ~= p or p == math.huge or p == -math.huge then
    return nil, "\"priority\" must be a finite number"
  end
  return math.min(M.BUILD_MAX, math.max(M.BASE.build, p))
end

-- A priority aged: p times log2 of the ticks since `since` (Zdendys: every command and
-- task ages, so one that keeps losing to other steps gains on them (effective_aged also
-- shortens its distance); a fresh
-- one -- under 2 ticks -- counts below p, at most the lowest priority, and is still
-- done when nothing else waits). A nil `since` (a task from an older save) counts as
-- fresh.
-- @param p number the base priority
-- @param since number|nil the tick the task or command was given
-- @return number
function M.aged(p, since)
  local age = math.max(1, game.tick - (since or game.tick))
  return p * math.log(age, 2)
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
