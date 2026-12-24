-- The companions for a read-only console command (factorio-ai): where a companion stands, by id.
-- "The first character without a player" is any companion -- the scout (commands/scout.lua)
-- too, far from the base.
-- remote.call("fac_companions", "position", cid) -> {x, y} or nil.
-- remote.call("fac_companions", "watch") -> their fights and deaths (commands/combat_log.lua) and
--   the magazines the base keeps (commands/upkeep_turret.lua kept_magazines), those of them only a
--   clearing asks (`magazines_asked`: asked_magazines) and the arms beyond the plain magazine the base
--   keeps (`techniques`: {[item] = count}, the production plan's demand of them): the worm techniques'
--   items the companions' keeps ask for (arms_keep.item) and the stronger magazines of the turrets
--   (upkeep_turret.stronger_magazines).
local combat_log = require("commands.combat_log")
local Turret = require("commands.upkeep_turret")
local ArmsKeep = require("commands.arms_keep")
local tools = require("commands.combat_tools")

-- The arms beyond the plain magazine the base keeps (module header).
local function techniques()
  local out = Turret.stronger_magazines()
  for _, c in pairs(storage.companions or {}) do
    if c.entity and c.entity.valid then
      for _, item in ipairs({ tools.GRENADE, tools.TURRET }) do
        out[item] = (out[item] or 0) + ArmsKeep.item(c, item)
      end
    end
  end
  return out
end

remote.add_interface("fac_companions", {
  watch = function()
    local read = combat_log.watch()
    read.magazines = Turret.kept_magazines()
    read.magazines_asked = Turret.asked_magazines()
    read.techniques = techniques()
    return read
  end,
  position = function(cid)
    -- (the record itself: init.get_companion books a death, a read must change nothing)
    local c = storage.companions and storage.companions[cid]
    if c and c.entity and c.entity.valid then
      return { x = c.entity.position.x, y = c.entity.position.y }
    end
    return nil
  end,
})
