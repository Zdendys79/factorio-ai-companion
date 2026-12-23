-- The text keys of places on the map, one format for every book.
--
-- Why: the books keep places by such a key and read each other's (a store left out by one part of
-- the upkeep is looked up by another's fetch), and saved games hold them: a second format would
-- silently match nothing. It requires no module, so every module may ask it.
-- What:
-- - pos_key(position): the key of an entity's centre or a step's place ({x, y}), "x,y" to a tenth
--   of a tile;
-- - chunk_key(x, y): the key of the chunk that holds the tile (x, y), "cx,cy".
local M = {}

function M.pos_key(position)
  return string.format("%.1f,%.1f", position.x, position.y)
end

function M.chunk_key(x, y)
  return math.floor(x / 32) .. "," .. math.floor(y / 32)
end

return M
