-- The one owner of a companion's walk: her walking queue (the walk the walker steers her on,
-- commands/walk_tick.lua) and her walking state (standing, or a step in one direction).
--
-- Why: many jobs send her walking -- a fight, a task's step, a build, a gather, the controller --
-- and only one walk runs at a time. Each asks for its walk here, named, so that every line about a
-- walk tells who set it, and a job that ends stops its own walks only. A walk whose job ended without
-- stopping it is nobody's: it holds her from every other work for as long as she does not arrive.
-- What:
--   init()                    -- the walks' table made (a new game)
--   get(cid)                  -- her walk now, nil when none runs
--   set(cid, walk, by)        -- `walk` becomes her walk, set by the job `by` -- and so do the walks
--                                it leads to (then_walk: a way round); returns the table, which
--                                its setter keeps to know its own walk. A walk set again goes
--                                without `by`: it keeps its name
--   is_mine(cid, walk)        -- whether the walk that runs is `walk`'s: a leg of the same way, to the same
--                                end (a way round may lead it: walk_nest_way.routed; none kept: no)
--   last(walk)                -- the walk `walk` leads to in the end (itself, when it leads to none)
--   stop(cid, e)              -- whatever walk runs ends
--   drop(cid, walk, e)        -- the walk that runs ends only when it is `walk`
--   stop_of(cid, job, e)      -- the walk that runs ends only when it is one of the job `job` (JOB_OF);
--                                whether none runs now
--   JOB_OF                    -- the job each setter's name belongs to: whatever ends that job stops
--                                them all by it, so a new setter is named here
--   step(e, direction)        -- her body steps that way until told otherwise
--   still(e)                  -- her body stands; her walk is left as it is
--   next_point(points, reached) -- the waypoint of the way `points` she walks to now: those before it
--                                she reached (`reached`(point), her job's test) are dropped, the last
--                                one, the way's end, never
--   way_length(from, points, last) -- the length of the way from `from` through `points`, on to `last`
--                                when one is given
--   moved_since(rec, position, tiles) -- whether she moved: `rec` ({x, y, since}, her job's own record)
--                                is noted anew at `position` when it holds no place yet or one more
--                                than `tiles` from there; else since rec.since she has not moved. How
--                                long that may last, and what follows, is her job's
-- stop, drop and stop_of stand her still when given her character `e`, the felling of what stood in the
-- walk's way (walk_clearing.lua) ended with it; without it her body is left to the job that steers it next
-- (a step of a fight, of a build), or she is gone.
-- storage.walking_queues[cid] = {target = {x, y} | follow_player = name, by = its setter, ...}: the
-- options of a walk are its readers' (walk_*.lua, stand_spot.lua). Two of them say how it ends
-- (walk_end.lua): `controller` -- the controller's own walk (move.lua alone sets it), its end told to
-- the controller; `giveup_enabled` -- it is given up quickly once she covers no ground.
-- Every setter of a walk requires this module: it requires the mod's common helpers and the owner of her
-- mining (which requires nothing) only.
local hand_mining = require("commands.hand_mining")
local u = require("commands.init")

local M = {}

M.JOB_OF = {
  ["pool step"] = "step",
  ["pool lay"] = "step",
  ["pool fetch"] = "step",
  ["build approach"] = "build",
  ["build step-away"] = "build",
  ["gather approach"] = "gather",
  ["clearing"] = "clearing",
  ["step off"] = "stand",
  ["scout spiral"] = "charting",
  ["guard post"] = "charting",
  ["combat flight"] = "fight",
  ["combat errand"] = "fight",
  ["combat aside"] = "fight",
  ["combat fault"] = "fight",
  ["controller move"] = "controller",
  ["controller follow"] = "controller",
}

function M.init()
  storage.walking_queues = storage.walking_queues or {}
end

function M.get(cid)
  return storage.walking_queues and storage.walking_queues[cid]
end

function M.set(cid, walk, by)
  local leg = by and walk
  while leg do
    leg.by = by
    leg = leg.then_walk
  end
  M.init()
  storage.walking_queues[cid] = walk
  return walk
end

function M.is_mine(cid, walk)
  local running = M.get(cid)
  return walk ~= nil and walk ~= false and running ~= nil and M.last(walk) == M.last(running)
end

function M.last(walk)
  while walk.then_walk do
    walk = walk.then_walk
  end
  return walk
end

function M.still(e)
  e.walking_state = { walking = false }
end

function M.step(e, direction)
  e.walking_state = { walking = true, direction = direction }
end

function M.stop(cid, e)
  local walk = M.get(cid)
  if walk then
    storage.walking_queues[cid] = nil
  end
  if walk and walk.clearing_target and e then
    hand_mining.stop(cid, e)
  end
  if e then
    M.still(e)
  end
end

function M.drop(cid, walk, e)
  if M.is_mine(cid, walk) then
    M.stop(cid, e)
  end
end

function M.stop_of(cid, job, e)
  local walk = M.get(cid)
  if walk and job and M.JOB_OF[walk.by or ""] == job then
    M.stop(cid, e)
  end
  return M.get(cid) == nil
end

function M.next_point(points, reached)
  while #points > 1 and reached(points[1]) do
    table.remove(points, 1)
  end
  return points[1]
end

function M.way_length(from, points, last)
  local total, prev = 0, from
  for _, point in ipairs(points) do
    total, prev = total + u.distance(prev, point), point
  end
  return last and total + u.distance(prev, last) or total
end

function M.moved_since(rec, position, tiles)
  if rec.since and u.distance(rec, position) <= tiles then
    return false
  end
  rec.x, rec.y, rec.since = position.x, position.y, game.tick
  return true
end

return M
