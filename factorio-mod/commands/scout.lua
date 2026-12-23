-- The scout (factorio-ai docs/second_helper_serine.md, "The scout"; game rule 50 (1), Zdendys:
-- the second helper walks a spiral round the base from the start, its radius growing, out to
-- about 2000 tiles and on while she has no other work, so the deposits, wells, water and cliffs
-- are known before they are needed).
--
-- A companion with the role "scout" takes no team task (team.pick skips her); the mod walks her
-- along the spiral (commands/scout_spiral.lua). Once her spiral has covered its due radius Python
-- makes her a "rover" (P2: she builds): she takes team tasks like any helper and walks her spiral
-- on only while she has none (scout_spiral.lua). What she sees is booked as for every companion
-- (commands/seen_map.lua).
--
-- /fac_companion_role <cid> <scout|rover|none> -> {id, role}
local u = require("commands.init")
local command_args = require("commands.command_args")
local threat = require("commands.combat_threat")

commands.add_command("fac_companion_role", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^%s*(%S+)%s*(%S*)")
    if not id then
      return
    end
    local role = args[2] ~= "none" and args[2] or nil
    if role and (role == "builder" or not threat.ROLES[role]) then
      u.json_response({ error = "usage: /fac_companion_role <cid> <scout|rover|none>" })
      return
    end
    c.role = role
    u.json_response({ id = id, role = c.role or "none" })
  end)
end)
