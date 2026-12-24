-- The arms kept for a nest or a camp whose kit nobody makes are anybody's again (factorio-ai docs/combat.md
-- 3.5; P28: no turret lies idle for a fight that does not come).
--
-- Why: what a fight takes of each member stays hers while its target stands (commands/arms_asks.lua); that
-- its kit is beyond what the base makes only the controller knows (src/rl/clearing_kit.py). The next
-- judgement of the target asks for them again.
-- What: /fac_arms_release [camp] <x> <y> -> {released = whether that nest or camp is booked}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local roam_book = require("commands.roam_book")
local Asks = require("commands.arms_asks")

-- The nest or camp the words `w` name ([camp] <x> <y>) as arms_asks' target, or nil.
local function target_of(w)
  local camp = w[1] == "camp" and table.remove(w, 1) ~= nil
  local x, y = tonumber(w[1]), tonumber(w[2])
  local si = game.surfaces[1].index -- (the base's: the clearings')
  if not (x and y) then
    return nil
  elseif camp then
    local rec = roam_book.camp_at(si, { x = x, y = y })
    return rec and { camp = rec.id }
  end
  local parts = nest_book.members(si, { x = x, y = y })
  if not parts then
    return nil
  end
  local units = {}
  for _, rec in ipairs(parts) do
    units[rec.unit] = true
  end
  return { units = units }
end

commands.add_command("fac_arms_release", nil, function(cmd)
  u.safe_command(function()
    local target = target_of(u.words(cmd.parameter))
    if target then
      Asks.drop(target)
    end
    u.json_response({ released = target ~= nil })
  end)
end)
