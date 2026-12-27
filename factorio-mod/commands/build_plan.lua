-- AI Companion -- a build plan task (factorio-ai docs/build_plans.md, Zdendys): the
-- controller hands over the whole plan of a build at once, under one task name -- its
-- pieces (entity, exact position, direction) in placement order, back to front (a
-- consumer before the inserter that feeds it, the inserter before its chest), and the
-- fills (fuel, material), and what it takes down first (removals: an upgrade's old
-- buildings, their items reused) -- and the mod splits it into its own steps itself:
--   1. every part ensured (gathered, fetched or crafted) -- as many as the removals
--      will not give back, so the old buildings stand until the rest is in hand (a plan
--      "whole_first": every part, none counted from the removals -- a base swap cuts a
--      working belt only once its whole new belt is in her hand);
--      with a resource, the new primary piece's tile checked too (set_position,
--      verify_tile) -- both before anything old is taken down;
--   2. the removals, optional (one already gone is only noted; the next pass makes
--      up for it);
--   3. every part ensured again, the whole count: what a removal did not give, and a
--      part a later craft consumed (a burner drill's recipe takes a stone furnace);
--      -- and the magazines of the plan's gun turrets, as needed as the turrets: a turret with none kills
--      nothing and falls to the first bite, so it is set down with them in her hand and loaded in the same
--      act (the place step's `loads`: task_pool_place.lua); while their plate has no living maker they are
--      made of what its restart leaves, as any empty turret's first load (`keep`: task_pool_ensure_item.lua);
--   4. the other fill items ensured, optional (best effort, as the fills themselves: a fill
--      item she cannot get leaves the build standing -- the inserts put in what she
--      has; the task's step_errors say so);
--   (before 5: the water under the pieces filled -- factorio-ai game rule 98 (e), as the
--    clearing of trees and rocks: the landfill counted into steps 1 and 3, one lay step
--    of tile pieces over the water tiles in the pieces' order, task_pool_lay.lua)
--   5. one place step per piece, in the plan's order (role -> which: the task's ctx
--      records the placed position; a run of belt pieces is one lay step instead --
--      belt_runs.lua, task_pool_lay.lua), a piece with a recipe followed by its
--      set_recipe step (0.16.174: an assembler, a chemical plant, a refinery); an
--      inserter with a filter gets it as it is placed (0.16.186: a line's burner
--      inserter takes only coal -- unfiltered, an empty furnace takes iron plates
--      for steel); a piece marked optional that cannot be placed is skipped (the
--      task's step_errors say so) and the task goes on;
--   (after 5: one rotate step per turn -- a standing building the new pieces join, turned toward
--    them only once they all stand)
--   6. one insert step per fill but the turrets', optional (a fill that fails leaves the build
--      standing; the task's step_errors say so) -- the fuel goes in only once the
--      whole chain stands.
-- A plan with "by_piece" (a turret group: the first turret shoots before the last is made)
-- and no removals, turns, resource check or water under it is split piece by piece instead: for
-- each piece its part and its magazines ensured, then the piece placed; the other fills at the end.
-- The steps run one at a time, each competing in her queue by its priority; the next
-- exists for her only once the one before it is done (task_pool.lua: the cursor).
--
-- Plan JSON: {"name": "...", "resource": "iron-ore" | nil,
--   "pieces": [{"entity": NAME, "x": X, "y": Y, "dir": 0-3, "direction16": 0-15 | nil
--               (a rail, rail signal or train stop only: the game's sixteen-way
--               direction it is placed with, dir its cardinal part direction16 // 4 --
--               commands/rail_parts.lua), "role": "primary" |
--               "secondary" | nil, "mirror": true | nil, "recipe": NAME | nil,
--               "filter": ITEM | "ITEM|ITEM|..." | nil, "ug": "input" | "output" | nil,
--               "splitter": {"output": "left" | "right", "filter": ITEM} | nil (the side the
--               filter's item leaves on, P20; commands/splitter_settings.lua),
--               "chest_role": "store" | "surplus" | nil, "chest_item": ITEM (with
--               chest_role), "chest_at": "consumer" | "belt" | "central" (a surplus
--               chest's place; a store has none), "chest_fed": true | nil (a mall's side chest
--               built again with the feed mark it had: chest_roles.lua),
--               "replaces": OLD | nil, "lanes": {"left": [ITEM], "right": [ITEM],
--               "accepts": [ITEM] | nil} | nil (a belt piece's planned lanes and what it takes
--               as its own, checked where it is placed: lane_check.lua),
--               "restores": true | nil (it goes where a piece of ours stood: no new ground taken,
--               queues_build.lua)},
--               ...],
--   ("replaces": an upgrade in place -- the OLD building standing there is
--    fast-replaced by the piece, a replace step instead of a place step:
--    task_pool_replace.lua; the OLD one comes back to her, its recipe stays)
--   ("ug": an underground belt's side -- the entrance or the exit; create_entity's
--    type, which can_place_entity does not take)
--   "fills": [{"entity": NAME, "x": X, "y": Y, "item": NAME, "count": N}, ...],
--   "removals": [{"entity": NAME, "x": X, "y": Y}, ...] | nil,
--   "turns": [{"entity": NAME, "x": X, "y": Y, "dir": 0-3, "from": 0-3}, ...] | nil,
--     ("from": the way it faced when the plan was made)
--   "by_piece": true | nil, "whole_first": true | nil}

local belt_runs = require("commands.belt_runs")
local build_plan_check = require("commands.build_plan_check")
local landfill_tile = require("commands.landfill_tile")
local rail_parts = require("commands.rail_parts")
local seen_map = require("commands.seen_map")

local M = {}

local placing_item = build_plan_check.placing_item

-- Whether entity prototype `proto` cannot stand on water (its collision mask holds the
-- water tile layer -- an offshore pump's does not: it stands on the water by design).
local function needs_ground(proto)
  local mask = proto and proto.collision_mask
  return mask ~= nil and mask.layers ~= nil and mask.layers["water_tile"] == true
end

-- A piece's sixteen-way direction index: its direction16, else its dir's cardinal one.
local function dir16_of(p)
  return p.direction16 or (p.dir or 0) * 4
end

-- The tiles {x, y} (top-left corners) under piece `p` of prototype `proto`: a rail,
-- signal or stop's by its sixteen-way box (rail_parts.tiles), any other's by its tile size
-- turned by its dir.
local function footprint_tiles(p, proto)
  if rail_parts.TYPES[proto.type] then
    return rail_parts.tiles(p.entity, p, dir16_of(p))
  end
  local w, h = proto.tile_width or 1, proto.tile_height or 1
  if (p.dir or 0) % 2 == 1 then
    w, h = h, w
  end
  local out = {}
  for tx = math.floor(p.x - w / 2 + 1e-6), math.ceil(p.x + w / 2 - 1e-6) - 1 do
    for ty = math.floor(p.y - h / 2 + 1e-6), math.ceil(p.y + h / 2 - 1e-6) - 1 do
      out[#out + 1] = { x = tx, y = ty }
    end
  end
  return out
end

-- The tile at {x, y} `t` on `surface`, or nil on a chunk nobody saw (or not generated yet: never
-- seen): what lies there is unknown (P28) and shows when she comes to build on it.
local function seen_tile(surface, t)
  if seen_map.is_seen(surface.index, t.x, t.y) then
    return surface.get_tile(t.x, t.y)
  end
  return nil
end

-- The water tiles under the pieces of `plan` (water_under), by "x,y" key, each once; the
-- first piece on water the landfill may not fill, or nil.
local function water_tiles(plan, surface)
  local result = landfill_tile.result()
  local water, asked, bad = {}, {}, nil
  for i, p in ipairs(plan.pieces) do
    local proto = prototypes.entity[p.entity]
    if needs_ground(proto) and not p.optional then
      for _, t in ipairs(footprint_tiles(p, proto)) do
        local key = t.x .. "," .. t.y
        if not asked[key] then
          asked[key] = true
          local tile = seen_tile(surface, t)
          if tile and landfill_tile.fillable(tile, result) then
            water[key] = { x = t.x, y = t.y }
          elseif tile and tile.collides_with("water_tile") and not bad then
            bad = i
          end
        end
      end
    end
  end
  return water, bad
end

-- The tiles of `water` (by "x,y" key) in their order from the shore outward (water_under).
local function shore_outward(water, surface)
  -- (outward from the shore: breadth first from the tiles beside ground seen)
  local out, done = {}, {}
  local function beside_ground(t)
    for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
      local beside = { x = t.x + d[1], y = t.y + d[2] }
      local k = beside.x .. "," .. beside.y
      local nb = not done[k] and not water[k] and seen_tile(surface, beside)
      if done[k] or (nb and not nb.collides_with("water_tile")) then
        return true
      end
    end
    return false
  end
  local left = {}
  for k, t in pairs(water) do
    left[k] = t
  end
  while next(left) do
    local ring = {}
    for k, t in pairs(left) do
      if beside_ground(t) then
        ring[#ring + 1] = { k = k, t = t }
      end
    end
    if #ring == 0 then
      for k, t in pairs(left) do
        ring[#ring + 1] = { k = k, t = t }
      end
    end
    table.sort(ring, function(a, b)
      return a.t.y < b.t.y or (a.t.y == b.t.y and a.t.x < b.t.x)
    end)
    for _, r in ipairs(ring) do
      out[#out + 1] = r.t
      done[r.k], left[r.k] = true, nil
    end
  end
  return out
end

-- The tiles {x, y} (top-left corners) under the pieces of `plan` on `surface` that the
-- landfill must fill first (landfill_tile.fillable), each once -- under every piece that
-- cannot stand on water, an optional one left out (it is skipped if it cannot stand) --
-- from the shore outward (each tile after one beside it that is ground or filled
-- before it, so she always stands within reach of the next); and the first piece
-- (its index) on water the landfill may not fill, or nil.
local function water_under(plan, surface)
  local water, bad = water_tiles(plan, surface)
  return shore_outward(water, surface), bad
end

-- the prefix of a plan refused for a recipe not unlocked yet -- not "build plan:" (a
-- refusal the controller blames on the build's site: factorio-ai layout_plan_ops)
M.LOCKED_PREFIX = "build plan recipe locked:"

-- The steps of a plan (M.expand), one helper per stage of this file's header, in its order.

-- Why the plan cannot be built for the ground under it (`water`, `bad`: water_under) or the
-- landfill recipe (`force`), or nil.
local function expand_refusal(plan, force, water, bad)
  if bad then
    return "build plan: piece "
      .. bad
      .. " ("
      .. plan.pieces[bad].entity
      .. ") on water the landfill cannot fill"
  end
  if #water > 0 and force and not landfill_tile.open(force) then
    return "build plan: "
      .. #water
      .. " water tile(s) under the pieces and the "
      .. landfill_tile.ITEM
      .. " recipe not unlocked yet"
  end
  return nil
end

-- The plan's parts: their items in order, the count of each, and what the removals give
-- (nothing counted for a plan "whole_first": stage 1 gathers every part).
local function part_counts(plan, water)
  local LANDFILL = landfill_tile.ITEM
  local order, counts = {}, {}
  if #water > 0 then
    order[1], counts[LANDFILL] = LANDFILL, #water
  end
  -- (counted in items: a curved rail takes three rails -- placing_item)
  for _, p in ipairs(plan.pieces) do
    local item, n = placing_item(p.entity)
    if not counts[item] then
      order[#order + 1] = item
    end
    counts[item] = (counts[item] or 0) + n
  end
  local given = {}
  for _, r in ipairs(plan.removals or {}) do
    local item, n = rail_parts.item_of(r.entity)
    given[item] = (given[item] or 0) + n
  end
  return order, counts, plan.whole_first and {} or given
end

-- Stage 1 and the resource check: the parts the removals will not give back, the new site.
local function add_short_parts(steps, plan, order, counts, given)
  -- 1. the parts the removals will not give back (the old buildings stand meanwhile)
  for _, item in ipairs(order) do
    local short = counts[item] - (given[item] or 0)
    if short > 0 then
      steps[#steps + 1] = { type = "ensure_item", item = item, count = short }
    end
  end
  -- the new site's resource checked before anything old is taken down
  if plan.resource then
    for _, p in ipairs(plan.pieces) do
      if p.role == "primary" then
        steps[#steps + 1] = { type = "set_position", x = p.x, y = p.y }
        steps[#steps + 1] = { type = "verify_tile", resource = plan.resource }
        break
      end
    end
  end
end

-- Stages 2 and 3: the removals, then every part again.
local function add_removals_and_parts(steps, plan, order, counts)
  -- 2. the removals (optional: one already gone only noted, the next pass makes up)
  for _, r in ipairs(plan.removals or {}) do
    steps[#steps + 1] = { type = "remove", entity = r.entity, x = r.x, y = r.y, optional = true }
  end
  -- 3. every part again, the whole count
  for _, item in ipairs(order) do
    steps[#steps + 1] = { type = "ensure_item", item = item, count = counts[item] }
  end
end

-- The fills of `plan` in two lists: those of its gun turrets, each put in as its turret is set down, by the
-- turret's piece ({[piece] = {{item, count}}}), and the others.
local function fills_apart(plan)
  local loads, others = {}, {}
  for _, f in ipairs(plan.fills or {}) do
    local loaded
    for _, p in ipairs((prototypes.entity[f.entity] or {}).type == "ammo-turret" and plan.pieces or {}) do
      loaded = loaded or p.entity == f.entity and p.x == f.x and p.y == f.y and p or nil
    end
    if loaded then
      loads[loaded] = loads[loaded] or {}
      table.insert(loads[loaded], { item = f.item, count = f.count })
    else
      others[#others + 1] = f
    end
  end
  return loads, others
end

-- The items of `fills` ({{item, count}}), each once in the whole count; `optional`: one that cannot be had
-- must not fail the build before anything is placed; those not optional are its turrets' first loads.
local function add_fill_items(steps, fills, optional)
  local order, counts = {}, {}
  for _, f in ipairs(fills) do
    if not counts[f.item] then
      order[#order + 1] = f.item
    end
    counts[f.item] = (counts[f.item] or 0) + f.count
  end
  for _, item in ipairs(order) do
    steps[#steps + 1] = { type = "ensure_item", item = item, count = counts[item], optional = optional,
      keep = not optional or nil }
  end
end

-- Before stage 5: one lay step of landfill tiles over `water`.
local function add_landfill(steps, water)
  -- the water under the pieces filled first (before 5, the header)
  if #water > 0 then
    local tiles = {}
    for i, w in ipairs(water) do
      tiles[i] = { entity = landfill_tile.ITEM, x = w.x + 0.5, y = w.y + 0.5, dir = 0, tile = true }
    end
    steps[#steps + 1] = { type = "lay", pieces = tiles }
  end
end

-- The set_recipe step after piece `p` stands, if it takes a recipe.
local function add_recipe(steps, p)
  if p.recipe then
    steps[#steps + 1] = { type = "set_recipe", x = p.x, y = p.y, entity = p.entity, recipe = p.recipe }
  end
end

-- Stage 5 for one group of belt_runs.group: a lay step, a replace step or a place step; `loads`: what is put
-- into the piece as it is set down (nil: nothing).
local function add_group(steps, g, loads)
  if g.lay then
    local pieces = {}
    for i, p in ipairs(g.lay) do
      pieces[i] = { entity = p.entity, x = p.x, y = p.y, dir = p.dir or 0, ug = p.ug, lanes = p.lanes }
    end
    steps[#steps + 1] = { type = "lay", pieces = pieces }
    return
  end
  local p = g.piece
  if p.replaces then
    steps[#steps + 1] = { type = "replace", entity = p.entity, old = p.replaces, x = p.x, y = p.y }
    add_recipe(steps, p)
    return
  end
  -- (an optional piece that cannot be placed is skipped and the task goes on: a coal
  -- line's units -- one blocked unit must not undo the whole line)
  -- (dir16: a rail, signal or stop's sixteen-way direction -- rail_parts)
  steps[#steps + 1] = {
    type = "place",
    entity = p.entity,
    x = p.x,
    y = p.y,
    dir = p.dir or math.floor(dir16_of(p) / 4),
    dir16 = rail_parts.is_rail(p.entity) and dir16_of(p) or nil,
    which = p.role,
    mirror = p.mirror or nil,
    filter = p.filter,
    ug = p.ug,
    lanes = p.lanes,
    optional = p.optional or nil,
    restores = p.restores or nil,
    loads = loads,
    splitter = p.splitter,
    chest = p.chest_role and {
      role = p.chest_role,
      item = p.chest_item,
      at = p.chest_at,
      fed = p.chest_fed or nil,
    },
  }
  -- (an assembler's recipe right after it stands -- 0.16.174)
  add_recipe(steps, p)
end

-- Stage 6: one insert step for each of `fills`.
local function add_fills(steps, fills)
  for _, f in ipairs(fills) do
    steps[#steps + 1] = {
      type = "insert",
      x = f.x,
      y = f.y,
      entity = f.entity,
      item = f.item,
      count = f.count,
      optional = true,
    }
  end
end

-- Stage 5: the pieces in the plan's order, each with its `loads`, and the turns.
local function add_pieces(steps, plan, loads)
  -- (a run of two or more belt pieces, each following the last, is one lay step: laid
  -- as she walks along, no build wait per piece -- belt_runs.lua, task_pool_lay.lua)
  for _, g in ipairs(belt_runs.group(plan.pieces)) do
    add_group(steps, g, g.piece and loads[g.piece])
  end
  for _, turn in ipairs(plan.turns or {}) do
    steps[#steps + 1] =
      { type = "rotate", entity = turn.entity, x = turn.x, y = turn.y, dir = turn.dir, from = turn.from }
  end
end

-- The steps of a "by_piece" plan (this file's header): each piece's part, its `loads`, the piece.
local function add_by_piece(steps, plan, loads)
  for _, p in ipairs(plan.pieces) do
    local item, n = placing_item(p.entity)
    steps[#steps + 1] = { type = "ensure_item", item = item, count = n }
    add_fill_items(steps, loads[p] or {})
    add_group(steps, { piece = p }, loads[p])
  end
end

-- The `loads` of all the plan's pieces in one list.
local function all_loads(plan, loads)
  local all = {}
  for _, p in ipairs(plan.pieces) do
    for _, load in ipairs(loads[p] or {}) do
      all[#all + 1] = load
    end
  end
  return all
end

-- The task's steps of `plan` (this file's header), or nil plus the reason it is refused
-- ("build plan: ...", or LOCKED_PREFIX for a recipe not unlocked yet). `force`: her
-- force (a piece's recipe checked unlocked); `surface`: where the plan is built (the
-- water under it read there).
function M.expand(plan, force, surface)
  if type(plan) ~= "table" then
    return nil, "a plan must be an object"
  end
  local err, locked = build_plan_check.check(plan, force)
  if err then
    return nil, (locked and M.LOCKED_PREFIX or "build plan:") .. " " .. err
  end
  local water, bad = {}, nil
  if surface then
    water, bad = water_under(plan, surface)
  end
  local refusal = expand_refusal(plan, force, water, bad)
  if refusal then
    return nil, refusal
  end
  local steps = {}
  local loads, fills = fills_apart(plan)
  local whole = #(plan.removals or {}) > 0 or #(plan.turns or {}) > 0 or plan.resource or #water > 0
  if plan.by_piece and not whole then
    add_by_piece(steps, plan, loads)
    add_fill_items(steps, fills, true)
    add_fills(steps, fills)
    return steps
  end
  local order, counts, given = part_counts(plan, water)
  add_short_parts(steps, plan, order, counts, given)
  add_removals_and_parts(steps, plan, order, counts)
  add_fill_items(steps, all_loads(plan, loads))
  add_fill_items(steps, fills, true)
  add_landfill(steps, water)
  add_pieces(steps, plan, loads)
  add_fills(steps, fills)
  return steps
end

-- The pieces a task put down, [{entity, x, y}] at their real positions -- recorded by
-- task_pool.lua when each place step finishes (t.placed), for any task.
function M.placed(t)
  return t.placed
end

return M
