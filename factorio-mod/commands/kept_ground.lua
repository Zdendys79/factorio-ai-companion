-- All ground kept for a later build, with its owners, read in one place.
-- Why: such ground lies in two books -- the reserved tiles (reserved_tiles.lua: a tile has one
-- owner, the hold outlives a run) and the keep-off rectangles (keep_off.lua: they may overlap and
-- end with the run) -- and a search that asks only one of them takes the other's ground.
-- What: look(passes) and owner_at(ground, x, y) for the mod's own searches (the pole routes, the
-- emergency chest); /fac_kept_ground for Python's (CompanionAPI.kept_ground). Each search leaves
-- out the owners whose ground it may take itself.
--
-- /fac_kept_ground [owner ...] -- the ground of every owner but the named ones (the asker's own)
--   -> {tiles = {owner = [[x, y], ...]} (whole tiles), rects = {owner = [[x1, y1, x2, y2], ...]}
--   (the tile centres it covers, inclusive)}; an empty table comes as the JSON {}. The rectangles
--   stay rectangles: a plant's ground is one of them, hundreds of tiles.
local u = require("commands.init")
local reserved_tiles = require("commands.reserved_tiles")
local keep_off = require("commands.keep_off")

local M = {}

local HALF_TILE = 0.5 -- a rectangle of tile centres covers its outer tiles whole

local function nobody()
  return false
end

-- The kept ground a search asks owner_at about: `passes(owner)` tells whose ground the search
-- may take (nil: nobody's). Good for one pass: ground kept after it is not in it.
function M.look(passes)
  passes = passes or nobody
  return { passes = passes, rects = keep_off.rects(passes) }
end

-- Whose kept ground of `ground` (look) the tile of (x, y) is, or nil when it is free to take.
function M.owner_at(ground, x, y)
  local holder = reserved_tiles.owner_at(x, y)
  if holder and not ground.passes(holder) then
    return holder
  end
  for _, kept in ipairs(ground.rects) do
    local r = kept.rect
    if
      x >= r[1] - HALF_TILE
      and x <= r[3] + HALF_TILE
      and y >= r[2] - HALF_TILE
      and y <= r[4] + HALF_TILE
    then
      return kept.owner
    end
  end
  return nil
end

commands.add_command("fac_kept_ground", nil, function(cmd)
  u.safe_command(function()
    local own = {}
    for _, owner in ipairs(u.words(cmd.parameter)) do
      own[owner] = true
    end
    local function passes(owner)
      return own[owner] == true
    end
    local rects = {}
    for _, kept in ipairs(keep_off.rects(passes)) do
      rects[kept.owner] = rects[kept.owner] or {}
      table.insert(rects[kept.owner], kept.rect)
    end
    u.json_response({ tiles = reserved_tiles.by_owner(passes), rects = rects })
  end)
end)

return M
