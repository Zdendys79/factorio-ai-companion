-- Whether the units a companion watches came on or kept their place (factorio-ai docs/combat.md
-- 3.7; P28; commands/roam_book.lua books what this judges).
--
-- Why: a group that does not come on in its pursuit time is a camp -- avoided, a clearing's target
-- -- and one that does is on its way; one clock and one tolerance answer it for every look, state
-- and wait of hers, so the same units are never a camp to one rule and none to another.
-- What:
-- - watch(cid, units): the units (threat entries) of her look noted: where each has kept its place
--   (within MOVED) and since when, and its run since her last look -- once a look;
-- - run_of(cid, one): the unit's run {x, y} since her last look, nil when that look had it not;
-- - stands(cid, one): whether the unit kept its place (within MOVED) between her last two looks;
-- - stood(cid, part): whether every unit of the knot `part` has kept its place for its pursuit time
--   (its prototype's min_pursue_time): a wave that pauses has not;
-- - heading(cid, part): the mean run per tick {x, y} of a knot on its way -- most of its units ran
--   more than MOVED the way the knot ran: a single runner is not the group --, else nil.
-- storage.threat_near[cid] = {tick, ticks (since the look before), at = {[unit_number] = {x, y,
--   since, run}}}
local u = require("commands.init")
local threat = require("commands.combat_threat")

local M = {}

M.MOVED = 0.5 -- tiles: a smaller change of a place is standing

-- A unit's place now, at `p`, and its run since her last look noted it as `old` (nil: not then).
local function place_of(p, old)
  if not old then
    return { x = p.x, y = p.y, since = game.tick }
  end
  local run = { x = p.x - old.x, y = p.y - old.y }
  if u.distance(old, p) <= M.MOVED then
    return { x = old.x, y = old.y, since = old.since, run = run }
  end
  return { x = p.x, y = p.y, since = game.tick, run = run }
end

function M.watch(cid, units)
  storage.threat_near = storage.threat_near or {}
  local last = storage.threat_near[cid]
  local ticks = last and game.tick - last.tick or 0
  local was = last and ticks <= 2 * threat.LOOK_TICKS and last.at or {}
  local at = {}
  for _, one in ipairs(units) do
    local id = one.entity.unit_number
    if id then
      at[id] = place_of(one.entity.position, was[id])
    end
  end
  storage.threat_near[cid] = { tick = game.tick, ticks = ticks, at = at }
end

-- What her last look noted of the unit `one`, or nil.
local function noted(cid, one)
  local last = storage.threat_near and storage.threat_near[cid]
  return last and last.at[one.entity.unit_number or 0]
end

function M.run_of(cid, one)
  local place = noted(cid, one)
  return place and place.run
end

function M.stands(cid, one)
  local run = M.run_of(cid, one)
  return run ~= nil and u.distance(run, { x = 0, y = 0 }) <= M.MOVED
end

function M.stood(cid, part)
  for _, one in ipairs(part) do
    local place, proto = noted(cid, one), prototypes.entity[one.entity.name]
    if not place or game.tick - place.since < (proto and proto.min_pursue_time or 0) then
      return false
    end
  end
  return #part > 0
end

-- How many of the runs `runs` ({x, y} each) exceed MOVED the way of their sum (dx, dy).
local function runners(runs, dx, dy)
  local along = 0
  for _, run in ipairs(runs) do
    local ran = u.distance(run, { x = 0, y = 0 }) > M.MOVED and run.x * dx + run.y * dy > 0
    along = along + (ran and 1 or 0)
  end
  return along
end

function M.heading(cid, part)
  local last = storage.threat_near and storage.threat_near[cid]
  local ticks = last and last.ticks or 0
  local dx, dy, runs = 0, 0, {}
  for _, one in ipairs(part) do
    local run = M.run_of(cid, one)
    if run then
      runs[#runs + 1] = run
      dx, dy = dx + run.x, dy + run.y
    end
  end
  if ticks <= 0 or runners(runs, dx, dy) * 2 <= #part then
    return nil
  end
  return { x = dx / #runs / ticks, y = dy / #runs / ticks }
end

return M
