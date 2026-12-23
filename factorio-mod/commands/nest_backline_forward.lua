-- The turrets a clearing sets inside the nest beyond its backline (factorio-ai docs/combat.md 3.5;
-- P28, his words: "with enough turrets, more inside the nest, out of the worms' range";
-- commands/nest_backline.lua judges the backline, commands/nest_safety.lua adds these to it).
--
-- Why: a member's turrets beyond her backline spots, with magazines to spare, help the fight
-- inside the nest; where they stand is their own job, apart from the backline's arc.
-- What:
-- - forward(group, parts, backline, spare): each member's turrets beyond her backline spots, while
--   her magazines beyond the fight's need (`spare`: cid -> magazines) fill them, set round the
--   nest at the turret's range from its centre less her arrival, off every worm's keep-off and on
--   ground a turret stands on; added to backline.spots (forward = true).
local u = require("commands.init")
local tools = require("commands.combat_tools")
local spots = require("commands.nest_turret_spots")
local threat = require("commands.combat_threat")

local M = {}

-- The gun turrets member `m` holds.
local function held(m)
  local main = m.e.get_main_inventory()
  return main and main.get_item_count(tools.TURRET) or 0
end

-- Whether `spot` lies off every worm's keep-off of `parts` for her body `e`, on ground a turret
-- stands on (nest_turret_spots.state: pick leaves the ground to a test it is given).
local function off_worms(e, parts)
  local worms = {}
  for _, rec in ipairs(parts) do
    worms[#worms + 1] = rec.type == "turret" and rec or nil
  end
  return function(spot)
    return threat.off_worms(e, spot, worms) and spots.state(e.surface, e.force, spot) ~= nil
  end
end

function M.forward(group, parts, backline, spare)
  local given, rooms, extra = {}, {}, 0
  for _, spot in ipairs(backline.spots) do
    given[spot.placer] = (given[spot.placer] or 0) + 1
  end
  for _, m in ipairs(group) do
    local turrets = held(m) - (given[m.cid] or 0)
    local n = math.max(0, math.min(turrets, math.floor((spare[m.cid] or 0) / backline.each)))
    rooms[#rooms + 1] = { cid = m.cid, n = n }
    extra = extra + n
  end
  local e = group[1].e
  local range = tools.turret(e.force, backline.ammo).range - u.ARRIVE
  local centre, home = backline.centre, backline.home
  local at = extra > 0
    and spots.pick(e.surface, e.force, centre, home, range, extra, backline.spots, off_worms(e, parts))
  local i = 1
  for _, room in ipairs(at and rooms or {}) do
    for _ = 1, room.n do
      local spot = at[i]
      spot.forward, spot.placer, i = true, room.cid, i + 1
      backline.spots[#backline.spots + 1] = spot
    end
  end
end

return M
