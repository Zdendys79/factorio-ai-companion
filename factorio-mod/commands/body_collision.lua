-- Whether her own body stands in a build's way: the character's collision box overlaps the
-- entity's collision box and their collision masks share a layer. A pure read of the
-- prototypes -- nothing is moved to find out (she steps aside only when this says so).
local M = {}

-- Whether two collision masks collide: they share a layer.
local function share_layer(a, b)
  for layer in pairs(a.layers or {}) do
    if b.layers and b.layers[layer] then
      return true
    end
  end
  return false
end

M.share_layer = share_layer

-- The entity's collision box on `position`, turned by the build direction.
local function box_at(proto, position, direction)
  local bb = proto.collision_box
  local x1, y1, x2, y2 = bb.left_top.x, bb.left_top.y, bb.right_bottom.x, bb.right_bottom.y
  for _ = 1, math.floor((direction or 0) / 4 + 0.5) % 4 do
    x1, y1, x2, y2 = -y1, x1, -y2, x2
  end
  return position.x + math.min(x1, x2),
    position.y + math.min(y1, y2),
    position.x + math.max(x1, x2),
    position.y + math.max(y1, y2)
end

M.box_at = box_at

-- Whether an `entity_name` stands in a character's way at all (their collision masks share
-- a layer: a building does, a belt or a pipe-to-ground's hidden span does not).
function M.blocks_characters(character, entity_name)
  local proto = prototypes.entity[entity_name]
  return proto ~= nil
    and proto.collision_box ~= nil
    and share_layer(proto.collision_mask, character.prototype.collision_mask)
end

-- @param character LuaEntity her body
-- @param margin number|nil tiles kept free round the footprint (nil: none)
-- @return boolean true when an `entity_name` built at `position` would overlap it or lie
--   within the margin of it
function M.blocks(character, entity_name, position, direction, margin)
  local proto = prototypes.entity[entity_name]
  if not proto or not proto.collision_box then
    return false
  end
  if not share_layer(proto.collision_mask, character.prototype.collision_mask) then
    return false
  end
  local ax1, ay1, ax2, ay2 = box_at(proto, position, direction)
  local bb, off = character.bounding_box, margin or 0
  return ax1 - off < bb.right_bottom.x
    and bb.left_top.x < ax2 + off
    and ay1 - off < bb.right_bottom.y
    and bb.left_top.y < ay2 + off
end

return M
