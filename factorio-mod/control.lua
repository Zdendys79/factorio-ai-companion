-- AI Companion - Factorio 2.x
local u = require("commands.init")
local queues = require("commands.queues")
local task_pool = require("commands.task_pool")
local activity = require("commands.activity")
local upkeep = require("commands.upkeep")
local crash_site_start = require("commands.crash_site_start")
local pole_route = require("commands.pole_route")
local chest_roles = require("commands.chest_roles")
local base_map = require("commands.base_map")
local carry = require("commands.inventory_carry")
require("commands.scout")
require("commands.companion_remote")
local seen_map = require("commands.seen_map")
local scout_spiral = require("commands.scout_spiral")
local nest_book = require("commands.nest_book")
local combat_loop = require("commands.combat_loop")
local combat_errand = require("commands.combat_errand")
require("commands.combat_status")
local combat_numbers = require("commands.combat_numbers")
local nest_clear = require("commands.nest_clear")
local roam_book = require("commands.roam_book")
-- (a backline turret destroyed under a pick-up: events.lua cannot require the clearing's module)
table.insert(require("commands.events").died_hooks, require("commands.nest_backline_place").on_died)
local walks = require("commands.walk")
local walk_path = require("commands.walk_path")
local walk_tick = require("commands.walk_tick")
local stand_spot = require("commands.stand_spot")

-- Get version dynamically from mod info
local MOD_VERSION = script.active_mods["ai-companion"] or "unknown"

local function init_storage()
  storage.companion_messages = storage.companion_messages or {}
  -- the nest book made (an older save's seen chunks queued once: commands/nest_book.lua)
  nest_book.ensure()
  storage.companions = storage.companions or {}
  storage.dead_companions = storage.dead_companions or {}
  storage.companion_deaths = nil -- (an earlier build's second death book: the one is dead_companions)
  storage.companion_next_id = storage.companion_next_id or 1
  walks.init()
  storage.context_clear_requests = storage.context_clear_requests or {}
  storage.errors = storage.errors or {}
  storage.companion_markers = storage.companion_markers or {}
  storage.path_requests = storage.path_requests or {}
  -- walk_last_outcome: how a controller's walk given up ended ("approx_arrived", "unreachable";
  -- walk_end.lua), taken once by the next reply that tells her queues (init.lua
  -- companion_queue_status): the controller's wait sees it on its own position poll.
  storage.walk_last_outcome = storage.walk_last_outcome or {}
  -- walk_last_arrived: the target a controller's walk arrived at. The walker may move a target
  -- onto ground she can stand on, and the walk is gone the tick it ends: a poll that comes after
  -- it still reads where she was sent (fac_companion_position), as often as it asks.
  storage.walk_last_arrived = storage.walk_last_arrived or {}
  -- controller_walk_end: the game tick the controller's own walk (fac_move_to,
  -- giveup_enabled) ended -- arrived or given up. The task pool holds off its read
  -- window after it (task_pool.lua controller_walk_held): else a ready upkeep task took
  -- her the next tick, before the controller's poll saw the arrival, and its wait read
  -- her walking elsewhere as stuck (factorio-ai smoke_no_give_up11: 18 "give-up
  -- (stuck)" walks, the visits skipped).
  storage.controller_walk_end = storage.controller_walk_end or {}
  storage.controller_walk_open = storage.controller_walk_open or {}
  -- (0.16.164: a controller command is queued, never refused -- the refusal's upkeep
  -- yield is gone)
  storage.busy_refused = nil
  queues.init()
  task_pool.init()
  activity.init()
  upkeep.init()
  -- the base map: its first full read queued (a new game, or the map added to an older save)
  base_map.start_fill()
end

local function cleanup_messages()
  local new_msgs, now = {}, game.tick
  for _, m in ipairs(storage.companion_messages) do
    if not m.read or (now - m.tick) < 18000 then
      new_msgs[#new_msgs + 1] = m
    end
  end
  if #new_msgs > 100 then
    local trimmed = {}
    for i = #new_msgs - 99, #new_msgs do
      trimmed[#trimmed + 1] = new_msgs[i]
    end
    new_msgs = trimmed
  end
  storage.companion_messages = new_msgs
end

script.on_init(function()
  init_storage()
  game.print("[AI Companion] v" .. MOD_VERSION .. " ready. /fac for help", u.print_color(u.COLORS.system))
end)

script.on_configuration_changed(function()
  init_storage()
  combat_numbers.reset() -- (the prototypes may have changed)
  chest_roles.reapply_store_bars()
  nest_clear.migrate() -- (an order saved by an older version)
  combat_errand.migrate() -- (a defence way saved by an older version)
  roam_book.migrate() -- (a camp's one work mark of an older version: its companion's now)
  game.print("[AI Companion] Updated to v" .. MOD_VERSION, u.print_color(u.COLORS.system))
end)

local subcommands = {}

subcommands.spawn = function(player, args)
  local count = math.min(tonumber(args) or 1, 10)
  table.insert(storage.companion_messages, {
    player = player.name,
    message = "spawn " .. count,
    tick = game.tick,
    read = false,
    spawn_request = count,
  })
  game.print("[" .. player.name .. "] Spawn " .. count .. " companion(s)...", u.print_color(u.COLORS.player))
end

subcommands.list = function(_player)
  local count = 0
  for id, c in pairs(storage.companions) do
    if c.entity and c.entity.valid then
      local p = c.entity.position
      game.print(
        string.format("[#%d] (%.1f, %.1f)", id, p.x, p.y),
        u.print_color(c.color or u.get_companion_color(id))
      )
      count = count + 1
    else
      storage.companions[id] = nil
    end
  end
  if count == 0 then
    game.print("[AI Companion] No companions. /fac spawn", u.print_color(u.COLORS.system))
  end
end

subcommands.kill = function(_player, args)
  local id, killed = tonumber(args), 0
  local function kill_one(cid)
    local c = storage.companions[cid]
    if c then
      if c.label and c.label.valid then
        c.label.destroy()
      end
      -- Remove map marker
      if storage.companion_markers and storage.companion_markers[cid] then
        if storage.companion_markers[cid].valid then
          storage.companion_markers[cid].destroy()
        end
        storage.companion_markers[cid] = nil
      end
      if c.entity and c.entity.valid then
        carry.spill_all(c.entity, cid) -- (her belongings stay on the ground)
        c.entity.destroy()
        killed = killed + 1
      end
      storage.companions[cid] = nil
    end
  end
  if id then
    kill_one(id)
  else
    for cid in pairs(storage.companions) do
      kill_one(cid)
    end
  end
  game.print("[AI Companion] Killed " .. killed, u.print_color(u.COLORS.system))
end

subcommands.clear = function()
  local count = #storage.companion_messages
  storage.companion_messages = {}
  game.print("[AI Companion] Cleared " .. count .. " msg(s)", u.print_color(u.COLORS.system))
end

subcommands.name = function(player, args)
  local id_str, name = args:match("^(%d+)%s+(.+)$")
  local id = tonumber(id_str)
  if not id or not name then
    player.print("/fac name <id> <name>", u.print_color(u.COLORS.system))
    return
  end
  local c = u.get_companion(id)
  if not c then
    player.print("#" .. id .. " not found", u.print_color(u.COLORS.error))
    return
  end
  c.name = name
  if c.label and c.label.valid then
    c.label.destroy()
  end
  local color = c.color or u.get_companion_color(id)
  c.label = u.render_label(c.entity, name .. "(#" .. id .. ")", color)
  game.print("#" .. id .. " -> " .. name, u.print_color(color))
end

-- "/fac <id> <msg>": the message to that companion; true when `first` named one.
local function message_to_companion(player, first, rest)
  local id, comp = u.find_companion(first)
  if not id then
    return false
  end
  table.insert(
    storage.companion_messages,
    { player = player.name, message = rest, tick = game.tick, read = false, target_companion = id }
  )
  game.print(
    "[" .. player.name .. " -> " .. u.get_companion_display(id) .. "] " .. rest,
    u.print_color(comp.color or u.get_companion_color(id))
  )
  return true
end

-- "/fac <subcommand> ..." run, or the text as a message to every companion.
local function run_or_broadcast(player, param)
  local sub, args = param:match("^(%S+)%s*(.*)")
  if subcommands[sub] then
    subcommands[sub](player, args)
  else
    table.insert(
      storage.companion_messages,
      { player = player and player.name or "server", message = param, tick = game.tick, read = false }
    )
    game.print("[" .. (player and player.name or "server") .. "] " .. param, u.print_color(u.COLORS.player))
  end
end

local function handle_fac(cmd)
  local ok, err = pcall(function()
    local player = cmd.player_index and game.players[cmd.player_index]
    if cmd.player_index and (not player or not player.valid) then
      return
    end
    local param = cmd.parameter
    if not param or param == "" then
      if player then
        player.print(
          "/fac <msg> | <id> <msg> | spawn | list | kill | clear | name",
          u.print_color(u.COLORS.system)
        )
      end
      return
    end
    local first, rest = param:match("^(%S+)%s+(.+)$")
    if first and rest and not subcommands[first] and message_to_companion(player, first, rest) then
      return
    end
    run_or_broadcast(player, param)
  end)
  if not ok then
    u.error_response(err, "fac")
    game.print("Error: " .. tostring(err), u.print_color(u.COLORS.error))
  end
end

commands.add_command("fac", "AI Companion", handle_fac)

require("commands.building")
require("commands.chat")
require("commands.companion")
require("commands.context")
require("commands.item")
require("commands.hand_craft_policy")
require("commands.mapgen")
require("commands.move")
require("commands.research")
require("commands.resource")
require("commands.task")
require("commands.world")
require("commands.tile_info")
require("commands.reserved_tiles")
require("commands.inserter_circuit")
require("commands.splitter_set")
require("commands.combat")
require("commands.nest_plan_read")
require("commands.enemies")
require("commands.help")
require("commands.base_map_query")
require("commands.site_danger_read")

-- Update companion map markers
local function update_companion_markers()
  if not storage.companion_markers then
    storage.companion_markers = {}
  end
  for cid, c in pairs(storage.companions) do
    if c.entity and c.entity.valid then
      local marker = storage.companion_markers[cid]
      local display = u.get_companion_display(cid)
      -- Create marker if doesn't exist
      if not marker or not marker.valid then
        local force = c.entity.force
        local surf = c.entity.surface
        marker = force.add_chart_tag(surf, {
          position = c.entity.position,
          text = display,
        })
        storage.companion_markers[cid] = marker
      else
        -- Update marker position
        marker.position = c.entity.position
      end
    else
      -- Companion died/invalid, remove marker
      local marker = storage.companion_markers[cid]
      if marker and marker.valid then
        marker.destroy()
      end
      storage.companion_markers[cid] = nil
    end
  end
end

-- One tick handler run on its own: an error of it never leaves the tick (it would stop the game),
-- it is a [FAULT] (u.fault: logged, counted, in the run log) and the other handlers run on.
local function guard_tick(name, fn)
  u.guarded(name, fn)
end

-- a chest with a role gone: its role goes with it (commands/chest_roles.lua); a building
-- gone leaves the base map (commands/base_map.lua)
script.on_event(defines.events.on_object_destroyed, function(ev)
  chest_roles.on_destroyed(ev)
  base_map.on_destroyed(ev)
  nest_book.on_destroyed(ev)
end)

script.on_event(defines.events.on_script_path_request_finished, walk_path.on_path_finished)

-- a fighting companion's walking and shooting states, renewed every tick (commands/combat_loop.lua)
script.on_event(defines.events.on_tick, function()
  guard_tick("combat_renew", combat_loop.renew_all)
end)

script.on_nth_tick(5, function(ev)
  if ev.tick % 1800 == 0 then
    cleanup_messages()
  end
  -- Update map markers every 30 ticks (0.5 sec)
  if ev.tick % 30 == 0 then
    update_companion_markers()
  end
  -- the freeplay crash site at the map's start, not at the first join (one decision
  -- per save -- commands/crash_site_start.lua)
  guard_tick("crash_site", crash_site_start.tick)
  -- Process all tick-based queues (each guarded so one failure can't kill the rest)
  guard_tick("harvest", queues.tick_harvest_queues)
  guard_tick("gather", queues.tick_gather_queues)
  guard_tick("craft", queues.tick_craft_queues)
  guard_tick("build", queues.tick_build_queues)
  guard_tick("walking", walk_tick.tick)
  -- never standing still on a belt or a rail (commands/stand_spot.lua)
  guard_tick("stand_spot", stand_spot.tick)
  guard_tick("orphan_mining", queues.tick_orphan_mining_cleanup)
  guard_tick("task_pool", task_pool.tick)
  -- the pole route searches (commands/pole_route.lua): not tied to a companion
  guard_tick("pole_route", pole_route.tick)
  -- the mod's own fuel upkeep (upkeep.lua): after the pool's tick, so its reservations
  -- of newly mined coal come first; its tasks enter the pool for the next tick
  guard_tick("upkeep", upkeep.tick)
  -- the base map's rolling sweep (commands/base_map.lua)
  guard_tick("base_map", base_map.tick)
  -- the map the companions and the radars saw (commands/seen_map.lua)
  guard_tick("seen_map", seen_map.tick)
  -- the enemy structures of the chunks newly seen (commands/nest_book.lua)
  guard_tick("nest_book", nest_book.tick)
  -- the companions' combat loop, before the spiral (commands/combat_loop.lua)
  guard_tick("combat", combat_loop.tick)
  -- the scout's spiral, walked by the mod itself (commands/scout_spiral.lua)
  guard_tick("scout_spiral", scout_spiral.tick)
  -- last: after every queue had its turn this tick (commands/activity.lua)
  guard_tick("activity", activity.tick)
end)
