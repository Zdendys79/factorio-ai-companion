-- Which units a spawner makes at an evolution, and in what shares (factorio-ai docs/combat.md 2).
--
-- Why: what a nest can send is asked by the judge of a fight (the kinds alone) and by the size of the wave
-- to come (their shares too); both read the one table of the spawner's prototype.
-- What: of(name, evo) -> unit name -> its weight among the units spawner `name` makes at evolution `evo`
-- (its result_units; none of weight 0 or less; {} for an unknown spawner).
local M = {}

-- The weight of a spawn point list at evolution `evo` (linear between points, the end ones held).
local function weight_at(points, evo)
  local before
  for _, point in ipairs(points or {}) do
    if evo <= point.evolution_factor then
      if not before then
        return point.weight
      end
      local span = point.evolution_factor - before.evolution_factor
      local t = span > 0 and (evo - before.evolution_factor) / span or 1
      return before.weight + t * (point.weight - before.weight)
    end
    before = point
  end
  return before and before.weight or 0
end

function M.of(name, evo)
  local out = {}
  local proto = prototypes.entity[name]
  for _, def in ipairs(proto and proto.result_units or {}) do
    local weight = weight_at(def.spawn_points, evo)
    if weight > 0 then
      out[def.unit] = weight
    end
  end
  return out
end

return M
