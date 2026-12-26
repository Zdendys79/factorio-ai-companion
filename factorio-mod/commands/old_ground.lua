-- The ground seen before that may hold a nest nobody knows of (factorio-ai docs/base_score.md, "The cleared
-- radius"; P28).
--
-- Why: the enemies settle anew on ground they were cleared from or never held; a look long ago says nothing
-- of what stands there now, and a nest founded on polluted ground grows into the horde that ends a run.
-- What: the game's own rule of its expansion (map_settings.enemy_expansion; the wiki, "Enemies", "Expansion")
-- read as a player can: one party sets out a cooldown, the longest at no evolution and the shortest at the
-- full one, to a chunk with enough land and not too many buildings of ours about it. So:
-- - of(surface, centre, circle) -> the chunks of `surface` seen longer ago than the shortest cooldown, on
--   which a party can settle, nearer to `centre` than `circle` tiles or polluted (a nest there attacks): {cx,
--   cy, gap (its distance from `centre`), age (ticks since its last sight), lost (longer ago than the
--   cooldown at the evolution now: a party has set out since)}; none while the enemies found no bases.
local base_map = require("commands.base_map")
local geometry = require("commands.geometry")
local seen_map = require("commands.seen_map")

local M = {}

M.CANDIDATE = 0.2 -- the least score of a chunk the game sends a party to (the wiki)

-- The ticks between two parties at evolution `evo` (map-settings.lua: lerp(max, min, -e^2 + 2e)).
local function cooldown(rules, evo)
  local most, least = rules.max_expansion_cooldown, rules.min_expansion_cooldown
  return most + (least - most) * (2 * evo - evo * evo)
end

-- The most a chunk scores among the game's candidates: by the buildings of ours about it alone (what enemy
-- bases stand near it lowers it further).
local function score(rules, si, cx, cy)
  local reach, ours = rules.enemy_building_influence_radius, 0
  for dx = -reach, reach do
    for dy = -reach, reach do
      if base_map.in_chunk(si, cx + dx, cy + dy) then
        ours = ours + rules.neighbouring_chunk_coefficient ^ math.sqrt(dx * dx + dy * dy)
      end
    end
  end
  return 1 / (1 + rules.building_coefficient * ours)
end

-- Whether a party can settle on the chunk (cx, cy) of `surface`.
local function settles(rules, surface, cx, cy)
  if score(rules, surface.index, cx, cy) < M.CANDIDATE then
    return false
  end
  local area = { { cx * 32, cy * 32 }, { cx * 32 + 32, cy * 32 + 32 } }
  local water = surface.count_tiles_filtered({ area = area, collision_mask = "water_tile" })
  return water <= rules.max_colliding_tiles_coefficient * 32 * 32
end

function M.of(surface, centre, circle)
  local rules = game.map_settings.enemy_expansion
  if not rules.enabled then
    return {}
  end
  local now = cooldown(rules, game.forces.enemy.get_evolution_factor(surface))
  local found = {}
  for _, chunk in ipairs(seen_map.seen_before(surface.index, game.tick - rules.min_expansion_cooldown)) do
    local x, y = chunk.cx * 32, chunk.cy * 32
    local gap = geometry.box_gap({ x1 = x, y1 = y, x2 = x + 32, y2 = y + 32 }, centre)
    local matters = gap < circle or surface.get_pollution({ x + 16, y + 16 }) > 0
    if matters and settles(rules, surface, chunk.cx, chunk.cy) then
      local age = game.tick - chunk.tick
      found[#found + 1] = { cx = chunk.cx, cy = chunk.cy, gap = gap, age = age, lost = age > now }
    end
  end
  return found
end

return M
