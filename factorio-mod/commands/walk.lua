-- The one owner of a companion's walk: her walking queue (the walk the walker steers her on,
-- commands/walk_tick.lua) and her walking state (standing, or a step in one direction).
--
-- Why: many jobs send her walking -- a fight, a task's step, a build, a gather, the controller --
-- and only one walk runs at a time. Each asks for its walk here, named, so that every line about a
-- walk tells who set it, and a job that ends stops its own walk only.
-- What:
--   init()                    -- the walks' table made (a new game, an older save)
--   get(cid)                  -- her walk now, nil when none runs
--   set(cid, walk, by)        -- `walk` becomes her walk, set by the job `by` -- and so do the walks
--                                it leads to (then_walk: a way round); returns the table, which
--                                its setter keeps to know its own walk. A walk set again goes
--                                without `by`: it keeps its name
--   is_mine(cid, walk)        -- whether `walk`, or a walk it leads to, is the one that runs (none
--                                kept: no)
--   last(walk)                -- the walk `walk` leads to in the end (itself, when it leads to none)
--   stop(cid, e)              -- whatever walk runs ends
--   drop(cid, walk, e)        -- the walk that runs ends only when it is `walk`
--   stop_of(cid, by, e)       -- the walk that runs ends only when the job `by` set it (one without a
--                                name, of an older save, too); whether none runs now
--   step(e, direction)        -- her body steps that way until told otherwise
--   still(e)                  -- her body stands; her walk is left as it is
-- stop, drop and stop_of stand her still when given her character `e`; without it her body is left to the
-- job that steers it next (a step of a fight, of a build), or she is gone.
-- storage.walking_queues[cid] = {target = {x, y} | follow_player = name, by = its setter, ...}: the
-- options of a walk are its readers' (walk_*.lua, stand_spot.lua). Two of them say how it ends
-- (walk_end.lua): `controller` -- the controller's own walk (move.lua alone sets it), its end told to
-- the controller; `giveup_enabled` -- it is given up quickly once she covers no ground.
-- This module requires nothing: every setter of a walk requires it.
local M = {}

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
  while walk and running do
    if walk == running then
      return true
    end
    walk = walk.then_walk
  end
  return false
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
  if storage.walking_queues then
    storage.walking_queues[cid] = nil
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

function M.stop_of(cid, by, e)
  local walk = M.get(cid)
  if walk and (walk.by == nil or walk.by == by) then
    M.stop(cid, e)
  end
  return M.get(cid) == nil
end

return M
