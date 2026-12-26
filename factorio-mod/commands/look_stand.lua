-- Where a companion stands to see a chunk (factorio-ai docs/second_helper.md, "The scout"; P28).
--
-- Why: the controller sends the scout to look at ground nobody saw, or saw too long ago; only the mod knows
-- the seen map and the dangers, and a look from an unseen place or from within a danger ends in a flight.
-- What:
-- - within(surface, chunk): seen ground free for her, in no known danger, in the chunk {cx, cy} itself, or
--   nil;
-- - toward(surface, chunk, centre): such ground from which she sees that chunk, in the seen chunk nearest to
--   it, of equals the one nearest to `centre`; or nil;
-- - beside(surface, places, reach, centre): the chunks nobody saw within `reach` tiles of one of `places`,
--   each once: {cx, cy, x, y (`toward`'s ground; none: absent)}.
local u = require("commands.init")
local geometry = require("commands.geometry")
local hold_refusal = require("commands.task_pool_hold_refusal")
local seen_map = require("commands.seen_map")

local M = {}

-- tiles round a chunk's middle a stand is looked for in: the ground asked is that seen chunk's own, and she
-- arrives in it
local IN_CHUNK = 12

local function middle_of(cx, cy)
  return { x = cx * 32 + 16, y = cy * 32 + 16 }
end

function M.within(surface, chunk)
  local si, middle = surface.index, middle_of(chunk.cx, chunk.cy)
  local spot = seen_map.is_seen(si, middle.x, middle.y)
    and surface.find_non_colliding_position("character", middle, IN_CHUNK, 1)
  return spot and not hold_refusal.point_danger(si, spot) and spot or nil
end

function M.toward(surface, chunk, centre)
  local best = nil
  for dx = -seen_map.CHARACTER_R, seen_map.CHARACTER_R do
    for dy = -seen_map.CHARACTER_R, seen_map.CHARACTER_R do
      local near = { cx = chunk.cx + dx, cy = chunk.cy + dy }
      local off = math.max(math.abs(dx), math.abs(dy))
      local far = u.distance(middle_of(near.cx, near.cy), centre)
      local nearer = not best or off < best.off or off == best.off and far < best.far
      local spot = nearer and M.within(surface, near)
      if spot then
        best = { off = off, far = far, x = spot.x, y = spot.y }
      end
    end
  end
  return best and { x = best.x, y = best.y }
end

-- Whether the chunk (cx, cy) of `surface` lies within `reach` tiles of `place` and nobody saw it.
local function unseen_at(surface, cx, cy, place, reach)
  local x, y = cx * 32, cy * 32
  local near = geometry.box_gap({ x1 = x, y1 = y, x2 = x + 32, y2 = y + 32 }, place) <= reach
  return near and not seen_map.is_seen(surface.index, x, y) and seen_map.on_map(surface, cx, cy)
end

function M.beside(surface, places, reach, centre)
  local out, told = {}, {}
  for _, place in ipairs(places) do
    for cx = math.floor((place.x - reach) / 32), math.floor((place.x + reach) / 32) do
      for cy = math.floor((place.y - reach) / 32), math.floor((place.y + reach) / 32) do
        local key = cx .. "," .. cy
        if not told[key] and unseen_at(surface, cx, cy, place, reach) then
          local spot = M.toward(surface, { cx = cx, cy = cy }, centre) or {}
          told[key] = true
          out[#out + 1] = { cx = cx, cy = cy, x = spot.x, y = spot.y }
        end
      end
    end
  end
  return out
end

return M
