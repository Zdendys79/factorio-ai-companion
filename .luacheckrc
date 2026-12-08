-- Clean Code rules for the mod (factorio-ai CLAUDE.md "Code", .claude/skills/clean-code/SKILL.md).
-- Run on the files a change touches: luacheck <files>  (the pre-commit hook does).
std = "lua52"                 -- Factorio's Lua is 5.2
max_line_length = 110
max_cyclomatic_complexity = 15
codes = true
-- the engine's globals the mod reads; the mod defines no global of its own (every name local)
read_globals = {
  "script", "defines", "rcon", "commands", "helpers", "prototypes", "rendering", "remote",
  "settings", "serpent", "log", "localised_print", "table_size", "data", "mods", "util",
}
-- written: the mod's persistent table, and the game object's settable fields (surfaces, forces ...)
globals = { "storage", "game" }
exclude_files = { "factorio-mod/locale/**" }
