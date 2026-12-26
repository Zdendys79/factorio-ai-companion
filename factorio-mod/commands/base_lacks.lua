-- What the base lacks now, in words (factorio-ai docs/combat.md 3.5; P28 with P23, P25): for the line that
-- tells of an attack holding every companion away for long (commands/clear_progress.lua).
--
-- Why: while all of them fight nobody rebuilds a plate's dead maker, the power plant or fuels a burner by
-- hand; the attack goes on (its limits are rounds and health alone), so what it costs the base is said.
-- What: told(force, surface) -- as far as the mod sees it, "; " between: every plate our furnaces made in
-- this game and nothing makes now (smelt_makers.working), how many machines have not their power, how many
-- burners no fuel, one of each by its place; NOTHING with none of them.
local base_map = require("commands.base_map")
local smelt_makers = require("commands.smelt_makers")

local M = {}

M.NOTHING = "nothing the mod sees"
local PLATES = { "iron-plate", "copper-plate" } -- (what every build rests on: src/rl/plate_down.py PLATES)
local POWERED = { "lab", "mining-drill", "assembling-machine", "furnace", "inserter" }
local BURNERS = { "furnace", "mining-drill", "boiler", "inserter" }

-- The plates once made that nothing makes now, added to `out`.
local function dead_plates(out, force, surface)
  local stats = force.get_item_production_statistics(surface)
  for _, plate in ipairs(PLATES) do
    if stats.get_input_count(plate) > 0 and not smelt_makers.working(force, surface, plate) then
      out[#out + 1] = "nothing makes " .. plate
    end
  end
end

-- The machines of `types` whose state is one of `states`, added to `out` as "<how many> <what>".
local function stopped(out, force, surface, types, states, what)
  local count, first = 0, nil
  for _, machine in ipairs(base_map.find({ surface = surface, force = force, type = types })) do
    if states[machine.status or false] then
      count, first = count + 1, first or machine
    end
  end
  if first then
    local p = first.position
    out[#out + 1] = string.format("%d %s (a %s at (%.0f,%.0f))", count, what, first.name, p.x, p.y)
  end
end

function M.told(force, surface)
  local out, states = {}, defines.entity_status
  dead_plates(out, force, surface)
  stopped(out, force, surface, POWERED, { [states.no_power] = true, [states.low_power] = true },
    "machine(s) short of power")
  stopped(out, force, surface, BURNERS, { [states.no_fuel] = true }, "burner(s) out of fuel")
  return #out > 0 and table.concat(out, "; ") or M.NOTHING
end

return M
