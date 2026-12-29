-- What of a magazine the fill of a turret can get now (commands/upkeep_turret.lua).
--
-- What: for a `fill` {cid, c, rank, steps (arms_kept.fill_steps)}: lies_ready(fill, magazine) -- what lies
-- at hand of it; to_be_had(fill, magazine, lack, keep) -- that and what her hands make of what is at hand.
local AtHand = require("commands.arms_at_hand")
local ArmsKept = require("commands.arms_kept")
local Policy = require("commands.hand_craft_policy")
local Fit = require("commands.recipe_fit")

local M = {}

-- The `magazine`s her hands make now of what is at hand for the `fill`; while the hand-craft rule lets them
-- wait, only those of a step that may craft them all the same (`keep`), a first load at most.
local function craftable(fill, magazine, keep)
  local cid, c, rank = fill.cid, fill.c, fill.rank
  local recipe = c.entity.force.recipes[magazine]
  local waits = Policy.reason(magazine) == "waits"
  if not (recipe and recipe.enabled) or waits and not keep then
    return 0
  end
  for _, ingredient in pairs(recipe.ingredients) do -- (one not there at all: no place is judged for the rest)
    if AtHand.at_most(cid, c, ingredient.name, rank) < ingredient.amount
      and not ArmsKept.is_ammo(ingredient.name) then
      return 0
    end
  end
  local crafts = math.huge
  for _, ingredient in pairs(recipe.ingredients) do
    local name, amount = ingredient.name, ingredient.amount
    local ready = ArmsKept.is_ammo(name) and M.to_be_had(fill, name, math.huge, false)
      or AtHand.at_hand(cid, c, name, amount, rank)
    crafts = math.min(crafts, math.floor(ready / amount))
  end
  local made = crafts * Fit.yield_of(recipe, magazine)
  return waits and math.min(made, ArmsKept.first_fill()) or made
end

-- The `magazine`s that lie ready for the `fill` beyond her own arms.
function M.lies_ready(fill, magazine)
  local lies = AtHand.at_hand(fill.cid, fill.c, magazine, 1, fill.rank)
  return lies - ArmsKept.kept(fill.c, magazine, fill.steps)
end

-- How many of `lack` `magazine`s can be had now beyond her own arms (P28), 0 for none, for the `fill`
-- {cid, c, rank, steps (arms_kept.fill_steps)}; `keep`: its step crafts them past the hand-craft rule's
-- "waits", as it does the magazine it asks for an empty turret and never what that one is crafted of.
function M.to_be_had(fill, magazine, lack, keep)
  local ready = M.lies_ready(fill, magazine)
  if ready < lack then
    ready = ready + craftable(fill, magazine, keep)
  end
  return math.max(0, math.min(lack, ready))
end

return M
