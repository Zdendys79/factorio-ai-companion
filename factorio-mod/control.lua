-- AI Companion - Factorio 2.x
local u = require("commands.init")
local queues = require("commands.queues")
local task_pool = require("commands.task_pool")
local activity = require("commands.activity")
local upkeep = require("commands.upkeep")
local crash_site_start = require("commands.crash_site_start")
local pole_route = require("commands.pole_route")
local ground_pick = require("commands.ground_pick")
local inv_watch = require("commands.inventory_watch")
local chest_roles = require("commands.chest_roles")
local base_map = require("commands.base_map")
local carry = require("commands.inventory_carry")
require("commands.scout")
require("commands.companion_remote")
local seen_map = require("commands.seen_map")
local scout_spiral = require("commands.scout_spiral")
local nest_book = require("commands.nest_book")
local combat_loop = require("commands.combat_loop")
require("commands.combat_status")
local combat_numbers = require("commands.combat_numbers")
local nest_clear = require("commands.nest_clear")
local walk_path = require("commands.walk_path")
local walk_clearing = require("commands.walk_clearing")
local walk_end = require("commands.walk_end")
local walk_waypoints = require("commands.walk_waypoints")
local walk_steer = require("commands.walk_steer")
local stand_spot = require("commands.stand_spot")

-- Get version dynamically from mod info
local MOD_VERSION = script.active_mods["ai-companion"] or "unknown"

-- WALK_TARGET_WALKABLE_RADIUS (2026-07-24, Zdendys: confirmed real gap -- fac_move_to/
-- go_to() never validated or offset an unwalkable target (water, under a building) --
-- see process_walking_queues' own "TARGET-WALKABILITY FIX" comment below for the full
-- fix. A modest search radius: wide enough to rescue a target that's genuinely just a
-- tile or two into water/a building footprint, not so wide that a badly-chosen target
-- silently teleports the intended destination somewhere far away and unexpected.
local WALK_TARGET_WALKABLE_RADIUS = 3

local function init_storage()
  storage.companion_messages = storage.companion_messages or {}
  -- the nest book made (an older save's seen chunks queued once: commands/nest_book.lua)
  nest_book.ensure()
  storage.companions = storage.companions or {}
  storage.dead_companions = storage.dead_companions or {}
  storage.companion_deaths = nil -- (an earlier build's second death book: the one is dead_companions)
  storage.companion_next_id = storage.companion_next_id or 1
  storage.walking_queues = storage.walking_queues or {}
  storage.context_clear_requests = storage.context_clear_requests or {}
  storage.errors = storage.errors or {}
  storage.companion_markers = storage.companion_markers or {}
  storage.path_requests = storage.path_requests or {}
  -- walk_last_outcome (2026-07-16, Zdendys's fast-giveup directive): one-shot,
  -- consume-once stash of how a fac_move_to()-driven walk ended when
  -- process_walking_queues gives up on it early (see that function's own
  -- giveup_enabled block) -- "approx_arrived" (close enough, <4 tiles, good enough
  -- for most construction per Zdendys) or "unreachable" (still >=4 tiles away).
  -- Read-and-cleared by fac_companion_position's handler (commands/companion.lua)
  -- the same way companion_queue_status already surfaces other async state, so
  -- companion.py's wait_arrive() sees this for FREE on its own already-happening
  -- position poll -- no new RCON round-trip.
  storage.walk_last_outcome = storage.walk_last_outcome or {}
  -- walk_last_arrived (2026-07-26, Zdendys's direct request to stop deferring the
  -- narrow-gap/bootstrap-furnace stall and actually fix it -- see
  -- rare_coal_pair_narrow_gap_stall_2026_07_25.md for the full investigation this
  -- closes): process_walking_queues' own "dist < 2" arrival check (below) clears
  -- storage.walking_queues[cid] the instant it's satisfied, with NO trace left
  -- behind of what q.target actually was. companion.lua's fac_companion_position
  -- exposes q.target as "walk_target" so companion.py's wait_arrive() can accept
  -- arrival relative to a walkability-CORRECTED target, not just the caller's raw
  -- (possibly-inside-a-building's-footprint) one -- but that only works while the
  -- queue still exists. If the mod's own tighter <2 threshold is satisfied before
  -- Python's next poll (a real race: this function runs every tick, Python polls
  -- every 50ms = many ticks at game.speed>1), Python's poll sees walking_queues[id]
  -- already nil, walk_target comes back nil too, and it permanently loses the
  -- corrected point -- stuck comparing only the raw target forever, even though
  -- the companion is already standing within 2 tiles of a DIFFERENT (corrected)
  -- point and will never walk any closer. Confirmed live via the new mid-wait
  -- walk_state sampling (companion.py, same session): active:false from the very
  -- first sample of an affected wait, proving the queue was gone from the start,
  -- not cleared partway through. This one-shot-per-arrival (but NOT consumed --
  -- see the read side, commands/companion.lua -- deliberately left readable across
  -- multiple polls, unlike walk_last_outcome, since it's not a failure notification
  -- that could be misread as fresh) stash closes the race: Python can now recover
  -- the corrected target even after the queue is gone.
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
require("commands.enemies")
require("commands.help")
require("commands.base_map_query")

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

-- Run one tick subsystem defensively: a runtime error (e.g. an invalid
-- prototype-type filter) must NEVER propagate out of on_nth_tick, or it would
-- crash the whole scheduler / the game. Errors are recorded and printed
-- throttled (once per ~5s) instead.
local function guard_tick(name, fn, tick)
  local ok, err = pcall(fn)
  if not ok then
    -- 2026-07-11: was storage.errors[name] = {...} -- a STRING key into the SAME table
    -- init.lua's u.log_error appends to via table.insert (numeric/array keys). Mixing
    -- string and numeric keys in one Lua table makes helpers.table_to_json emit a JSON
    -- OBJECT instead of an array, so /fac_get_errors could come back as a dict (keys like
    -- "1", "harvest") instead of the list every caller expects, crashing any code that
    -- calls .get() on an entry expecting {context,error,tick}. Also silently overwrote
    -- the previous error for the same handler name instead of accumulating history.
    -- Route through the shared u.log_error so this uses the SAME array-style ring buffer
    -- (with its own 50-entry cap) as every other error site in the mod.
    u.log_error(tostring(err), name)
    if tick % 300 == 0 then
      game.print("[AI Companion] " .. name .. " tick error: " .. tostring(err), u.print_color(u.COLORS.error))
    end
  end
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
  guard_tick("combat_renew", combat_loop.renew_all, game.tick)
end)

-- TARGET-WALKABILITY FIX (2026-07-24, Zdendys, live discussion: confirmed real gap --
-- fac_move_to()/go_to() pass a requested (x,y) through completely unvalidated; a
-- target genuinely on water or under a building footprint gets a flat, permanent
-- "no path" from request_walk_path below (its own radius=2 pathfinder tolerance only
-- ever rescues a target that's merely NEAR unwalkable ground, not one that IS
-- unwalkable itself) -- with no fallback to a nearby walkable tile at all. Fixed HERE
-- (once per queue entry, not every tick) rather than in each of the ~7 individual
-- writers of storage.walking_queues (fac_move_to, queues_build's approach walk,
-- task_pool.lua's step-driven movement, etc. -- see fac_move_to's own
-- giveup_enabled comment for that full list) so the fix applies uniformly to all of
-- them from one place. find_non_colliding_position is the SAME primitive
-- find_reachable_resource (queues_gather.lua) already uses for "can the companion
-- stand here" checks -- if q.target is already walkable it returns (very close to)
-- the same position unchanged, so this is a no-op for the ordinary case.
-- follow_player is deliberately EXCLUDED: its own branch just above reassigns
-- q.target to a REAL player's own live position every tick (see that branch's own
-- code) -- always already valid, and re-checking every tick would be wasted work.
-- Gated by q.target_checked so this only runs ONCE per queue entry: confirmed (see
-- this fix's own research pass) every non-follow_player writer of
-- storage.walking_queues always allocates a FRESH table for a new destination
-- (never mutates an existing entry's .target in place), so a stale flag from an
-- earlier, different target can never survive onto a new one.
local function check_target(cid, q, e)
  if q.follow_player or q.target_checked then
    return
  end
  q.target_checked = true
  local ok, corrected = pcall(function()
    return e.surface.find_non_colliding_position("character", q.target, WALK_TARGET_WALKABLE_RADIUS, 0.5)
  end)
  if ok and corrected and u.distance(corrected, q.target) > 0.1 then
    u.log_error(
      string.format(
        "walk target (%.1f,%.1f) for companion %d was not walkable -- retargeting to "
          .. "nearest walkable position (%.1f,%.1f)",
        q.target.x,
        q.target.y,
        cid,
        corrected.x,
        corrected.y
      ),
      "walk_target_retargeted"
    )
    q.target = { x = corrected.x, y = corrected.y }
  end
  -- else: q.target left unchanged -- either it was already walkable, or nothing
  -- walkable exists within WALK_TARGET_WALKABLE_RADIUS; request_walk_path below
  -- will report a genuine no-path in that case, same as before this fix existed
  -- (no regression -- this only ever RESCUES a previously-guaranteed failure, never
  -- introduces a new one).
  -- (never a goal on a belt or a rail: commands/stand_spot.lua)
  stand_spot.fix_goal(cid, q, e, WALK_TARGET_WALKABLE_RADIUS)
end

-- The walk's target this update (a follow_player walk's: the player's position); false
-- when the walk ends here (its queue removed).
local function walk_target(cid, q)
  if q.follow_player then
    local p = game.players[q.follow_player]
    if p and p.valid then
      q.target = { x = p.position.x, y = p.position.y }
    else
      storage.walking_queues[cid] = nil
      return false
    end
  end
  if not q.target then
    storage.walking_queues[cid] = nil
    return false
  end
  return true
end

-- A walk not yet at its target: given up, waiting for its first route, or steered toward
-- its next waypoint (commands/walk_*.lua).
local function walk_on(cid, q, e, dist)
  if walk_end.gave_up(cid, q, e, dist) then
    return
  end
  if walk_path.waits_for_route(cid, q, e) then
    return
  end
  local goal = walk_waypoints.goal(cid, q, e)
  walk_steer.track_waypoint_stall(q)
  local moved = walk_steer.moved(q, e)
  walk_clearing.stuck_scan(q, e, moved)
  walk_steer.count_stuck(q, moved)
  walk_steer.steer(cid, q, e, walk_waypoints.direction(q, e, goal))
end

-- One walking queue's update.
local function walk_one(cid, q)
  local c = u.get_companion(cid)
  if not c then
    storage.walking_queues[cid] = nil
    return
  end
  walk_end.note_taken(cid, q)
  if not walk_target(cid, q) then
    return
  end
  local e = c.entity
  -- (items on the ground she passes are picked up, like the trees in her way --
  -- commands/ground_pick.lua)
  if ground_pick.pick_near(e) > 0 then
    inv_watch.gained(e)
  end
  check_target(cid, q, e)
  if q.no_stand then
    walk_end.no_stand(cid, q, e)
    return
  end
  if q.follow_player then
    -- (near the player, never on a belt or a rail)
    stand_spot.follow_goal(cid, q, e)
  end
  local dist = u.distance(e.position, q.target)
  -- (the trees and rocks in her way: commands/walk_clearing.lua)
  walk_clearing.tick(q, e)
  if dist < u.ARRIVE and stand_spot.walk_on(q, e) then
    -- (arrived but on a belt or a rail: on toward the free goal itself)
    walk_on(cid, q, e, dist)
  elseif dist < u.ARRIVE then
    walk_end.arrive(cid, q, e)
  else
    walk_on(cid, q, e, dist)
  end
end

-- Walking queues: follow a pathfinder route around obstacles when available, with
-- straight-line + perpendicular bypass as the fallback for small obstacles.
local function process_walking_queues()
  if not storage.walking_queues then
    return
  end
  for cid, q in pairs(storage.walking_queues) do
    walk_one(cid, q)
  end
end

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
  guard_tick("crash_site", crash_site_start.tick, ev.tick)
  -- Process all tick-based queues (each guarded so one failure can't kill the rest)
  guard_tick("harvest", queues.tick_harvest_queues, ev.tick)
  guard_tick("gather", queues.tick_gather_queues, ev.tick)
  guard_tick("fuel", queues.tick_fuel_queues, ev.tick)
  guard_tick("craft", queues.tick_craft_queues, ev.tick)
  guard_tick("build", queues.tick_build_queues, ev.tick)
  guard_tick("walking", process_walking_queues, ev.tick)
  -- never standing still on a belt or a rail (commands/stand_spot.lua)
  guard_tick("stand_spot", stand_spot.tick, ev.tick)
  guard_tick("orphan_mining", queues.tick_orphan_mining_cleanup, ev.tick)
  guard_tick("task_pool", task_pool.tick, ev.tick)
  -- the pole route searches (commands/pole_route.lua): not tied to a companion
  guard_tick("pole_route", pole_route.tick, ev.tick)
  -- the mod's own fuel upkeep (upkeep.lua): after the pool's tick, so its reservations
  -- of newly mined coal come first; its tasks enter the pool for the next tick
  guard_tick("upkeep", upkeep.tick, ev.tick)
  -- the base map's rolling sweep (commands/base_map.lua)
  guard_tick("base_map", base_map.tick, ev.tick)
  -- the map the companions and the radars saw (commands/seen_map.lua)
  guard_tick("seen_map", seen_map.tick, ev.tick)
  -- the enemy structures of the chunks newly seen (commands/nest_book.lua)
  guard_tick("nest_book", nest_book.tick, ev.tick)
  -- the companions' combat loop, before the spiral (commands/combat_loop.lua)
  guard_tick("combat", combat_loop.tick, ev.tick)
  -- the scout's spiral, walked by the mod itself (commands/scout_spiral.lua)
  guard_tick("scout_spiral", scout_spiral.tick, ev.tick)
  -- last: after every queue had its turn this tick (commands/activity.lua)
  guard_tick("activity", activity.tick, ev.tick)
end)
