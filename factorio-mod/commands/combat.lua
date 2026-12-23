-- The enemies round a companion: /fac_world_enemies, the read tool (factorio-ai docs/combat.md
-- 3.2; her fighting is commands/combat_loop.lua's).
--
-- Why: whoever looks at the game by hand asks what stands round her; the answer holds only what was
-- seen (P28: reading the unseen map is cheating) -- the units in sight now (seen_map.seen_units) and
-- the spawners and worms of the nest book -- and no verdict: whether she wins is the engage rule's.
-- What: /fac_world_enemies <cid> [radius] -> {id, enemies = {{name, type, position, health,
-- max_health, distance}} (the nearest REPLY_MAX), count}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local seen_map = require("commands.seen_map")

local RADIUS = 30 -- tiles looked round her when none is asked
local REPLY_MAX = 20 -- enemies one reply carries

-- The enemies seen within `radius` of the body `e`: the units in sight, the booked structures.
local function seen_round(e, radius)
  local found = seen_map.seen_units(e.surface, e.position, radius)
  local booked = {}
  nest_book.each_near(e.surface.index, e.position.x, e.position.y, radius, function(rec)
    if u.distance(e.position, rec) <= radius then
      booked[#booked + 1] = rec.unit
    end
  end)
  for _, unit in ipairs(booked) do -- (after the walk of the book: entity_of drops a stale record)
    found[#found + 1] = nest_book.entity_of(unit)
  end
  return found
end

commands.add_command("fac_world_enemies", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s*(%d*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local result = {}
    for _, enemy in ipairs(seen_round(c.entity, tonumber(args[2]) or RADIUS)) do
      result[#result + 1] = {
        name = enemy.name,
        type = enemy.type,
        position = { x = math.floor(enemy.position.x), y = math.floor(enemy.position.y) },
        health = enemy.health,
        max_health = enemy.max_health,
        distance = math.floor(u.distance(c.entity.position, enemy.position)),
      }
    end
    table.sort(result, function(a, b)
      return a.distance < b.distance
    end)
    while #result > REPLY_MAX do
      table.remove(result)
    end
    u.json_response({ id = id, enemies = result, count = #result })
  end)
end)
