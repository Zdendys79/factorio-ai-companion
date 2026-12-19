-- The enemies round a companion: /fac_world_enemies, the read tool (factorio-ai docs/combat.md
-- 3.2; her fighting is commands/combat_loop.lua's).
local u = require("commands.init")

-- Detect nearby enemies
commands.add_command("fac_world_enemies", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s*(%d*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local radius = tonumber(args[2]) or 30

    local enemies = c.entity.surface.find_entities_filtered({
      position = c.entity.position,
      radius = radius,
      force = "enemy",
      type = { "unit", "unit-spawner", "turret" },
    })

    local result = {}
    for _, e in ipairs(enemies) do
      if e.valid then
        result[#result + 1] = {
          name = e.name,
          type = e.type,
          position = { x = math.floor(e.position.x), y = math.floor(e.position.y) },
          health = e.health,
          max_health = e.max_health,
          distance = math.floor(u.distance(c.entity.position, e.position)),
        }
      end
    end

    table.sort(result, function(a, b)
      return a.distance < b.distance
    end)
    while #result > 20 do
      table.remove(result)
    end

    local threat = "safe"
    if #result > 5 then
      threat = "danger"
    elseif #result > 0 then
      threat = "caution"
    end

    u.json_response({ id = id, enemies = result, count = #result, threat_level = threat })
  end)
end)
