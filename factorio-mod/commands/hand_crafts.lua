-- Her hand crafts: each booked per recipe, and the research triggers a player's craft would
-- fire (factorio-ai: hand crafting is to be minimised, P3).
--
-- Why: a scripted companion's craft fires no "craft-item" research trigger, and the count of
-- her hand crafts is the metric of P3 (/fac_item_hand_crafts reads it).
-- What: note(cid, recipe, crafted) books the crafts; fire_triggers(force, item, crafted)
-- researches a craft-item trigger tech this craft completes.
local u = require("commands.init")

local M = {}

-- Count a companion's hand crafts per recipe (docs/production_for_every_item.md, factorio-ai:
-- hand crafting is to be minimised -- the count per episode is its metric; /fac_item_
-- hand_crafts reads it): storage.hand_crafts = {[cid] = {[recipe] = crafts begun}}.
function M.note(cid, recipe, crafted)
  if not cid or not recipe or (crafted or 0) < 1 then
    return
  end
  storage.hand_crafts = storage.hand_crafts or {}
  storage.hand_crafts[cid] = storage.hand_crafts[cid] or {}
  local book = storage.hand_crafts[cid]
  book[recipe] = (book[recipe] or 0) + crafted
end

-- The "craft-item" research trigger of a tech still open (enabled, not researched), or nil.
local function open_craft_trigger(tech)
  if not tech.enabled or tech.researched then
    return nil
  end
  local rt = tech.prototype.research_trigger
  if rt and rt.type == "craft-item" then
    return rt
  end
  return nil
end

-- The item name a craft-item trigger names (an item id table or a plain name).
local function craft_trigger_item(rt)
  return type(rt.item) == "table" and (rt.item.name or rt.item[1]) or rt.item
end

-- Factorio 2.0 "craft-item" research triggers fire only when a PLAYER completes a
-- craft; a headless scripted companion's begin_crafting does NOT fire them, so a
-- crafted item that should unlock a technology (e.g. crafting a lab unlocks the
-- automation-science-pack recipe) leaves the tech enabled-but-unresearched. This
-- compensates: after the companion REALLY crafts an item (ingredients consumed via
-- begin_crafting), research any matching craft-item trigger tech whose prereqs are
-- met. NOT a cheat -- the item was genuinely produced through game mechanics; this
-- only replicates the craft event a connected player would have generated. Items
-- producible by machines (plates from furnaces) already fire their triggers normally.
function M.fire_triggers(force, item_name, crafted)
  if not item_name or (crafted or 0) < 1 then
    return
  end
  for _, tech in pairs(force.technologies) do
    local rt = open_craft_trigger(tech)
    if rt and craft_trigger_item(rt) == item_name then
      -- Only THIS hand-craft counts. Do NOT read item_production_statistics: that is CUMULATIVE
      -- MACHINE output (plates from furnaces, etc.) and would complete a craft-item trigger from
      -- production the player never hand-crafted = a cheat. Machine-produced trigger items already
      -- fire their triggers via the engine; this path only replicates the on_player_crafted_item
      -- trigger the engine skips for a SCRIPTED companion craft.
      if (crafted or 0) >= (rt.count or 1) then
        tech.researched = true
        game.print(
          "[companion] crafted " .. item_name .. " -> trigger tech researched: " .. tech.name,
          u.print_color(u.COLORS.system)
        )
      end
    end
  end
end

return M
