-- The build area (factorio-ai P29): every build stands within +-BOUND on both map coordinates --
-- the base and all its mining. Python's site searches keep inside it; this is the last check before a
-- placement, and the belt route search treats the ground outside as blocked.
-- The one exception Python opens (factorio-ai P29, P24: "a pipe to an oil field, should none
-- lie inside"): the oil reach, one rectangle outside the bound from the bound to the field, in
-- which the field's pumpjacks, its pipe with its pumps and the poles powering them may stand. Only
-- the pipe crosses the `strip` tiles next to the bound Python tells with it (the rail corridor's
-- width once the trains' phase has begun, before it none: factorio-ai src/rl/phase5.py).
-- /fac_oil_reach <x1> <y1> <x2> <y2> <wx> <wy> [strip] | get | clear -- set that rectangle (tile
--   coordinates, inclusive) for the well at (wx, wy), read it or clear it -> {open, rect, well}
--   or {cleared} or {error}
local u = require("commands.init")

local M = {}

M.BOUND = 742
-- the kinds the oil reach takes outside the bound
M.REACH_KINDS = {
  pumpjack = true,
  pipe = true,
  ["pipe-to-ground"] = true,
  pump = true,
  ["small-electric-pole"] = true,
  ["medium-electric-pole"] = true,
  ["big-electric-pole"] = true,
}
-- the kinds of the reach that may stand on its strip (crossing it)
local CROSSING = { pipe = true, ["pipe-to-ground"] = true }
-- the outer edge of the rail corridor round the bound: rails standing on it bar her stops (no_stop.lua)
M.RING = M.BOUND + 16
-- the oil reach's rectangle may lie at most this far beyond the bound (Python's bound too)
M.REACH_MAX = 256

-- The oil reach {x1, y1, x2, y2, strip} or nil: none told (a save's from before `strip` has none).
local function reach()
  return storage.oil_reach
end

-- Whether the entity's box (centre `pos`, half sizes hw, hh) lies wholly in the oil reach.
local function in_reach(pos, hw, hh)
  local r = reach()
  return r ~= nil
    and pos.x - hw >= r.x1
    and pos.x + hw <= r.x2 + 1
    and pos.y - hh >= r.y1
    and pos.y + hh <= r.y2 + 1
end

-- Whether the box (centre `pos`, half sizes hw, hh), not wholly inside the bound, touches the
-- reach's strip (it does not lie wholly beyond the strip's outer edge).
local function on_strip(pos, hw, hh)
  local strip = reach().strip or 0
  if strip == 0 then
    return false
  end
  local edge = M.BOUND + strip
  return not (pos.x - hw >= edge or pos.x + hw <= -edge or pos.y - hh >= edge or pos.y + hh <= -edge)
end

-- Whether an entity `name` at its centre `pos` facing `dir` (a defines.direction) would
-- reach outside the build area. An entity the game does not know is judged by its centre.
-- An oil reach's kind wholly inside the oil reach -- off its strip but for a pipe -- is not
-- outside.
function M.outside(name, pos, dir)
  local proto = prototypes.entity[name]
  local hw, hh = 0, 0
  if proto then
    hw, hh = (proto.tile_width or 1) / 2, (proto.tile_height or 1) / 2
    if dir == defines.direction.east or dir == defines.direction.west then
      hw, hh = hh, hw
    end
  end
  if math.abs(pos.x) + hw <= M.BOUND and math.abs(pos.y) + hh <= M.BOUND then
    return false
  end
  return not (M.REACH_KINDS[name] and in_reach(pos, hw, hh) and (CROSSING[name] or not on_strip(pos, hw, hh)))
end

-- Whether an `entity_name` of the companion `c` is the scout's chest for what she gathers on her way:
-- her spiral leads her outside the build area, so her chest has no such bound (P8, scout_surplus.lua).
function M.scouts_chest(c, entity_name)
  return c.role == "scout" and entity_name == "wooden-chest"
end

-- The failure text for a placement outside the build area, or nil inside it.
function M.refusal(name, pos, dir)
  if not M.outside(name, pos, dir) then
    return nil
  end
  return string.format("outside the build area (+-%d): %s at (%s,%s)", M.BOUND, name, pos.x, pos.y)
end

-- Whether the tile with top-left corner (x, y) lies outside the build area.
function M.tile_outside(x, y)
  return x < -M.BOUND or x >= M.BOUND or y < -M.BOUND or y >= M.BOUND
end

-- Set the oil reach to the rectangle (x1, y1)-(x2, y2) for the well at (wx, wy), its `strip`
-- crossed by the pipe alone: it must touch the bound and lie within REACH_MAX beyond it. Returns the
-- reach or nil, error.
function M.set_reach(x1, y1, x2, y2, wx, wy, strip)
  if not (x1 and y1 and x2 and y2) or x1 > x2 or y1 > y2 then
    return nil, "a rectangle is x1 y1 x2 y2 with x1 <= x2, y1 <= y2"
  end
  local far = M.BOUND + M.REACH_MAX
  if math.max(-x1, x2, -y1, y2) > far then
    return nil, string.format("the oil reach lies more than %d tiles beyond the bound", M.REACH_MAX)
  end
  local touches = x1 <= -M.BOUND or x2 >= M.BOUND or y1 <= -M.BOUND or y2 >= M.BOUND
  if not touches then
    return nil, "the oil reach lies inside the bound"
  end
  storage.oil_reach = { x1 = x1, y1 = y1, x2 = x2, y2 = y2, strip = strip }
  storage.oil_reach.well = wx and wy and { wx, wy } or nil
  log(string.format("[ai-companion] build area: the oil reach opened (%d,%d)-(%d,%d)", x1, y1, x2, y2))
  return storage.oil_reach
end

-- The reply of an oil reach (or of none open).
local function reach_reply(r)
  if not r then
    return { open = false }
  end
  return { open = true, rect = { r.x1, r.y1, r.x2, r.y2 }, well = r.well }
end

-- /fac_oil_reach <x1> <y1> <x2> <y2> <wx> <wy> [strip] | get | clear
commands.add_command("fac_oil_reach", nil, function(cmd)
  u.safe_command(function()
    if cmd.parameter == "get" then
      u.json_response(reach_reply(reach()))
      return
    end
    if cmd.parameter == "clear" then
      storage.oil_reach = nil
      u.json_response({ cleared = true })
      return
    end
    local num = "%s+(%-?%d+%.?%d*)"
    local int4 = "^(%-?%d+)%s+(%-?%d+)%s+(%-?%d+)%s+(%-?%d+)"
    local args = u.parse_args(int4 .. num .. num .. "%s*(%d*)$", cmd.parameter)
    local n = {}
    for i = 1, 7 do
      n[i] = tonumber(args[i])
    end
    local r, err = M.set_reach(n[1], n[2], n[3], n[4], n[5], n[6], n[7])
    u.json_response(r and reach_reply(r) or { error = err })
  end)
end)

return M
