-- The cleared radius (factorio-ai docs/base_score.md, "The cleared radius"; P28): how far round the map's
-- centre the companions hold the ground seen and free of enemies -- the main measure of a run.
--
-- Why: only the mod holds what was seen; a measure that read the game itself would tell enemies nobody
-- saw. It reads the books alone: the seen chunks (seen_map), the structures (nest_book), the camps
-- (roam_book) and what of them is gone (cleared_tally).
--
-- /fac_cleared_radius [surface_index] -> {surface, peaceful = true} on a peaceful map, which has no such
--   number, else {surface, peaceful = false, radius (the largest circle round [0, 0] wholly seen with no
--   living enemy known in it), ends_at (what ends it: "unseen", "structure" or "camp"), nearest (the
--   distance of the nearest structure ever seen, living or dead; none: absent), nests, camps =
--   {destroyed, seen} (seen: those that stand and those that ended)}
local u = require("commands.init")
local cleared_tally = require("commands.cleared_tally")
local nest_book = require("commands.nest_book")
local roam_book = require("commands.roam_book")
local seen_map = require("commands.seen_map")

local M = {}

local EVERYWHERE = { x1 = -math.huge, y1 = -math.huge, x2 = math.huge, y2 = math.huge }

-- How far from `centre` the ground of the nearest of the camps `camps` begins (the spread of its units
-- round its middle), or nil.
local function nearest_camp(camps, centre)
  local nearest
  for _, camp in ipairs(camps) do
    local gap = math.max(0, u.distance(camp, centre) - (camp.spread or 0))
    nearest = math.min(nearest or gap, gap)
  end
  return nearest
end

-- The distance of the nearest living enemy known on surface `si` and what it is, or nil.
local function nearest_enemy(structure, camp)
  if camp and camp < (structure or math.huge) then
    return camp, "camp"
  end
  return structure, structure and "structure"
end

function M.read(si)
  local surface = game.surfaces[si]
  if not surface then
    return { error = "no surface " .. si }
  end
  if surface.peaceful_mode then
    return { surface = si, peaceful = true }
  end
  local centre, tally = cleared_tally.CENTRE, cleared_tally.of(si)
  local part = nest_book.closest(si, centre)
  local structure = part and u.distance(centre, part)
  local camps = roam_book.camps_near(si, EVERYWHERE)
  local enemy, kind = nearest_enemy(structure, nearest_camp(camps, centre))
  local radius = seen_map.seen_radius(si, centre, enemy)
  return {
    surface = si,
    peaceful = false,
    radius = radius,
    ends_at = radius == enemy and kind or "unseen",
    nearest = tally.nearest and math.min(tally.nearest, structure or math.huge) or structure,
    nests = { destroyed = tally.nests, seen = tally.nests + #nest_book.nests(si) },
    camps = { destroyed = tally.camps, seen = tally.camps_ended + #camps },
  }
end

commands.add_command("fac_cleared_radius", nil, function(cmd)
  u.safe_command(function()
    u.json_response(M.read(tonumber(u.words(cmd.parameter)[1]) or 1))
  end)
end)

return M
