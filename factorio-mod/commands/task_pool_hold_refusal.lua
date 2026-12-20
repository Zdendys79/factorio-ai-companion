-- Whether a step a fight holds is refused rather than held again (factorio-ai docs/combat.md 3.7;
-- P4: no step walks her back into a danger she met, P8: a held step ends; commands/task_pool.lua
-- hold_for_fight). Its cause, or nil (held):
-- - its place lies in a seen nest's danger (the siting rule's, nest_book.danger_at) or a camp's
--   (roam_book.camp_at): at once;
-- - fights held it HOLD_LIMIT times (counted per task and step, with the places she stood at:
--   t.fight_holds[cursor]) -- named by the danger those places lay in, judged on the way she
--   really walked: a seen nest's (nest_book.danger_at) or a group she fled from (roam_book). A
--   hold by the group's clearing order (`ordered`: commands/nest_clear.lua) is not counted: the
--   order holds every step she has, none of them met a danger on its way.
--   why(e, t, place, ordered)  -- the cause, the hold counted when none
local nest_book = require("commands.nest_book")
local roam_book = require("commands.roam_book")

local M = {}

M.HOLD_LIMIT = 3 -- holds of one step by fights before it is refused

-- The danger the places she was held at lie in, as words, or nil.
local function met(si, places)
  for _, p in ipairs(places) do
    local nest = nest_book.danger_at(si, p)
    if nest then
      return string.format("the danger of the seen %s at (%.0f,%.0f)", nest.name, nest.x, nest.y)
    end
    local group = roam_book.at(si, p)
    if group then
      return string.format("a group fled from at (%.0f,%.0f)", group.x, group.y)
    end
  end
  return nil
end

function M.why(e, t, place, ordered)
  local si = e.surface.index
  local nest = place and nest_book.danger_at(si, place)
  if nest then
    local text = "its place (%.0f,%.0f) lies in the danger of the seen %s at (%.0f,%.0f)"
    return string.format(text, place.x, place.y, nest.name, nest.x, nest.y)
  end
  local camp = place and roam_book.camp_at(si, place)
  if camp then
    local text = "its place (%.0f,%.0f) lies in the danger of the camp of %d units at (%.0f,%.0f)"
    return string.format(text, place.x, place.y, camp.units or 0, camp.x, camp.y)
  end
  if ordered then
    return nil
  end
  t.fight_holds = t.fight_holds or {}
  local holds = t.fight_holds[t.cursor] or { count = 0, places = {} }
  t.fight_holds[t.cursor] = holds
  holds.count = holds.count + 1
  holds.places[#holds.places + 1] = { x = e.position.x, y = e.position.y }
  if holds.count < M.HOLD_LIMIT then
    return nil
  end
  local danger = met(si, holds.places)
  return string.format(
    "fights held it %d times%s",
    holds.count,
    danger and (" on its way, in " .. danger) or ""
  )
end

return M
