-- The ruins of an attack: every building it cost the base as it stood (factorio-ai docs/combat.md 3.6;
-- P28) -- for commands/attack_book.lua, whose records keep them.
--
-- Why: the rebuild (Python, through the build queue) places again what the attack took, with the settings it
-- had; those are readable only while the building dies.
-- What:
-- - keep(rec, e): the dying building `e` kept in the attack's record `rec` (rec.ruins), once a spot -- one
--   placed again and lost again replaces its earlier ruin --, at most RUINS_MAX, more only counted: its
--   settings in the words of a build plan's piece (build_plan.lua);
-- - fallen(rec, surface): the ruins of `rec` that do not stand again on `surface`;
-- - tell_unkept(rec): how many it lost past RUINS_MAX, logged once.
local chest_roles = require("commands.chest_roles")
local kinds = require("commands.entity_kinds")
local Fit = require("commands.recipe_fit")

local M = {}

M.RUINS_MAX = 32 * 32 -- lost buildings an attack keeps as they stood: a chunk of one-tile ones

-- The name of what an inserter's filter names (`filter`: {name = its name or its prototype}), or
-- nil: none.
local function named(filter)
  local name = filter and filter.name
  return type(name) == "string" and name or (name and name.name) or nil
end

-- The recipe machine `e` works or (a furnace) last worked, by name, or nil.
local function recipe_of(e)
  local recipe = kinds.IS_MAKER[e.type] and Fit.of_machine(e)
  return recipe and recipe.name or nil
end

-- The items the inserter `e` takes only, "a|b|..." (inserter_filter.items' form), or nil: no
-- inserter, no filter, or a blacklist (no build of hers sets one).
local function filter_of(e)
  if e.type ~= "inserter" or not e.use_filters or e.inserter_filter_mode == "blacklist" then
    return nil
  end
  local items = {}
  for slot = 1, e.filter_slot_count do
    items[#items + 1] = named(e.get_filter(slot))
  end
  return #items > 0 and table.concat(items, "|") or nil
end

-- The splitter `e`'s filter item and the side it leaves on, or nil: any other splitter, whose
-- settings no build takes (P20; splitter_settings.lua: a filter with no side is refused).
local function splitter_of(e)
  if e.type ~= "splitter" then
    return nil, nil
  end
  local item, side = named(e.splitter_filter), e.splitter_output_priority
  if not item or side == "none" then
    return nil, nil
  end
  return item, side
end

-- The building `e` as it stood, a setting it has none of left out: {name, x, y, dir (0-3), mirror,
-- recipe (an assembler's, a furnace's last), ug (an underground belt's side), filter (an
-- inserter's), splitter_filter, splitter_output, chest_role, chest_item, chest_at, chest_fed
-- (chest_roles)}.
-- `e` is still valid: its chest's role goes only with on_object_destroyed.
local function ruin_of(e)
  local role = chest_roles.get(e) or {}
  local ruin = {
    name = e.name,
    x = e.position.x,
    y = e.position.y,
    dir = math.floor(e.direction / 4),
    mirror = e.mirroring or nil,
    recipe = recipe_of(e),
    ug = e.type == "underground-belt" and e.belt_to_ground_type or nil,
    filter = filter_of(e),
    chest_role = role.role,
    chest_item = role.item,
    chest_at = role.at,
    chest_fed = role.fed,
  }
  ruin.splitter_filter, ruin.splitter_output = splitter_of(e)
  return ruin
end

function M.keep(rec, e)
  rec.ruins = rec.ruins or {}
  local ruin = ruin_of(e)
  for i, known in ipairs(rec.ruins) do
    if known.name == ruin.name and known.x == ruin.x and known.y == ruin.y then
      rec.ruins[i] = ruin
      return
    end
  end
  if #rec.ruins >= M.RUINS_MAX then
    rec.unkept = (rec.unkept or 0) + 1
    return
  end
  rec.ruins[#rec.ruins + 1] = ruin
end

function M.fallen(rec, surface)
  local fallen = {}
  for _, ruin in ipairs(rec.ruins or {}) do
    if not surface.find_entity(ruin.name, { x = ruin.x, y = ruin.y }) then
      fallen[#fallen + 1] = ruin
    end
  end
  return fallen
end

function M.tell_unkept(rec)
  if rec.unkept then
    local text = "[ai-companion] attack %d: %d buildings lost past the %d kept: not rebuilt"
    log(string.format(text, rec.id, rec.unkept, M.RUINS_MAX))
    rec.unkept = nil
  end
end

return M
