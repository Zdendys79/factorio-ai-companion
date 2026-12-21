-- The danger of a planned site's tiles, read-only (factorio-ai src/rl/guard_ring.py: a guard
-- ring's stretch is never sited where she would build in a danger; P28, P4).
--
-- Why: a site is built over minutes, she stands on it the whole time; the mod keeps the books of
-- what is dangerous (nest_book, roam_book), so the one test of a new site lives here and Python
-- asks it for its candidate tiles.
-- What:
--   /fac_site_danger <margin> <x,y> [<x,y> ...] -> {dangers = {{x, y, why}, ...}, count}: each
--   given tile whose ground within `margin` lies in a danger of a new site
--   (task_pool_hold_refusal.site_danger: a seen nest's, a camp's, a group's she fled from), the
--   tile's centre tested; the safe tiles not listed; at most MAX_TILES tested a call, the rest
--   listed as not tested (a site is never taken untested).
local u = require("commands.init")
local hold_refusal = require("commands.task_pool_hold_refusal")

local MAX_TILES = 512 -- tiles tested a call (each nine points against every book of danger)

commands.add_command("fac_site_danger", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    local margin = tonumber(w[1])
    if not margin then
      u.json_response({ error = "usage: /fac_site_danger <margin> <x,y> [<x,y> ...]" })
      return
    end
    local si = game.surfaces[1].index
    local dangers = {}
    for i = 2, #w do
      local x, y = w[i]:match("^(-?%d+),(-?%d+)$")
      if not x then
        u.json_response({ error = "not a tile: " .. w[i] })
        return
      end
      x, y = tonumber(x), tonumber(y)
      local why = i - 1 > MAX_TILES and "no test (over the call's limit of tiles)"
        or hold_refusal.site_danger(si, { x = x + 0.5, y = y + 0.5 }, margin)
      if why then
        dangers[#dangers + 1] = { x = x, y = y, why = why }
      end
    end
    u.json_response({ dangers = dangers, count = #dangers })
  end)
end)
