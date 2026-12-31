-- AI Companion -- the task pool's machine steps: loading a machine or a chest ("fill")
-- and taking out of one ("take_out"), the mod walking there (task_pool.lua's acting
-- state, a hand step within her reach). Their result is the step's result
-- (fac_task_status step_results). factorio-ai: CompanionAPI.fill / fill_many.

local targeting = require("commands.task_pool_targeting")
local step_cause = require("commands.step_cause")
local Free = require("commands.free_stock")
local base_map = require("commands.base_map")
local machine_fill = require("commands.machine_fill")
local machine_empty = require("commands.machine_empty")
local Sources = require("commands.item_sources")
local kinds = require("commands.entity_kinds")

local M = {}

-- how far round its spot the belts an item may be stuck on are asked for
local PURGE_HALF = 0.3
-- how far a belt's last tile may lie from the spot she takes from
local BELT_END_RADIUS = 1.5

-- The step's position, item and whole count >= 1 -- or the reason it has none.
-- @return table|nil pos, string|nil item, number|nil count, string|nil err
local function resolve(t, step)
  local pos = targeting.step_target_pos(t, step)
  if not pos then
    return nil, nil, nil, step.type .. ": no target position resolved"
  end
  if type(step.item) ~= "string" or not prototypes.item[step.item] then
    return nil, nil, nil, step.type .. ": unknown item " .. tostring(step.item)
  end
  local count = tonumber(step.count) or 1
  if count < 1 or count ~= math.floor(count) then
    return nil, nil, nil, step.type .. ": count must be a whole number >= 1, got " .. tostring(step.count)
  end
  return pos, step.item, count, nil
end

-- {type="fill", x=, y=, entity=NAME|nil, item=NAME, count=N}: up to N of the item from her
-- inventory into the entity (of that name) at (x, y) -- fac_building_fill's load (machine_fill.fill).
-- Not a need of the task (derive_needs): it loads what she holds FREE, up to N -- what
-- she holds less what other tasks reserved (free_stock.givable, as the fuel and insert
-- steps since 0.16.173 -- factorio-ai STATUS item 8h: a fill took another task's
-- reserved items). Result {inserted, item, into, full}; of a failure the third value is its cause
-- (step_cause; nil: none known).
-- @return boolean ok, string|nil err, table|nil result
function M.run_fill(c, t, step)
  local pos, item, count, err = resolve(t, step)
  if err then
    return false, err
  end
  local raw = c.entity.get_main_inventory().get_item_count(item)
  local have, others = Free.givable(t, c, item, raw)
  if raw == 0 then
    return false, "fill: no " .. item .. " in inventory", step_cause.short(item, count)
  end
  if have <= 0 then
    return false,
      string.format(
        "fill: no %s free in inventory (%d held, %d reserved by "
          .. "other tasks, the rest held for a build or her own arms)",
        item,
        raw,
        others
      ),
      step_cause.short(item, count)
  end
  local r = machine_fill.fill(c, pos, item, math.min(count, have), step.entity)
  if r.error then
    return false, r.error, r.cause
  end
  return true, nil, r
end

-- {type="take_out", x=, y=, entity=NAME|nil, item=NAME, count=N, store=true|nil}: up to N of the
-- item out of the entity (of that name) at (x, y) -- its chest, crafter output or fuel
-- inventory -- into her inventory: fac_building_empty's take (machine_empty.empty). Taking none is
-- no failure (as the command: the caller reads extracted); a named entity that is gone is one, and
-- with `store` a source she may not take from now. Result {extracted, item}.
-- @return boolean ok, string|nil err, table|nil result
function M.run_take_out(c, t, step)
  local pos, item, count, err = resolve(t, step)
  if err then
    return false, err
  end
  local from = { entity = step.entity, store = step.store, task = t.id }
  local r = machine_empty.empty(c, pos, item, count, from)
  if r.error then
    return false, r.error, r.cause
  end
  return true, nil, r
end

-- The buildings of the list `belts`, the nearest to `pos` first.
local function nearest_first(belts, pos)
  table.sort(belts, function(a, b)
    return (a.position.x - pos.x) ^ 2 + (a.position.y - pos.y) ^ 2
      < (b.position.x - pos.x) ^ 2 + (b.position.y - pos.y) ^ 2
  end)
  return belts
end

-- Up to `count` of `item` off every lane of the belts covering `pos`. Returns how many.
local function purge(c, _, pos, item, count)
  local got = 0
  local covering = base_map.covering(c.entity.surface, pos, PURGE_HALF, kinds.BELTS, c.entity.force)
  for _, b in ipairs(nearest_first(covering, pos)) do
    for i = 1, b.get_max_transport_line_index() do
      if got < count then
        got = got + machine_empty.from_lane(c, b.get_transport_line(i), item, count - got)
      end
    end
  end
  return got
end

-- Up to `count` of `item` off the full ends of the belts at `pos` and next to it, of each what the task
-- `t` may take there now (item_sources.share_there: less may stand there than when it was planned).
-- Returns how many.
local function take_ends(c, t, pos, item, count)
  local got = 0
  local near = base_map.find {
    surface = c.entity.surface,
    force = c.entity.force,
    type = "transport-belt",
    position = pos,
    radius = BELT_END_RADIUS,
  }
  for _, b in ipairs(nearest_first(near, pos)) do
    if got < count then
      local share = Sources.share_there(b, item, t.id)
      got = got + machine_empty.from_belt(c, b, item, math.min(count - got, share))
    end
  end
  return got
end

-- {type="take_belt", x=, y=, item=NAME, count=N, reach=R|nil}: up to N of the item taken off the
-- full belt ends at (x, y) and next to it (within 1.5 tiles) into her inventory -- a player's
-- pick-up off a belt, by the one rule of what is hers there (belt_stock: only what stands
-- backed up behind a belt's last tile, a production fed by the belt keeps priority;
-- item_sources.share_there: how much of it). Never more than her inventory takes; taking none
-- fails the step (the upkeep's back-off). `reach`: how near she comes
-- (task_pool_targeting.step_reach). Result {extracted, item}.
-- purge=true (factorio-ai's belt auditor: an item no consumer of the belt takes, stuck on
-- it): the item off every lane of the belt, underground or splitter covering the tile at
-- (x, y), wherever on the run and however few -- taking none is no failure then (the
-- lanes moved on since the read).
-- @return boolean ok, string|nil err, table|nil result
function M.run_take_belt(c, t, step)
  local pos, item, count, err = resolve(t, step)
  if err then
    return false, err
  end
  if not step.purge and c.entity.get_main_inventory().get_insertable_count(item) < 1 then
    return false, "take_belt: no room in her inventory for " .. item, step_cause.no_room(item)
  end
  local from = step.purge and purge or take_ends
  local got = from(c, t, pos, item, count)
  if got < 1 and not step.purge then
    local why = "take_belt: no belt end with a full lane of " .. item .. " there (nothing taken)"
    return false, why, step_cause.short(item, count)
  end
  return true, nil, { extracted = got, item = item }
end

return M
