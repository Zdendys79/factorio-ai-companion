-- AI Companion -- a build plan checked before it is split into steps (build_plan.lua): every
-- piece, fill and removal of the plan JSON (build_plan.lua's header) validated, so a plan the
-- mod cannot build is refused at once with the reason, never half built. Also the item that
-- places an entity (the plan's parts are counted in it).

local splitter_settings = require("commands.splitter_settings")
local inserter_filter = require("commands.inserter_filter")
local chest_roles = require("commands.chest_roles")
local Fit = require("commands.recipe_fit")
local replace_check = require("commands.replace_check")
local build_area = require("commands.build_area")
local rail_parts = require("commands.rail_parts")
local u = require("commands.init")
local kinds = require("commands.entity_kinds")

local M = {}

local ROLES = { primary = true, secondary = true }

-- The item that places entity `name` and how many of it one placement takes, or nil
-- plus the reason: any entity some item places, by its items_to_place_this
-- (rail_parts.item_of -- the same item the task's reservations, the place step and the
-- pick-up count).
function M.placing_item(name)
  local proto = prototypes.entity[name]
  if not proto then
    return nil, "unknown entity " .. tostring(name)
  end
  local items = proto.items_to_place_this
  if not items or not items[1] then
    return nil, name .. " is placed by no item"
  end
  return rail_parts.item_of(name)
end

-- A piece's recipe checked (0.16.174 review): the recipe known, the piece an assembling
-- machine (a furnace picks its recipe from its input, a silo's is fixed: set_recipe
-- exists only for assembling machines), a crafting category of the machine one of the
-- recipe's (2.1: recipe.categories, an array; crafting_categories, a dictionary), and
-- -- with her force -- unlocked. nil, or the reason and whether it is only locked (a
-- locked recipe is no fault of the plan's site: LOCKED_PREFIX).
local function recipe_problem(p, force)
  local r = prototypes.recipe[p.recipe]
  if not r then
    return "unknown recipe " .. tostring(p.recipe)
  end
  local e = prototypes.entity[p.entity]
  if e.type ~= "assembling-machine" then
    return p.entity .. " takes no recipe (not an assembling machine)"
  end
  if not Fit.in_categories(r, e.crafting_categories or {}) then
    return p.entity .. " cannot make " .. p.recipe
  end
  if force and not (force.recipes[p.recipe] and force.recipes[p.recipe].enabled) then
    return p.recipe .. " not unlocked yet", true
  end
  return nil
end

-- Piece `i` (`p`, a rail one or not: `rail`): its direction16 checked; nil or the reason.
local function check_direction16(i, p, rail)
  if not rail then
    return "piece " .. i .. ": direction16 is for a rail, rail signal or train stop only"
  end
  if not rail_parts.valid_index(p.direction16) then
    return "piece " .. i .. ": direction16 must be 0-15"
  end
  if p.dir ~= nil and p.dir ~= math.floor(p.direction16 / 4) then
    return "piece " .. i .. ": dir must be direction16 // 4"
  end
  return nil
end

-- Whether `dir` is one of the four directions a building faces.
local function four_way(dir)
  return dir == 0 or dir == 1 or dir == 2 or dir == 3
end

-- Piece `i` (`p`): its direction and its place in the build area checked; nil or the reason.
local function check_placement(i, p)
  if p.dir ~= nil and not four_way(p.dir) then
    return "piece " .. i .. ": dir must be 0-3"
  end
  local rail = rail_parts.is_rail(p.entity)
  if p.direction16 ~= nil then
    local why = check_direction16(i, p, rail)
    if why then
      return why
    end
  end
  -- (the build area's bound holds the base and its mining, not the rails: they stand on
  -- the +-750 lines and beyond -- factorio-ai game rules 105, 106)
  local outside = not rail and build_area.refusal(p.entity, p, u.dir_map[p.dir or 0])
  if outside then
    return "piece " .. i .. ": " .. outside
  end
  return nil
end

-- Piece `i` (`p`): its role, mirror, optional and ug fields checked; nil or the reason.
local function check_flags(i, p)
  if p.role ~= nil and not ROLES[p.role] then
    return "piece " .. i .. ": role must be primary or secondary"
  end
  if p.mirror ~= nil and type(p.mirror) ~= "boolean" then
    return "piece " .. i .. ": mirror must be true or false"
  end
  if p.optional ~= nil and type(p.optional) ~= "boolean" then
    return "piece " .. i .. ": optional must be true or false"
  end
  if p.ug ~= nil then
    if p.ug ~= "input" and p.ug ~= "output" then
      return "piece " .. i .. ": ug must be input or output"
    end
    if prototypes.entity[p.entity].type ~= "underground-belt" then
      return "piece " .. i .. ": " .. p.entity .. " is no underground belt (ug)"
    end
  end
  return nil
end

-- Piece `i` (`p`): an upgrade in place (its replaces) checked; nil or the reason.
local function check_replaces(i, p)
  if p.replaces == nil then
    return nil
  end
  if type(p.replaces) ~= "string" then
    return "piece " .. i .. ": replaces must be an entity name"
  end
  local why = replace_check.problem(p.entity, p.replaces)
  if why then
    return "piece " .. i .. ": " .. why
  end
  if p.role ~= nil or p.ug ~= nil or p.mirror ~= nil or p.splitter ~= nil then
    return "piece " .. i .. ": a replaced piece takes no role, ug, mirror or splitter"
  end
  return nil
end

-- Piece `i` (`p`): an inserter's filter checked; nil or the reason.
local function check_filter(i, p)
  if p.filter == nil then
    return nil
  end
  -- (one item, or several as "a|b": inserter_filter.items)
  local names = type(p.filter) == "string" and inserter_filter.items(p.filter) or {}
  if #names == 0 then
    return "piece " .. i .. ": filter must name known items"
  end
  for _, name in ipairs(names) do
    if not prototypes.item[name] then
      return "piece " .. i .. ": filter must name known items (" .. name .. ")"
    end
  end
  local e = prototypes.entity[p.entity]
  if e.type ~= "inserter" or (e.filter_count or 0) < #names then
    return "piece " .. i .. ": " .. p.entity .. " takes no filter of " .. #names .. " item(s)"
  end
  return nil
end

-- Piece `i` (`p`): a splitter's settings checked; nil or the reason.
local function check_splitter(i, p)
  -- a splitter's filter and its side, set as it is placed (commands/splitter_settings.lua)
  if p.splitter ~= nil then
    local why = splitter_settings.problem(p.entity, p.splitter)
    if why then
      return "piece " .. i .. ": " .. why
    end
  end
  return nil
end

-- Piece `i` (`p`): a chest's role checked; nil or the reason.
local function check_chest(i, p)
  -- a chest's role, registered as it is placed (commands/chest_roles.lua); a replace
  -- step carries none (review)
  if p.chest_role ~= nil and p.replaces ~= nil then
    return "piece " .. i .. ": a replaced piece takes no chest_role"
  end
  if p.chest_role == nil then
    return nil
  end
  local why = chest_roles.role_error(p.chest_role, p.chest_item, p.chest_at)
  if why then
    return "piece " .. i .. ": " .. why
  end
  local e = prototypes.entity[p.entity]
  if not kinds.IS_CHEST[e.type] then
    return "piece " .. i .. ": " .. p.entity .. " is no chest"
  end
  return nil
end

-- Piece `i` (`p`): its recipe checked; nil, or the reason and whether it is only locked.
local function check_recipe(i, p, force)
  if p.recipe == nil then
    return nil
  end
  if type(p.recipe) ~= "string" then
    return "piece " .. i .. ": recipe must be a name"
  end
  local why, locked = recipe_problem(p, force)
  if why then
    return "piece " .. i .. ": " .. why, locked
  end
  return nil
end

-- Piece `i` (`p`) checked; nil, or the reason and whether it is only a locked recipe.
local function check_piece(i, p, force)
  if type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" then
    return "piece " .. i .. ": x / y missing"
  end
  if type(p.entity) ~= "string" then
    return "piece " .. i .. ": entity missing"
  end
  local item, why = M.placing_item(p.entity)
  if not item then
    return "piece " .. i .. ": " .. why
  end
  local err = check_placement(i, p)
    or check_flags(i, p)
    or check_replaces(i, p)
    or check_filter(i, p)
    or check_splitter(i, p)
    or check_chest(i, p)
  if err then
    return err
  end
  return check_recipe(i, p, force)
end

-- The plan's fills checked; nil or the reason.
local function check_fills(plan)
  for i, f in ipairs(plan.fills or {}) do
    if
      type(f) ~= "table"
      or type(f.x) ~= "number"
      or type(f.y) ~= "number"
      or type(f.entity) ~= "string"
      or not prototypes.item[f.item or ""]
      or type(f.count) ~= "number"
      or f.count < 1
      or f.count ~= math.floor(f.count)
    then
      return "fill " .. i .. ": entity, x, y, a known item and a whole count >= 1 needed"
    end
  end
  return nil
end

-- The plan's removals checked; nil or the reason.
local function check_removals(plan)
  for i, r in ipairs(plan.removals or {}) do
    if
      type(r) ~= "table"
      or type(r.x) ~= "number"
      or type(r.y) ~= "number"
      or type(r.entity) ~= "string"
      or not prototypes.entity[r.entity]
    then
      return "removal " .. i .. ": a known entity, x and y needed"
    end
  end
  return nil
end

-- The plan's turns checked; nil or the reason.
local function check_turns(plan)
  for i, turn in ipairs(plan.turns or {}) do
    if
      type(turn) ~= "table"
      or type(turn.x) ~= "number"
      or type(turn.y) ~= "number"
      or type(turn.entity) ~= "string"
      or not prototypes.entity[turn.entity]
      or not (four_way(turn.dir) and four_way(turn.from))
    then
      return "turn " .. i .. ": a known entity, x, y, a dir and a from 0-3 needed"
    end
  end
  return nil
end

-- The plan's resource checked (known, and a primary piece to check it at); nil or the reason.
local function check_resource(plan)
  if plan.resource == nil then
    return nil
  end
  if type(plan.resource) ~= "string" or not prototypes.entity[plan.resource] then
    return "unknown resource " .. tostring(plan.resource)
  end
  local has_primary = false
  for _, p in ipairs(plan.pieces) do
    if p.role == "primary" then
      has_primary = true
    end
  end
  if not has_primary then
    return "a resource check needs a primary piece"
  end
  return nil
end

-- The plan checked; nil or the reason it is refused, and whether it is only a locked
-- recipe. `force`: her force (recipes checked unlocked; nil: not checked).
function M.check(plan, force)
  if type(plan.pieces) ~= "table" or #plan.pieces == 0 then
    return "a plan needs pieces"
  end
  for i, p in ipairs(plan.pieces) do
    local why, locked = check_piece(i, p, force)
    if why then
      return why, locked
    end
  end
  local err = check_fills(plan) or check_removals(plan) or check_turns(plan)
  if err then
    return err
  end
  return check_resource(plan)
end

return M
