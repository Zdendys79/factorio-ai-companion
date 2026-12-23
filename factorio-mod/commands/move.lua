-- AI Companion v0.7.0 - Move commands
local u = require("commands.init")
local activity = require("commands.activity")
local command_args = require("commands.command_args")
local requests = require("commands.controller_requests")
local walks = require("commands.walk")
local nest_way = require("commands.walk_nest_way")

local M = {}

-- The controller's walk to (x, y) started (fac_move_to now, or its queued request later): its own
-- (`controller`: this module alone sets it -- walk_end.lua tells its end to the controller), given up
-- quickly when she covers no ground, its way planned from where she stands now round the seen
-- dangers (walk_nest_way.clear_way: every leg of it the controller's), its goal moved off a seen
-- structure's keep-off she would flee on arrival (`walking_to` the goal, `moved` why) -- or {error}
-- with why no way is clear of them. The last walk's end is forgotten first: read as this one's, a
-- walk given up at once would look arrived at the old target.
local function start_move(id, x, y)
  local ways, target, moved = nest_way.clear_way(u.get_companion(id).entity, { x = x, y = y })
  if not ways then
    return { error = "no way there: " .. target }
  end
  if storage.walk_last_outcome then
    storage.walk_last_outcome[id] = nil
  end
  if storage.walk_last_arrived then
    storage.walk_last_arrived[id] = nil
  end
  local walk = nest_way.routed(ways, { target = target })
  local leg = walk
  while leg do
    leg.controller, leg.giveup_enabled = true, true
    leg = leg.then_walk
  end
  walks.set(id, walk, "controller move")
  -- (open until it ends: a walk of the mod's own that replaces it sends its end event,
  -- status "taken" -- walk_end.lua)
  storage.controller_walk_open = storage.controller_walk_open or {}
  storage.controller_walk_open[id] = true
  return { id = id, walking_to = target, ways = #ways, moved = moved }
end

-- A controller's walk an older version saved while it ran carries its name only: marked as the
-- controller's now, or its end would never be told and it would read as taken (walk_end.lua).
function M.migrate()
  for cid in pairs(storage.companions or {}) do
    local walk = walks.get(cid)
    if walk and walk.by == "controller move" then
      walk.controller = true
    end
  end
end

-- The controller's walk after the player `pname` started: it never ends by itself, so nothing of it
-- is told to the controller.
local function start_follow(id, pname)
  walks.set(id, { follow_player = pname }, "controller follow")
  return { id = id, following = pname }
end

-- (a queued walk refused when it starts: its waiter, no longer told walk_queued, reads it as given
-- up, with why -- it never stands waiting on a walk that did not start; one whose goal was moved off
-- a danger as "moved" -- it never reads her arrival there as one at the place it asked for)
requests.register("move", function(cid, a)
  local started = start_move(cid, a.x, a.y)
  local result = started.error and "unreachable" or started.moved and "moved"
  if result then
    storage.walk_last_outcome = storage.walk_last_outcome or {}
    local why = started.error or started.moved
    storage.walk_last_outcome[cid] = { result = result, tick = game.tick, why = why }
  end
  return started
end)

requests.register("follow", function(cid, a)
  return start_follow(cid, a.player)
end)

commands.add_command("fac_move_to", nil, function(cmd)
  u.safe_command(function()
    local id, _, args = command_args.companion_args(cmd, "^(%S+)%s+([%d.-]+)%s+([%d.-]+)$")
    if not id then
      return
    end
    local pos = command_args.point_arg(args[2], args[3])
    if not pos then
      return
    end
    -- (while a task-pool step or a fight holds her the walk is queued -- controller_requests.lua --,
    -- fac_companion_position reports walk_queued meanwhile)
    local queued = requests.gate(id, "move", pos, pos)
    if queued then
      queued.id = id
      u.json_response(queued)
      return
    end
    local started = start_move(id, pos.x, pos.y)
    if started.error then
      u.error_response(started.error)
      return
    end
    u.json_response(started)
  end)
end)

commands.add_command("fac_move_follow", nil, function(cmd)
  u.safe_command(function()
    local id, _, args = command_args.companion_args(cmd, "^(%S+)%s+(.+)$")
    if not id then
      return
    end
    local pname = args[2]
    if not game.get_player(pname) then
      u.error_response("Player not found")
      return
    end
    local queued = requests.gate(id, "follow", { player = pname })
    if queued then
      queued.id = id
      u.json_response(queued)
      return
    end
    u.json_response(start_follow(id, pname))
  end)
end)

-- Whose walk or hands a stop leaves alone, nil when it may stop her: the controller stops its own walk
-- only -- a step's, a fight's or another job's stopped by it would read as arrived or fail that job.
local function not_the_controllers(id, walk)
  if storage.active_step and storage.active_step[id] then
    return "a task-pool step walks her -- its walk is not stopped"
  elseif activity.fighting(id) then
    return "a fight walks her -- its walk is not stopped"
  elseif walk and not (walk.controller or walk.follow_player) then
    return "her walk is the mod's own (" .. tostring(walk.by) .. ") -- it is not stopped"
  end
  return nil
end

commands.add_command("fac_move_stop", nil, function(cmd)
  u.safe_command(function()
    local id, c = command_args.companion_args(cmd, "^(.*)$")
    if not id then
      return
    end
    local cancelled = (requests.pending(id, "move") or requests.pending(id, "follow")) ~= nil
      and requests.cancel(id)
    local reason = not_the_controllers(id, walks.get(id))
    if reason then
      u.json_response({ id = id, stopped = false, cancelled = cancelled, reason = reason })
      return
    end
    walks.stop(id, c.entity)
    -- (her walk stopped, not taken: no later walk of the mod's may read as its end)
    if storage.controller_walk_open then
      storage.controller_walk_open[id] = nil
    end
    u.json_response({ id = id, stopped = true, cancelled = cancelled })
  end)
end)

return M
