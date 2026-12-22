-- Job-end events for the factorio-ai caller (2026-11-18, Zdendys: "synchronise these
-- events between the mod and Python").
--
-- RCON is request/response only: the mod cannot call Python. But it can write a file:
-- every job end -- a task-pool task done / failed / cancelled -- is appended as one JSON
-- line to script-output/ai-companion/events.jsonl (helpers.write_file, for_player 0: the
-- dedicated server's own output), and the caller waits on that file for its job's line
-- instead of polling the job's status over RCON until a real-time timeout. A line:
--   {"seq": N, "tick": T, "kind": "task", "id": task_id, "cid": cid,
--    "status": "done" | "failed" | "cancelled", "error": reason or nil}
-- The file holds the current session only (its first event rewrites it). seq grows by one
-- per event and survives a save (storage.event_seq), so a reader tells
-- new lines from old ones. The last RING events are also kept in storage.events and read
-- by /fac_events <since_seq> -- the fallback when the file cannot be read.
--
-- The game's build and removal events feed the base map (commands/base_map.lua): every
-- building of the players' forces, whoever built or removed it. on_object_destroyed is
-- control.lua's (one handler per event): it calls base_map.on_destroyed too. The enemies' events
-- feed the attack book (commands/attack_book.lua) and the nest book (commands/nest_book.lua); a
-- death goes to the attack book, the base map and -- a companion's -- the combat log
-- (commands/combat_log.lua; the nest book learns of any destruction from on_object_destroyed) --
-- and every hook of M.died_hooks (a backline turret's under a pick-up: the clearing,
-- commands/nest_backline_place.lua, its hook added by control.lua).
local u = require("commands.init")
local base_map = require("commands.base_map")
local attack_book = require("commands.attack_book")
local nest_book = require("commands.nest_book")
local combat_log = require("commands.combat_log")

local M = {}

-- What else hears a death, added at load by control.lua: a module this one must not require (its
-- requires lead back here: commands/nest_backline_place.lua).
M.died_hooks = {}

local BUILT_EVENTS = {
  "on_built_entity",
  "on_robot_built_entity",
  "on_space_platform_built_entity",
  "script_raised_built",
  "script_raised_revive",
  "on_entity_cloned",
}
local REMOVED_EVENTS = {
  "on_player_mined_entity",
  "on_robot_mined_entity",
  "on_space_platform_mined_entity",
  "script_raised_destroy",
}

-- Each named event that this game version defines registered to `handler`; one it does not
-- define is logged (a version without space platforms).
local function register(names, handler)
  for _, name in ipairs(names) do
    local id = defines.events[name]
    if id then
      script.on_event(id, handler)
    else
      log("[ai-companion] events: no event " .. name .. " in this game version -- not registered")
    end
  end
end

register(BUILT_EVENTS, base_map.on_built)
register(REMOVED_EVENTS, base_map.on_removed)
script.on_event(defines.events.on_entity_died, function(ev)
  attack_book.on_died(ev)
  base_map.on_removed(ev)
  combat_log.on_died(ev)
  for _, hook in ipairs(M.died_hooks) do
    hook(ev)
  end
end)
script.on_event(defines.events.on_entity_damaged, function(ev)
  if ev.entity.valid and ev.entity.type == "character" then
    combat_log.on_hit(ev)
  else
    attack_book.on_damaged(ev)
  end
end, attack_book.DAMAGE_FILTERS)
script.on_event(defines.events.on_biter_base_built, nest_book.on_base_built)

M.FILE = "ai-companion/events.jsonl"
local RING = 200
-- the first event after the game loaded (a server start, a save loaded) starts the file
-- afresh, the later ones append: the file holds this session only and never grows past
-- it. A module local -- not storage: it is no game state (the file is the server's own)
local session_started = false

-- Record one event (the module header); its table gains seq and tick.
function M.emit(ev)
  storage.event_seq = (storage.event_seq or 0) + 1
  storage.events = storage.events or {}
  ev.seq = storage.event_seq
  ev.tick = game.tick
  local ring = storage.events
  ring[#ring + 1] = ev
  if #ring > RING then
    table.remove(ring, 1)
  end
  local ok, err = pcall(function()
    helpers.write_file(M.FILE, helpers.table_to_json(ev) .. "\n", session_started, 0)
  end)
  if ok then
    session_started = true
  else
    u.log_error("event not written: " .. tostring(err), "events")
  end
end

-- /fac_events <since_seq>: the kept events with seq above since_seq, oldest first.
commands.add_command("fac_events", nil, function(cmd)
  u.safe_command(function()
    local since = tonumber(cmd.parameter) or 0
    local out = {}
    for _, ev in ipairs(storage.events or {}) do
      if ev.seq > since then
        out[#out + 1] = ev
      end
    end
    u.json_response({ seq = storage.event_seq or 0, events = out })
  end)
end)

return M
