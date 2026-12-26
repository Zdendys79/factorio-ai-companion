-- What the enemies of a surface were, beyond what still stands (factorio-ai docs/base_score.md, "The
-- cleared radius"; P28).
--
-- Why: the nest book and the group book drop what is gone, so neither can tell how much of what was seen
-- the companions destroyed, nor how near the map's own enemies stood. The two books note it here as they
-- drop it; what stands is counted from the books themselves, never here.
-- What:
-- - gap(place, spread): how far from the map's centre the ground of an enemy at `place` begins, a structure's
--   own place or a group's, its units `spread` round it: the one measure of a nest's or a camp's distance, by
--   which the circle ends, the companions go and the kits rank;
-- - structure_destroyed(si, position, nest_ended): an enemy structure of the nest book is gone,
--   `nest_ended`: the last one of its nest;
-- - camp_ended(si, killed): a camp left the group book for good, `killed`: by the death of its units;
-- - of(si): {nearest = the distance of the nearest structure destroyed from the map's centre (nil: none),
--   nests, camps = those destroyed, camps_ended = the camps that ended, killed or not}.
-- storage.cleared_tally[surface index] = that record.
local u = require("commands.init")

local M = {}

M.CENTRE = { x = 0, y = 0 } -- the map's centre, from which the cleared radius is measured

function M.gap(place, spread)
  return math.max(0, u.distance(M.CENTRE, place) - (spread or 0))
end

function M.of(si)
  storage.cleared_tally = storage.cleared_tally or {}
  local tally = storage.cleared_tally[si] or { nests = 0, camps = 0, camps_ended = 0 }
  storage.cleared_tally[si] = tally
  return tally
end

function M.structure_destroyed(si, position, nest_ended)
  local tally = M.of(si)
  local distance = M.gap(position)
  tally.nearest = math.min(tally.nearest or distance, distance)
  tally.nests = tally.nests + (nest_ended and 1 or 0)
end

function M.camp_ended(si, killed)
  local tally = M.of(si)
  tally.camps_ended = tally.camps_ended + 1
  tally.camps = tally.camps + (killed and 1 or 0)
end

return M
