-- The arms a lost fight takes of the group: only those with which it is won (factorio-ai docs/combat.md 3.5;
-- P28), asked by the clearing's judge (nest_safety.lua).
--
-- Why: an upgrade named because a member lacks it was made, and the same nest refused again, now for the
-- next one, and at last for none: every plate of them spent for no fight won.
-- What: short(group, why, lost, nest) -- the fight refused for `why` judged again (`lost(group)`: why it is
-- lost, nil once won) with the upgrades of arms_kept.UPGRADES its members lack in their hands, on copies of
-- the members (armed_with: what those judgements ask is asked of no member):
-- - those whose recipe is unlocked win it: "arms: #cid needs N item (why)" and the records of the fewest of
--   them that still win, the cheapest kept first (the order of UPGRADES), for every member who lacks one
--   (step_cause.need, also), asked of her as her part of the fight's kit (arms_asks.want): one kit holds
--   them all, beside what else the fight takes of her; third nil, fourth the group so armed: its judge counts
--   what the fight takes besides (nest_safety.arms_short), each member's `coming`: the rounds of the stronger
--   magazines asked with her arms, which are no more of her kit's plain ones;
-- - else nil, nil and the recipes still locked -- of the gun turret, the grenade (TOOLS) and the upgrades --
--   among the fewest arms with which it is won: the research to wish; nil: no arms win it.
-- research(group, lost, nest) -- those recipes alone, for a fight known as lost that nobody ordered;
-- research_kept(parts) -- as last judged there.
-- More arms never lose a fight fewer win: all of them are judged first, then each is left out in turn.
-- Each such judgement is as dear as the refused one, and the clearing asks for the same nest again and again:
-- the answer for a nest (`nest`: {parts, evo, near} its judge took; nil: a fight kept nowhere, as a camp's)
-- stays on the book's record of its first structure (nest_book: arms_judged = {key, items, research}), gone
-- with it, and is taken from there while what can change it (key_of) is the same.
local ArmsKept = require("commands.arms_kept")
local combat_arms = require("commands.combat_arms")
local Asks = require("commands.arms_asks")
local numbers = require("commands.combat_numbers")
local spent_rule = require("commands.nest_spent")
local step_cause = require("commands.step_cause")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")

local M = {}

-- what the group fights with beside its gun, never carried as an upgrade: a fight is judged as if it were
-- researched (combat_tools.usable), its count is that judge's own
local TOOLS = { { item = tools.TURRET, tool = true }, { item = tools.GRENADE, tool = true } }

local EVOLUTION_STEP = 0.01 -- (the units' kinds count at once, their spawn cooldown and health by this)

-- How many of `upgrade` member `m` is to have while she lacks it, or nil: she has it, or a better one.
local function lacked(m, upgrade)
  for _, better in ipairs(upgrade.above or {}) do
    if ArmsKept.carries(m.e, better) then
      return nil
    end
  end
  local keep = upgrade.keep or 1
  return ArmsKept.carried(m.e, upgrade.item) < keep and keep or nil
end

-- Whether the force of member `m` can make `upgrade`.
local function unlocked_for(m, upgrade)
  local recipe = m.e.force.recipes[upgrade.item]
  return recipe ~= nil and recipe.enabled
end

-- The upgrades a member of `group` lacks; `unlocked`: those alone whose recipe her force has, else the tools
-- it may not use yet before them (the last is left out first: an upgrade the tools win without is not asked).
local function lacking(group, unlocked)
  local out = {}
  for _, tool in ipairs(unlocked and {} or TOOLS) do
    out[#out + 1] = not tools.usable(group, tool.item) and tool or nil
  end
  for _, upgrade in ipairs(ArmsKept.UPGRADES) do
    local wanted = false
    for _, m in ipairs(group) do
      wanted = wanted or ((unlocked_for(m, upgrade) or not unlocked) and lacked(m, upgrade) ~= nil)
    end
    out[#out + 1] = wanted and upgrade or nil
  end
  return out
end

-- Member `m` as she fights with those of `upgrades` she lacks: a copy, its numbers of the better kit;
-- `coming`: the rounds of the magazines among them, those of that kind she has counted there alone.
local function armed_with(m, upgrades)
  local coming = 0
  local kit = { gun = m.kit.gun, ammo = m.kit.ammo, armor = m.kit.armor, rounds = m.kit.rounds }
  for _, upgrade in ipairs(upgrades) do
    local item = upgrade.item
    if not upgrade.tool and lacked(m, upgrade) then
      if ArmsKept.is_ammo(item) then
        local better = ArmsKept.stronger(item, kit.ammo)
        local worth = combat_arms.magazine_rounds(kit.ammo, better) / prototypes.item[kit.ammo].magazine_size
        local size = combat_arms.magazine_rounds(item, better)
        local has = ArmsKept.carried(m.e, item)
        kit.ammo, kit.rounds = better, math.max(0, math.floor(kit.rounds * worth - has * size))
        coming = coming + lacked(m, upgrade) * size
      else
        kit[prototypes.item[item].type] = item -- (a gun or an armor: the kit's own names)
      end
    end
  end
  local nums = numbers.for_her(kit.gun, kit.ammo, kit.armor, m.e.force)
  return { cid = m.cid, c = m.c, e = m.e, kit = nums and kit or m.kit, nums = nums or m.nums,
    coming = nums and coming or 0 }
end

-- The members of `group` so armed.
local function all_armed(group, upgrades)
  local armed = {}
  for i, m in ipairs(group) do
    armed[i] = armed_with(m, upgrades)
  end
  return armed
end

-- Whether the group wins with `upgrades` (none: the refused fight itself).
local function wins(group, upgrades, lost)
  local armed = all_armed(group, upgrades)
  armed.researched = {}
  for _, upgrade in ipairs(upgrades) do
    armed.researched[upgrade.item] = upgrade.tool
  end
  return #upgrades > 0 and lost(armed) == nil
end

-- The fewest of `upgrades` that still win, the last left out first; nil: all of them do not.
local function fewest(group, upgrades, lost)
  if not wins(group, upgrades, lost) then
    return nil
  end
  for i = #upgrades, 1, -1 do
    local upgrade = table.remove(upgrades, i)
    if not wins(group, upgrades, lost) then
      table.insert(upgrades, i, upgrade)
    end
  end
  return upgrades
end

-- What can change the answer for `group` at the nest `nest`, as one text: each member's kit and what she
-- lacks, the upgrades unlocked, the strength of their arms (their research, the gun turret's, the grenade's:
-- nest_spent.arms), the nest's structures, the units met there -- their number at the strength they proved,
-- their kinds, whether they come in parts -- and the evolution in steps.
local function key_of(group, nest)
  local arms, near = spent_rule.arms(group), nest.near
  local out = { arms.fire, arms.armour, arms.turret, arms.grenade }
  for _, m in ipairs(group) do
    out[#out + 1] = string.format("#%d %s %s %s", m.cid, m.kit.gun, m.kit.ammo, m.kit.armor)
    for _, upgrade in ipairs(ArmsKept.UPGRADES) do
      local open = unlocked_for(m, upgrade) and "" or "-locked"
      out[#out + 1] = (lacked(m, upgrade) and "lacks" or "has") .. open
    end
  end
  for _, tool in ipairs(TOOLS) do
    out[#out + 1] = tools.usable(group, tool.item) and "usable" or "locked"
  end
  for _, rec in ipairs(nest.parts) do
    out[#out + 1] = rec.unit
  end
  local kinds = units.kinds_of(nest.parts, nest.evo, near)
  table.sort(kinds)
  out[#out + 1] = table.concat(kinds, " ")
  out[#out + 1] = units.fought(nest.parts, near)
  out[#out + 1] = units.in_parts(nest.parts, near) and "in parts" or "whole"
  out[#out + 1] = near.strength .. " " .. math.floor(nest.evo / EVOLUTION_STEP)
  return table.concat(out, " ")
end

-- The recipes still locked among the fewest arms with which `group` wins, or nil: none do.
local function researches(group, lost)
  local set = fewest(group, lacking(group, false), lost)
  local out = {}
  for _, upgrade in ipairs(set or {}) do
    out[#out + 1] = not unlocked_for(group[1], upgrade) and upgrade.item or nil
  end
  return set and out
end

-- The refused fight judged with better arms: `items` = {[the name of an upgrade it takes] = true}, or
-- `research` = the recipes to research for it (nil: no arms win it).
local function judged(group, lost)
  local set = fewest(group, lacking(group, true), lost)
  if not set then
    return { research = researches(group, lost) }
  end
  local items = {}
  for _, upgrade in ipairs(set) do
    items[upgrade.item] = true
  end
  return { items = items }
end

-- ... kept on the nest's record while nothing that can change it has changed.
local function answer(group, lost, nest)
  if not nest then
    return judged(group, lost)
  end
  local record, key = nest.parts[1], key_of(group, nest)
  if not record.arms_judged or record.arms_judged.key ~= key then
    record.arms_judged = judged(group, lost)
    record.arms_judged.key = key
  end
  return record.arms_judged
end

function M.research(group, lost, nest)
  return answer(group, lost, nest).research
end

-- ... as last judged for the nest of `parts`, or nil: never, or no arms win it.
function M.research_kept(parts)
  local kept = parts[1] and parts[1].arms_judged
  return kept and kept.research or nil
end

function M.short(group, why, lost, nest)
  local found = answer(group, lost, nest)
  if not found.items then
    return nil, nil, found.research
  end
  local words, short
  local taken = {}
  for _, upgrade in ipairs(ArmsKept.UPGRADES) do
    taken[#taken + 1] = found.items[upgrade.item] and upgrade or nil
    for _, m in ipairs(group) do
      local keep = found.items[upgrade.item] and lacked(m, upgrade)
      if keep then
        words = words or string.format("arms: #%d needs %d %s (%s)", m.cid, keep, upgrade.item, why)
        local held = ArmsKept.carried(m.e, upgrade.item)
        Asks.want(m, upgrade.item, keep, held)
        short = step_cause.also(short, step_cause.need("arms", m.cid, upgrade.item, keep, held))
      end
    end
  end
  return words, short, nil, words and all_armed(group, taken)
end

return M
