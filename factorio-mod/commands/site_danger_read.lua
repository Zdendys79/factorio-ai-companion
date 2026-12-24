-- The danger of a planned site's tiles, read-only (factorio-ai src/rl/guard_ring.py: a guard
-- ring's stretch is never sited where she would build in a danger; P28, P4).
--
-- Why: a site is built over minutes, she stands on it the whole time; the mod keeps the books of
-- what is dangerous (nest_book, roam_book), so the one test of a new site lives here and Python
-- asks it for its candidate tiles.
-- What:
--   /fac_site_danger <margin> <x,y> [<x,y> ...] -> {dangers = {{x, y, why, danger}, ...}, count}: each
--   given tile whose ground within `margin` (0 or more) lies in a danger of a new site
--   (task_pool_hold_refusal.site_dangers: a seen nest's, a camp's, a group's she fled from; `danger`: it
--   as {x, y, kind}, step_cause.source), the tile's centre tested; the safe tiles not listed. The whole
--   band is answered in one step: its tiles are tested only against the dangers that touch its box.
local u = require("commands.init")
local hold_refusal = require("commands.task_pool_hold_refusal")

-- The tiles of the words from the second on and their centres, or nil and the word that is no tile.
local function tiles_of(w)
  local tiles, points = {}, {}
  for i = 2, #w do
    local x, y = w[i]:match("^(-?%d+),(-?%d+)$")
    if not x then
      return nil, w[i]
    end
    tiles[#tiles + 1] = { x = tonumber(x), y = tonumber(y) }
    points[#points + 1] = { x = tiles[#tiles].x + 0.5, y = tiles[#tiles].y + 0.5 }
  end
  return tiles, points
end

commands.add_command("fac_site_danger", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    local margin = tonumber(w[1])
    if not (margin and margin >= 0) then
      u.json_response({ error = "usage: /fac_site_danger <margin> <x,y> [<x,y> ...]" })
      return
    end
    local tiles, points = tiles_of(w)
    if not tiles then
      u.json_response({ error = "not a tile: " .. points })
      return
    end
    local whys, named = hold_refusal.site_dangers(game.surfaces[1].index, points, margin)
    local dangers = {}
    for i, tile in ipairs(tiles) do
      if whys[i] then
        dangers[#dangers + 1] = { x = tile.x, y = tile.y, why = whys[i], danger = named[i] }
      end
    end
    u.json_response({ dangers = dangers, count = #dangers })
  end)
end)
