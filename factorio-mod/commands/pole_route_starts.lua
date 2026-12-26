-- AI Companion -- the poles a route search starts from (commands/pole_route.lua).
--
-- Why: a chain hangs on the plant's network, whose poles stand, or on that of a plant still being
-- built: its own small poles come with it, at places known before.
-- What: M.of(surface, search) -- the starts of a search; M.pole_at(surface, x, y) -- the pole that
-- stands at a named spot, or nil.
local u = require("commands.init")
local base_map = require("commands.base_map")
local State = require("commands.pole_route_state")

local M = {}

local SAME_SPOT = 0.6 -- how far from a named spot the centre of its pole may lie

-- Whether a pole has room for one more copper wire (the prototype's limit, read).
local function room(p)
  local c = p.get_wire_connector(defines.wire_connector_id.pole_copper, false)
  return (c and c.connection_count or 0) < (p.prototype.auto_connect_up_to_n_wires or 5)
end

local function start_of(e)
  return {
    e.position.x,
    e.position.y,
    e.prototype.get_max_wire_distance(),
    e.prototype.get_supply_area_distance() or 0,
    room(e),
    e.electric_network_id,
  }
end

-- The pole standing at the spot (x, y) -- the nearest within SAME_SPOT --, or nil.
function M.pole_at(surf, x, y)
  return base_map.nearest(surf, { x = x, y = y }, SAME_SPOT, "electric-pole", game.forces.player)
end

-- `out` with the start of each of `poles` on one of the networks `nets` ({[id] = true}) added.
local function with_poles_on(nets, poles, out)
  for _, p in ipairs(poles) do
    if p.electric_network_id and nets[p.electric_network_id] then
      out[#out + 1] = start_of(p)
    end
  end
  return out
end

-- Why: a chain laid while the plant or another chain is being built hangs on a pole that does not stand
-- yet, and a second one must go on from the first, not beside it. What: `out` with the starts to come
-- added: the places small poles come to (`s.to_come`), and the standing poles of `poles` on a network one
-- of them will be wired to.
local function with_poles_to_come(s, poles, out)
  local small = prototypes.entity["small-electric-pole"]
  local wire, supply = small.get_max_wire_distance(), small.get_supply_area_distance() or 0
  local nets = {}
  for _, at in ipairs(s.to_come or {}) do
    out[#out + 1] = { at[1], at[2], wire, supply, true }
    for _, p in ipairs(poles) do
      local hop = math.min(wire, p.prototype.get_max_wire_distance()) - State.HOP_MARGIN
      if p.electric_network_id and room(p) and u.distance(p.position, { x = at[1], y = at[2] }) <= hop then
        nets[p.electric_network_id] = true
      end
    end
  end
  return with_poles_on(nets, poles, out)
end

-- The poles a route may start from: one named pole (the nearest at that spot), or every
-- pole on a generator's network and those to come (with_poles_to_come). [{x, y, wire, supply, room,
-- network}] -- one without room for a wire may still cover a supply goal itself, it starts no route.
function M.of(surf, s)
  if s.from then
    local pole = M.pole_at(surf, s.from[1], s.from[2])
    return pole and { start_of(pole) } or {}
  end
  local nets = {}
  local player = game.forces.player
  for _, g in ipairs(base_map.find { surface = surf, type = "generator", force = player }) do
    if g.electric_network_id then
      nets[g.electric_network_id] = true
    end
  end
  local poles = base_map.find { surface = surf, type = "electric-pole", force = player }
  return with_poles_to_come(s, poles, with_poles_on(nets, poles, {}))
end

return M
