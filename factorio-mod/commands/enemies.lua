-- The enemies' map setting (factorio-ai docs/combat.md 3.1, P28: the enemies play at the game's
-- normal aggression). A new map takes it from its map-gen settings; a run on a save made peaceful
-- sets it here, once at the run's start (the run's setup; RCON from Python is read-only).
--
-- /fac_enemies                  -> the setting read: {surfaces = {{name, peaceful}}, evolution,
--                                  expansion, evolution_factor}
-- /fac_enemies normal|peaceful  -> set and read back, plus mode and ok (the read-back matches):
--   normal   = peaceful mode off on every surface, evolution and expansion on (the game's
--              default preset; their numbers stay the map's);
--   peaceful = peaceful mode on on every surface (evolution and expansion left as they are).
-- A setting is a run's start condition: it is refused (and logged) once the run made its first
-- decision -- a task submitted or a research set (storage.run_decided) since the run started (a
-- new game, or /fac_task_cancel all, with which a run on a loaded save begins).
local u = require("commands.init")

local M = {}

local MODES = { normal = true, peaceful = true }

-- The run made a decision: the setting is closed from now on.
function M.note_decision()
  storage.run_decided = storage.run_decided or game.tick
end

-- A run starts on a loaded save: the setting is open again.
function M.note_run_start()
  storage.run_decided = nil
end

-- The setting as the game holds it now.
function M.read()
  local surfaces = {}
  for _, surface in pairs(game.surfaces) do
    surfaces[#surfaces + 1] = { name = surface.name, peaceful = surface.peaceful_mode }
  end
  local settings = game.map_settings
  local first = game.surfaces[1]
  return {
    surfaces = surfaces,
    evolution = settings.enemy_evolution.enabled,
    expansion = settings.enemy_expansion.enabled,
    evolution_factor = first and game.forces.enemy.get_evolution_factor(first) or nil,
  }
end

-- Whether the setting `read` is the one `mode` asks for.
function M.matches(mode, read)
  local peaceful = mode == "peaceful"
  for _, surface in ipairs(read.surfaces) do
    if surface.peaceful ~= peaceful then
      return false
    end
  end
  return peaceful or (read.evolution and read.expansion)
end

-- The setting `mode` applied to the game and logged as a map setting.
function M.set(mode)
  local peaceful = mode == "peaceful"
  for _, surface in pairs(game.surfaces) do
    surface.peaceful_mode = peaceful
  end
  if not peaceful then
    game.map_settings.enemy_evolution.enabled = true
    game.map_settings.enemy_expansion.enabled = true
  end
  log("[ai-companion] map setting: enemies " .. mode .. " (tick " .. game.tick .. ")")
end

commands.add_command("fac_enemies", nil, function(cmd)
  u.safe_command(function()
    local mode = u.words(cmd.parameter)[1]
    if mode == nil then
      u.json_response(M.read())
      return
    end
    if not MODES[mode] then
      u.json_response({ error = "usage: /fac_enemies [normal|peaceful]" })
      return
    end
    if storage.run_decided then
      log(
        "[ai-companion] map setting refused: enemies "
          .. mode
          .. " after the run's first decision (tick "
          .. storage.run_decided
          .. ")"
      )
      u.json_response({ error = "the run decided already (tick " .. storage.run_decided .. ")" })
      return
    end
    M.set(mode)
    local read = M.read()
    read.mode = mode
    read.ok = M.matches(mode, read)
    u.json_response(read)
  end)
end)

return M
