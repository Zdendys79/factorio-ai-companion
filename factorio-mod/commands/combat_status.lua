-- A companion's fight read back (commands/combat_loop.lua's record and counters).
--
-- /fac_combat_status <cid>  -> {id, state, since, deadline, why, health, max_health, rounds,
--                               target, counts}
local u = require("commands.init")
local threat = require("commands.combat_threat")

commands.add_command("fac_combat_status", nil, function(cmd)
  u.safe_command(function()
    local id, c = u.find_companion(u.words(cmd.parameter)[1] or "")
    if not id then
      u.not_found()
      return
    end
    local rec = (storage.combat_loop or {})[id] or { state = "idle" }
    local kit = threat.loadout(c.entity)
    local target = rec.target and rec.target.valid and rec.target
    u.json_response({
      id = id,
      state = rec.state,
      since = rec.since,
      deadline = rec.deadline,
      why = rec.flight and rec.flight.why,
      health = c.entity.health,
      max_health = c.entity.max_health,
      rounds = kit and kit.rounds or 0,
      target = target and { name = target.name, x = target.position.x, y = target.position.y },
      counts = (storage.combat_counts or {})[id],
    })
  end)
end)
