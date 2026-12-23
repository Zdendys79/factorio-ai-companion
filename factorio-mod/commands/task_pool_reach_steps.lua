-- AI Companion -- the task pool's steps that only need her within reach of a spot: a walk alone
-- ("walk"), a standing building's turn ("rotate"), an inserter's circuit wire ("wire") and a part
-- of the mall's circuit chain ("wire_chain"). The pool walks her to the step's target
-- first (task_pool_dispatch.start_step, its walk deadline and hard bound in
-- task_pool_walk_step.lua); these act once she stands within the step's reach
-- (task_pool_targeting.step_reach). Why: factorio-ai's reactive cycle never waits on her walk
-- (its P21 / B4: nothing waits in the cycle) -- a walk it needs, or a wire set where she stands,
-- is one queued task of the pool instead of a walk Python polls. What she walked for is done by
-- the step itself: once a task ends the pool sends her on, before any second call finds her there.

local targeting = require("commands.task_pool_targeting")
local inserter_circuit = require("commands.inserter_circuit")
local entity_at = require("commands.entity_at")
local u = require("commands.init")

local M = {}

-- {type="walk", x=, y=, reach=R}: she walks to within R tiles of (x, y) (R clamped by
-- task_pool_targeting.step_reach) and nothing more. Result {x, y}: where she stands.
-- @return boolean ok, string|nil err, table|nil result
function M.run_walk(c, t, step)
  local pos = targeting.step_target_pos(t, step)
  if not pos then
    return false, "walk: no target position resolved"
  end
  local at = c.entity.position
  return true, nil, { x = at.x, y = at.y }
end

-- {type="rotate", entity=NAME, x=, y=, dir=0..3, from=0..3|nil}: her force's NAME on (x, y)
-- (entity_at.find, the pick-up's rule: a ruin of it or a neighbour is not it) turned to face `dir`;
-- one that faces it already is done. `from`: the way it faced when its turn was planned -- one that
-- faces another way by now was turned for another build and is left to it. Result {rotated,
-- direction}: read back from the building. "Not found" and "turned otherwise" are read by
-- factorio-ai's rotate_ops.TURN_LOST.
-- @return boolean ok, string|nil err, table|nil result
function M.run_rotate(c, t, step)
  local pos = targeting.step_target_pos(t, step)
  local dir, from = u.dir_map[step.dir or ""], u.dir_map[step.from or ""]
  if not (pos and dir and prototypes.entity[step.entity or ""]) then
    return false, "rotate: a known entity, x, y and a dir 0-3 are needed"
  end
  local standing = entity_at.find(c.entity.surface, step.entity, pos, c.entity.force)
  if not standing then
    return false, "Not found: no " .. step.entity .. " at the target"
  end
  if from and standing.direction ~= from and standing.direction ~= dir then
    return false, "turned otherwise since its plan: it faces " .. tostring(standing.direction)
  end
  standing.direction = dir
  if standing.direction ~= dir then
    return false, "rotate: the " .. standing.name .. " still faces " .. tostring(standing.direction)
  end
  return true, nil, { rotated = standing.name, direction = standing.direction }
end

-- {type="wire", x=, y=, tx=, ty=, signal=NAME, comparator=OP, constant=N, target_type=TYPE|nil}:
-- the inserter nearest (x, y) joined by a green wire to the entity nearest (tx, ty) (of the type
-- `target_type` when given; the pool walks her toward the midpoint of the two until both lie in
-- her reach: task_pool_targeting's "hop") and enabled only while
-- `signal` <comparator> <constant> holds (inserter_circuit.wire). Result {wired, entity, target,
-- target_position, condition}; a failed or unstuck wire fails the step with its own reason.
-- @return boolean ok, string|nil err, table|nil result
function M.run_wire(c, _t, step)
  local ix, iy, tx, ty = tonumber(step.x), tonumber(step.y), tonumber(step.tx), tonumber(step.ty)
  local constant = tonumber(step.constant)
  if not (ix and iy and tx and ty and constant) then
    return false, "wire: x, y, tx, ty and constant must be numbers"
  end
  local r = inserter_circuit.wire(
    c,
    ix,
    iy,
    tx,
    ty,
    step.signal,
    step.comparator,
    constant,
    step.target_type
  )
  if r.error then
    return false, "wire: " .. r.error
  end
  if not r.wired then
    return false, "wire: on the " .. tostring(r.entity) .. ", " .. tostring(r.unstuck)
  end
  return true, nil, r
end

-- {type="wire_chain", x=, y=, reach=R, links={{fx, fy, from_belt, x, y, signal, comparator,
-- constant}, ...}}: a part of the mall's circuit chain laid where she stands -- the pool walks her
-- toward (x, y) until every link's two ends lie within her reach (targeting.in_reach), then
-- lays them (inserter_circuit.chain). Result {wired = n links}; the first link that fails fails
-- the step with its own reason.
-- @return boolean ok, string|nil err, table|nil result
function M.run_wire_chain(c, _t, step)
  if type(step.links) ~= "table" or #step.links == 0 then
    return false, "wire_chain: no links"
  end
  for i, link in ipairs(step.links) do
    if not (tonumber(link.fx) and tonumber(link.fy) and tonumber(link.x) and tonumber(link.y)) then
      return false, "wire_chain: link " .. i .. ": fx, fy, x and y must be numbers"
    end
    if link.signal and not tonumber(link.constant) then
      return false, "wire_chain: link " .. i .. ": a limited link needs a number constant"
    end
  end
  local r = inserter_circuit.chain(c, step.links)
  if r.error then
    return false, "wire_chain: " .. r.error
  end
  return true, nil, r
end

return M
