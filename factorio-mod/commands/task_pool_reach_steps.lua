-- AI Companion -- the task pool's steps that only need her within reach of a spot: a walk alone
-- ("walk"), an inserter's circuit wire ("wire") and a part of the mall's circuit chain
-- ("wire_chain"). The pool walks her to the step's target
-- first (task_pool_dispatch.start_step, its walk deadline and hard bound in
-- task_pool_walk_step.lua); these act once she stands within the step's reach
-- (task_pool_targeting.step_reach). Why: factorio-ai's reactive cycle never waits on her walk
-- (its P21 / B4: nothing waits in the cycle) -- a walk it needs, or a wire set where she stands,
-- is one queued task of the pool instead of a walk Python polls.

local targeting = require("commands.task_pool_targeting")
local inserter_circuit = require("commands.inserter_circuit")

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

-- {type="wire", x=, y=, tx=, ty=, signal=NAME, comparator=OP, constant=N, target_type=TYPE|nil}:
-- the inserter nearest (x, y) joined by a green wire to the entity nearest (tx, ty) (of the type
-- `target_type` when given; the pool walks her toward the midpoint of the two until both lie in
-- her reach: task_pool_targeting's "hop") and enabled only while
-- `signal` <comparator> <constant> holds (inserter_circuit.wire: the /fac_inserter_wire
-- command's own act). Result {wired, entity, target, target_position, condition}; a failed or
-- unstuck wire fails the step with its own reason.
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
-- to within R of (x, y) first, every link's two ends within her reach from there
-- (inserter_circuit.chain). Result {wired = n links}; the first link that fails fails the step
-- with its own reason.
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
