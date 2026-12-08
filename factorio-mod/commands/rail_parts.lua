-- Rails, rail signals and train stops in a build (factorio-ai docs/rail_network.md; game
-- rules 79, 99 (9), 102, 103). They differ from every other piece in three ways: they face
-- sixteen-way directions, a rail is placed by the item "rail" (several for a curved or
-- half-diagonal one, items_to_place_this), and the game makes a rail's real collision box
-- itself (the prototype's is a placeholder), so a rail's footprint is only bounded here.
-- Pure reads of the prototypes -- no game state is touched.

local M = {}

-- the prototype types this module covers (data/base/prototypes/entity/trains.lua)
M.TYPES = {
  ["straight-rail"] = true,
  ["curved-rail-a"] = true,
  ["curved-rail-b"] = true,
  ["half-diagonal-rail"] = true,
  ["rail-signal"] = true,
  ["rail-chain-signal"] = true,
  ["train-stop"] = true,
}

-- the rails among them: a straight or half-diagonal rail turned half round is the same rail
local SYMMETRIC = { ["straight-rail"] = true, ["half-diagonal-rail"] = true }

-- defines.direction by its sixteen-way index 0-15 (north first, clockwise)
local DIR16_NAMES = {
  "north",
  "northnortheast",
  "northeast",
  "eastnortheast",
  "east",
  "eastsoutheast",
  "southeast",
  "southsoutheast",
  "south",
  "southsouthwest",
  "southwest",
  "westsouthwest",
  "west",
  "westnorthwest",
  "northwest",
  "northnorthwest",
}

-- Whether entity `name` is a rail, a rail signal or a train stop.
function M.is_rail(name)
  local proto = name and prototypes.entity[name]
  return proto ~= nil and M.TYPES[proto.type] == true
end

-- Whether sixteen-way index `d` is a whole number 0-15.
function M.valid_index(d)
  return type(d) == "number" and d == math.floor(d) and d >= 0 and d <= 15
end

-- The defines.direction of sixteen-way index `d` (0-15).
function M.direction(d)
  return defines.direction[DIR16_NAMES[d + 1]]
end

-- The sixteen-way index 0-15 of defines.direction `dir` (nil: 0).
function M.index(dir)
  if dir == nil then
    return 0
  end
  for i, n in ipairs(DIR16_NAMES) do
    if defines.direction[n] == dir then
      return i - 1
    end
  end
  return 0
end

-- Whether a standing entity's direction `have` is the planned `want` (both defines.direction):
-- a straight or half-diagonal rail turned half round is the same rail.
function M.same_direction(name, have, want)
  if have == want then
    return true
  end
  return SYMMETRIC[name] == true and M.index(have) % 8 == M.index(want) % 8
end

-- What a task records of a piece it put down (t.placed: Python picks it up again from it):
-- {entity, x, y}, and a rail, signal or stop's sixteen-way index dir16 (a crossing holds
-- two straight rails at one centre -- the pick-up names which).
function M.record(name, pos, dir)
  local r = { entity = name, x = pos.x, y = pos.y }
  if dir ~= nil and M.is_rail(name) then
    r.dir16 = M.index(dir)
  end
  return r
end

-- The item that places entity `name` and how many of it one placement takes: any entity by
-- its items_to_place_this[1] (a straight rail by one "rail", a curved one by three); an
-- entity no item places by its own name, one (the plan check refuses it before).
function M.item_of(name)
  local proto = name and prototypes.entity[name]
  local items = proto and proto.items_to_place_this
  if items and items[1] then
    return items[1].name, items[1].count or 1
  end
  return name, 1
end

-- The box {x1, y1, x2, y2} that holds entity `name` at its centre `pos` facing sixteen-way
-- index `d`: a cardinal direction turns the prototype's collision box by quarter turns
-- (exact); any other is bounded by the circle round that box (its real shape is the
-- game's own, a curve or a slant inside that circle).
function M.box(name, pos, d)
  local bb = prototypes.entity[name].collision_box
  local x1, y1, x2, y2 = bb.left_top.x, bb.left_top.y, bb.right_bottom.x, bb.right_bottom.y
  if d % 4 == 0 then
    for _ = 1, math.floor(d / 4) % 4 do
      x1, y1, x2, y2 = -y1, x1, -y2, x2
    end
    return pos.x + math.min(x1, x2),
      pos.y + math.min(y1, y2),
      pos.x + math.max(x1, x2),
      pos.y + math.max(y1, y2)
  end
  local hx = math.max(math.abs(x1), math.abs(x2))
  local hy = math.max(math.abs(y1), math.abs(y2))
  local r = math.sqrt(hx * hx + hy * hy)
  return pos.x - r, pos.y - r, pos.x + r, pos.y + r
end

-- The tiles {x, y} (top-left corners) under M.box.
function M.tiles(name, pos, d)
  local x1, y1, x2, y2 = M.box(name, pos, d)
  local out = {}
  for tx = math.floor(x1 + 1e-6), math.ceil(x2 - 1e-6) - 1 do
    for ty = math.floor(y1 + 1e-6), math.ceil(y2 - 1e-6) - 1 do
      out[#out + 1] = { x = tx, y = ty }
    end
  end
  return out
end

return M
