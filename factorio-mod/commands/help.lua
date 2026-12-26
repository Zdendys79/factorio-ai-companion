-- AI Companion - Help
local u = require("commands.init")
local faults = require("commands.faults")

-- Version command
commands.add_command("fac_version", nil, function()
  u.safe_command(function()
    local version = script.active_mods["ai-companion"] or "unknown"
    u.json_response({ version = version, factorio = script.active_mods["base"] or "unknown" })
    game.print("[AI Companion] v" .. version, u.print_color(u.COLORS.system))
  end)
end)

-- /fac_get_errors: what commands/faults.lua counted since the run began, by context -- the errors
-- (counts), the code faults (faults), the faults in play (play_faults), the usual events (info_counts),
-- the last messages of each context (samples) and the same in one list by tick (errors).
commands.add_command("fac_get_errors", nil, function()
  u.safe_command(function()
    u.json_response({
      errors = faults.recent(),
      counts = storage.error_counts or {},
      samples = storage.error_samples or {},
      info_counts = storage.info_counts or {},
      faults = storage.fault_counts or {},
      play_faults = storage.play_fault_counts or {},
    })
  end)
end)

local function help_reply()
  local version = script.active_mods["ai-companion"] or "unknown"
  u.json_response({
    version = version,
    commands = 50,
    categories = {
      "building",
      "chat",
      "companion",
      "context",
      "controller",
      "item",
      "move",
      "research",
      "resource",
      "world",
    },
    building = {
      "bar",
      "can_place",
      "empty",
      "fill",
      "fuel",
      "info",
      "place",
      "recipe",
      "remove",
      "rotate",
    },
    chat = { "get", "say" },
    companion = { "disappear", "health", "inventory", "position", "spawn" },
    context = { "clear", "check" },
    controller = { "cancel" },
    item = { "craft", "hand_crafts", "pick", "recipes" },
    move = { "follow", "stop", "to" },
    research = { "get", "progress", "set" },
    resource = { "list", "mine", "nearest" },
    world = { "nearest", "reserve_tiles", "scan" },
    player = {
      "/fac <msg>",
      "/fac <id> <msg>",
      "/fac spawn",
      "/fac list",
      "/fac kill",
      "/fac clear",
      "/fac name",
    },
  })
end

commands.add_command("fac_help", nil, function()
  u.safe_command(help_reply)
end)
