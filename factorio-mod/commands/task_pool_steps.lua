-- AI Companion -- task pool synchronous (non-walking) step handlers: the steps that act
-- at once (insert, set_recipe, take, set_position, verify_tile) and their helpers. The
-- scheduler (M.tick), which dispatches to these, is in task_pool.lua, whose header comment
-- block holds the step vocabulary.

local u = require("commands.init")
local targeting = require("commands.task_pool_targeting")
local ledger = require("commands.task_pool_ledger")
local Free = require("commands.free_stock")
local R = require("commands.reservations")
local give_back = require("commands.give_back")
local machine_empty = require("commands.machine_empty")
local machine_fill = require("commands.machine_fill")
local machine_recipe = require("commands.machine_recipe")
local nearest = require("commands.nearest")
local step_cause = require("commands.step_cause")
local Fuel = require("commands.fuel_items")

local step_target_pos = targeting.step_target_pos

local M = {}

-- An insert / take step's item and count checked (`kind` names the step in the error).
-- @return number|nil count, string|nil err
local function item_count(step, kind)
  if type(step.item) ~= "string" or not prototypes.item[step.item] then
    return nil, kind .. ": unknown item " .. tostring(step.item)
  end
  local count = tonumber(step.count) or 1
  if count < 1 or count ~= math.floor(count) then
    return nil, kind .. ": count must be a whole number >= 1, got " .. tostring(step.count)
  end
  return count, nil
end

-- What an inventory holds, as "N name, ..." (nil inventory: nothing).
local function contents_text(inventory)
  local inside = {}
  for _, it in
    pairs((inventory or {
      get_contents = function()
        return {}
      end,
    }).get_contents())
  do
    inside[#inside + 1] = it.count .. " " .. it.name
  end
  return #inside > 0 and table.concat(inside, ", ") or "nothing"
end

-- A fuel insert the burner `target` took none of (`fi`: its fuel inventory): full of `item` the fill's aim is
-- met, no failure -- not a full slot: a script insert keeps no inserter limit --; else it burns other fuel.
local function fuel_not_taken(target, fi, item)
  if fi.get_item_count(item) > 0 and fi.get_insertable_count(item) == 0 then
    return true, nil
  end
  local text = "insert: the %s took no %s (its fuel slot holds %s)"
  local cause = not fi.is_empty() and step_cause.fuelled() or nil -- (an empty slot takes its fuel)
  return false, string.format(text, target.name, item, contents_text(fi)), cause
end

-- An insert the target took none of: one that holds the item already is full of it, the fill's aim met; else
-- a failure naming what it holds.
-- @return boolean ok, string|nil err, table|nil its cause (step_cause.lua)
local function took_none(target, item)
  local fi = target.get_fuel_inventory and target.get_fuel_inventory()
  if fi and Fuel.burns(target, item) then
    return fuel_not_taken(target, fi, item)
  end
  if target.get_item_count(item) > 0 then
    return true, nil
  end
  local holds = contents_text(target.get_output_inventory())
  return false, string.format("insert: the %s took no %s (it holds %s)", target.name, item, holds)
end

-- The early coal wait's trace of an insert step: where her coal goes.
local function log_coal_put(removed, target, t)
  log(
    string.format(
      "[ai-companion] [COALPUT] insert step: %d coal into %s at (%.1f,%.1f) " .. "(task %s kind %s)",
      removed,
      target.name,
      target.position.x,
      target.position.y,
      tostring(t.id),
      tostring(t.kind)
    )
  )
end

-- A swap's room check: every item of the inventory `held` other than `item` fits her inventory `inv`.
-- @return nil, or the error naming the one that does not fit
local function no_room_for_others(inv, held, item)
  for _, it in pairs(held.get_contents()) do
    if it.name ~= item and inv.get_insertable_count({ name = it.name, quality = it.quality }) < it.count then
      return "swap -- no room in her inventory for the " .. it.name
    end
  end
  return nil
end

-- A swap's move: every stack of the inventory `held` other than `item` into her inventory `inv`; one she
-- has no room for stays, and the step ends there.
-- @return nil (done) or the error
local function move_out_others(c, inv, held, item)
  for i = 1, #held do
    local stack = held[i]
    if stack.valid_for_read and stack.name ~= item then
      local name, count = stack.name, stack.count
      if inv.get_insertable_count({ name = name, quality = stack.quality.name }) < count then
        u.log_error(string.format("swap -- %d %s do not fit her inventory", count, name), "task_pool")
        return "swap -- no room in her inventory for the " .. name
      end
      give_back.give(c.entity, stack, c.entity.position, "task_pool")
      stack.clear()
    end
  end
  return nil
end

-- An insert step's swap: the other ammo of `target` moved into her inventory, when she holds the `count`
-- of `item` free (`have`).
-- @return nil (done) or the error
local function swap_ammo(c, target, item, count, have)
  local held = target.get_inventory(defines.inventory.turret_ammo)
  if not held then
    return "insert: swap -- the " .. target.name .. " has no ammo inventory"
  end
  if have < count then
    return string.format("insert: swap -- %d %s free with her, the step needs %d", have, item, count)
  end
  local inv = c.entity.get_main_inventory()
  local failed = no_room_for_others(inv, held, item) or move_out_others(c, inv, held, item)
  return failed and "insert: " .. failed
end

-- {type="insert", x=, y=, entity=NAME, item=NAME, count=N}: N of the item from her
-- inventory into the entity of that name at (x, y) (nearest.hand_target) -- e.g.
-- the fuel chest an inserter feeds a burner from (commands/upkeep.lua: Zdendys -- she
-- supplies a production or a chest no belt with that material reaches yet). What went
-- in leaves the task's reservations (ledger.consume); what could not be taken from her
-- inventory is taken back out of the target. With brought=true only what the task's own
-- take_out brought goes in: a take that brought less is not made up from what she fetched
-- for a build. With swap=true (commands/upkeep_turret.lua: a gun turret has one slot, which takes no other
-- magazine than the one it holds) what else its ammo inventory holds comes out first, once she holds
-- the step's whole count free, so the target is never left emptier than it was.
-- @return boolean ok, string|nil err
function M.run_insert(c, t, step)
  local pos = step_target_pos(t, step)
  if not pos then
    return false, "insert: no target position resolved"
  end
  local count, bad = item_count(step, "insert")
  if not count then
    return false, bad
  end
  local inv = c.entity.get_main_inventory()
  local raw = inv.get_item_count(step.item)
  if raw == 0 then
    return false, "no " .. step.item .. " in inventory"
  end
  -- what she holds less what OTHER tasks reserved (free_stock.givable): an optional
  -- insert runs without its own full reservation since 0.16.173 and must not take
  -- another task's (review: an upkeep fuel task's coal went into a plan's fill)
  local have, others = Free.givable(t, c, step.item, raw)
  if step.brought then
    have = math.min(have, R.own_unused(t, step.item))
  end
  if have <= 0 then
    return false,
      string.format(
        "no %s free in inventory (%d held, %d reserved by other "
          .. "tasks, the rest held for a build or her own arms)",
        step.item,
        raw,
        others
      )
  end
  local target = nearest.hand_target(c, pos, step.entity)
  if not target then
    return false, "insert: no " .. tostring(step.entity or "entity") .. " at the target", step_cause.gone()
  end
  local refused = step.swap and swap_ammo(c, target, step.item, count, have)
  if refused then
    return false, refused
  end
  local put, taken, why = machine_fill.put(c, target, step.item, math.min(count, have))
  if not put then
    return false, "insert: the " .. target.name .. " refused " .. step.item .. ": " .. why
  end
  if taken <= 0 then
    return took_none(target, step.item)
  end
  if put <= 0 then
    return false, "insert: no " .. step.item .. " left in inventory"
  end
  ledger.consume(t, step.item, put)
  if step.item == "coal" then -- (the early coal wait's trace: where her coal goes)
    log_coal_put(put, target, t)
  end
  return true, nil
end

-- a fuel step's swap: its target is the burner this near its position
local SWAP_RADIUS = 0.5

-- A fuel step's swap ({type="fuel", ..., swap=true} -- commands/upkeep.lua: a slot
-- holding wood takes no coal; topping it up with wood drained the wood she keeps for
-- the builds): every other fuel in the fuel inventory of `target` (the burner nearest
-- the step's position `pos`) moved into her inventory, so the step's item fits it.
-- Nothing is moved unless all of it fits her inventory and she holds the step's whole
-- count free (review: a partial swap, or too little coal, left it less fuel than
-- before).
-- @param have what she holds of the item free (free_stock.givable -- what the fuel step
--   may put in; 0.16.173 review: her raw count let a swap empty the burner for 2 coal)
-- @return nil (no swap asked, or done) or the error (not her burner at the position, too
-- little of the item, or no room in her inventory for what would come out)
function M.swap_at_target(c, step, target, pos, have)
  if not step.swap then
    return nil
  end
  if
    not (
      target
      and target.valid
      and target.force.name == c.entity.force.name
      and u.distance(target.position, pos) <= SWAP_RADIUS
    )
  then
    return "fuel: swap -- no burner of hers at the target"
  end
  local fi = target.get_fuel_inventory()
  if not fi then
    return "fuel: swap -- the " .. target.name .. " has no fuel inventory"
  end
  local inv = c.entity.get_main_inventory()
  local count = step.count or 1
  if have < count then
    return string.format("fuel: swap -- %d %s free with her, the step needs %d", have, step.item, count)
  end
  local failed = no_room_for_others(inv, fi, step.item) or move_out_others(c, inv, fi, step.item)
  return failed and "fuel: " .. failed
end

-- {type="set_recipe", x=, y=, entity=NAME, recipe=NAME} (0.16.174): the recipe of her
-- force's machine of that name nearest (x, y) within machine_recipe.RADIUS -- a build plan's
-- assembler, chemical plant or refinery (its piece's "recipe", set right after it is
-- placed: build_plan.lua). An unknown or still-locked recipe, or no such machine, fails
-- the step.
-- @return boolean ok, string|nil err
function M.run_set_recipe(c, t, step)
  local pos = step_target_pos(t, step)
  if not pos then
    return false, "set_recipe: no target position resolved"
  end
  return machine_recipe.set(c, pos, step.recipe, step.entity, "task_pool")
end

-- How many of the take step's item, `count` of it asked, the chest gives (a store: its share,
-- machine_empty.share).
-- @return number|nil avail (> 0), string|nil err, table|nil its cause (step_cause.lua)
local function take_avail(t, step, chest, inv, count)
  local avail, why = inv.get_item_count(step.item), nil
  if step.store then
    avail, why = machine_empty.share(chest, step.item, t.id)
  elseif avail <= 0 then
    avail, why = nil, "the " .. chest.name .. " holds no " .. step.item
  end
  if avail then
    return avail
  end
  return nil, "take: " .. why, step_cause.short(step.item, count)
end

-- {type="take", x=, y=, entity=NAME, item=NAME, count=N, store=true|nil}: up to N of
-- the item from her force's chest of that name at (x, y) (nearest.hand_target) into
-- her inventory -- the upkeep's getting material (commands/upkeep_fetch.lua: a coal
-- store). Takes what the chest has (at least 1, else the step fails) and she has room for.
-- store: the chest must still be a store on her arrival, she takes only its share
-- (machine_empty.share: a drill's output chest less what its partner's inserter keeps; none from a
-- chest an inserter picks from otherwise).
-- @return boolean ok, string|nil err, table|nil its cause (step_cause.lua)
function M.run_take(c, t, step)
  local pos = step_target_pos(t, step)
  if not pos then
    return false, "take: no target position resolved"
  end
  local count, bad = item_count(step, "take")
  if not count then
    return false, bad
  end
  local chest = nearest.hand_target(c, pos, step.entity, function(e)
    return e.force == c.entity.force and e.get_inventory(defines.inventory.chest) ~= nil
  end)
  if not chest then
    return false, "take: no " .. tostring(step.entity or "chest") .. " at the target"
  end
  local inv = chest.get_inventory(defines.inventory.chest)
  local avail, none, lacks = take_avail(t, step, chest, inv, count)
  if not avail then
    return false, none, lacks
  end
  local got, why, cause = machine_empty.move(c, inv, chest, step.item, math.min(count, avail))
  if got <= 0 then
    return false, "take: " .. tostring(why), cause
  end
  return true, nil
end

-- set_position: sets ctx.px/py from caller-supplied coordinates -- the anchor a build
-- plan's verify_tile and later steps read (commands/build_plan.lua), found by Python.
function M.run_set_position(_c, t, step)
  if not (step.x and step.y) then
    return false, "set_position: x/y required"
  end
  t.ctx.px, t.ctx.py = step.x, step.y
  return true
end

-- verify_tile: the resource tile at ctx.px/py must still be there.
function M.run_verify_tile(c, t, step)
  local surf = c.entity.surface
  local es = surf.find_entities_filtered {
    name = step.resource,
    position = { x = t.ctx.px, y = t.ctx.py },
    radius = 1,
  }
  if #es == 0 then
    return false, "patch tile no longer present"
  end
  return true
end

return M
