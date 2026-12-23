-- AI Companion v0.9.0 - Resource commands
local u = require("commands.init")
local command_args = require("commands.command_args")
local queues = require("commands.queues")
local requests = require("commands.controller_requests")
local nearest = require("commands.nearest")
local seen_map = require("commands.seen_map")

local normalize = {
  copper = "copper-ore",
  iron = "iron-ore",
  coal = "coal",
  stone = "stone",
  uranium = "uranium-ore",
  oil = "crude-oil",
}

-- Resources within `radius` (<= LIST_MAX_RADIUS) of her, nearest first. The name filter is
-- applied in the search, then the reply is capped at LIST_CAP entries; `total` is the
-- number of matches before the cap. Arguments: <id> [filter] [radius]; a lone number is the radius.
local LIST_CAP = 20
local LIST_MAX_RADIUS = 200

commands.add_command("fac_resource_list", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s*(%S*)%s*(%d*)$")
    if not id then
      return
    end
    local filter = args[2] ~= "" and args[2] or nil
    local radius = tonumber(args[3])
    if filter and not radius and tonumber(filter) then
      radius, filter = tonumber(filter), nil
    end
    radius = math.min(radius or 50, LIST_MAX_RADIUS)
    local pos = c.entity.position
    local search = { type = "resource", position = pos, radius = radius }
    if filter then
      search.name = normalize[filter] or filter
    end
    local res = c.entity.surface.find_entities_filtered(search)
    local found = {}
    for _, r in ipairs(res) do
      -- (only what was seen: game rule 82, commands/seen_map.lua)
      if seen_map.is_seen(c.entity.surface.index, r.position.x, r.position.y) then
        found[#found + 1] = {
          name = r.name,
          position = { x = math.floor(r.position.x), y = math.floor(r.position.y) },
          amount = r.amount,
          distance = math.floor(u.distance(pos, r.position)),
        }
      end
    end
    table.sort(found, function(a, b)
      return a.distance < b.distance
    end)
    local total = #found
    for i = #found, LIST_CAP + 1, -1 do
      found[i] = nil
    end
    u.json_response({ id = id, resources = found, count = #found, total = total })
  end)
end)

-- Realistic mining using tick-based queue system
-- Usage: /fac_resource_mine <id> <x> <y> [count] [resource_name]
-- resource_name is optional - if provided, only mines that specific resource type
commands.add_command("fac_resource_mine", nil, function(cmd)
  u.safe_command(function()
    local id, _, args =
      command_args.companion_args(cmd, "^(%S+)%s+(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)%s*(%d*)%s*(%S*)$")
    if not id then
      return
    end
    local count = tonumber(args[4]) or 1
    local resource_name = args[5] ~= "" and args[5] or nil
    -- Normalize common resource names
    if resource_name then
      resource_name = normalize[resource_name] or resource_name
    end
    local tpos = command_args.point_arg(args[2], args[3])
    if not tpos then
      return
    end
    -- (while a task-pool step or a fight holds her it is queued: controller_requests.lua)
    local queued = requests.gate(
      id,
      "mine",
      { position = tpos, count = count, resource = resource_name },
      tpos
    )
    if queued then
      queued.id = id
      u.json_response(queued)
      return
    end
    -- Start realistic mining via queue system (with optional resource filter)
    local result = queues.start_harvest(id, tpos, count, resource_name)
    if result.error then
      u.json_response({ id = id, error = result.error })
      return
    end
    u.json_response({
      id = id,
      mining = true,
      target = count,
      entities = result.entities or 0,
      resource = resource_name,
      status = "started",
    })
  end)
end)

-- Check mining status
commands.add_command("fac_resource_mine_status", nil, function(cmd)
  u.safe_command(function()
    local id = command_args.companion_args(cmd, "^(%S+)$")
    if not id then
      return
    end
    -- (a queued mining reports "queued" or its failed start first: controller_requests.lua)
    local status = requests.status(id, "mine") or queues.get_harvest_status(id)
    -- (`id` as 2nd argument: the reply also names the other jobs she has under way)
    u.json_response({ id = id, status = status }, id)
  end)
end)

-- Stop mining
commands.add_command("fac_resource_mine_stop", nil, function(cmd)
  u.safe_command(function()
    local id = command_args.companion_args(cmd, "^(%S+)$")
    if not id then
      return
    end
    local cancelled = requests.pending(id, "mine") ~= nil and requests.cancel(id)
    local result = queues.stop_harvest(id)
    u.json_response({
      id = id,
      stopped = result.stopped or cancelled,
      harvested = result.harvested or 0,
    })
  end)
end)

-- AUTONOMOUS gather: the mod itself finds the nearest REACHABLE + SAFE patch, walks the companion
-- there, and mines to `count` (native 1-unit mining), moving to the next patch as tiles deplete.
-- Replaces the Python find_nearest + go_to + start_harvest + poll glue -- "what the mod can do itself".
-- Usage: /fac_gather <id> <resource> <count> [exclude]  ; poll /fac_gather_status <id>
-- exclude (2026-07-07, optional 4th arg): "x1:y1,x2:y2,..." -- positions the CALLER already
-- knows are unreachable/exhausted (e.g. spatial_bc.py's persistent per-resource
-- resource_exclude, accumulated across the whole episode) -- skipped from the very first
-- patch search instead of being silently re-discovered.
commands.add_command("fac_gather", nil, function(cmd)
  u.safe_command(function()
    local id, _, args = command_args.companion_args(cmd, "^(%S+)%s+(%S+)%s+(%d+)%s*(%S*)$")
    if not id then
      return
    end
    local resource = args[2] and (normalize[args[2]] or args[2]) or nil
    local count = tonumber(args[3])
    if not resource or not count then
      u.error_response("Usage: fac_gather <id> <resource> <count> [exclude]")
      return
    end
    local exclude = nil
    if args[4] and args[4] ~= "" then
      exclude = {}
      for pair in args[4]:gmatch("[^,]+") do
        local ex, ey = pair:match("^(%-?%d+):(%-?%d+)$")
        if ex and ey then
          exclude[#exclude + 1] = { x = tonumber(ex), y = tonumber(ey) }
        end
      end
    end
    local result = queues.start_gather(id, resource, count, exclude)
    if result.error then
      u.json_response({ id = id, error = result.error })
    elseif result.queued then
      result.id = id
      u.json_response(result)
    else
      u.json_response({ id = id, gathering = true, resource = resource, target = count })
    end
  end)
end)

commands.add_command("fac_gather_status", nil, function(cmd)
  u.safe_command(function()
    local id = command_args.companion_args(cmd, "^(%S+)$")
    if not id then
      return
    end
    -- id passed as 2nd arg (2026-07-05): free queue-status attachment, see init.lua.
    -- (a queued gather reports "queued" or its failed start first -- controller_requests)
    u.json_response({
      id = id,
      status = requests.status(id, "gather") or queues.get_gather_status(id),
    }, id)
  end)
end)

commands.add_command("fac_resource_nearest", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s+(%S+)$")
    if not id then
      return
    end
    local name = normalize[args[2]] or args[2]
    local closest, dist = nearest.nearest_entity(c.entity.surface, c.entity.position, { name = name })
    if not closest then
      u.json_response({ id = id, error = "Not found" })
      return
    end
    u.json_response({
      id = id,
      resource = closest.name,
      position = { x = math.floor(closest.position.x), y = math.floor(closest.position.y) },
      distance = math.floor(dist),
      amount = closest.amount,
    })
  end)
end)
