-- The worms' attack cycle for the combat numbers (commands/combat_numbers.lua): a worm spits once
-- per start-attack and end-attack animation, whose speeds (progress a tick) the run-time API does
-- not expose. They are copied here from the prototypes as every mod left them: ticks a cycle.
local cycles = {}
for name, turret in pairs(data.raw.turret or {}) do
  local start, finish = turret.starting_attack_speed, turret.ending_attack_speed
  if start and finish and start > 0 and finish > 0 then
    cycles[name] = 1 / start + 1 / finish
  end
end
data:extend({ { type = "mod-data", name = "ai-companion-turret-attack-cycles", data = cycles } })
