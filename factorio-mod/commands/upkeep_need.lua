-- The fuel upkeep's need measures (commands/upkeep.lua): how long a burner's fuel lasts,
-- how full its output is, and the priority of a burner's or a fuel chest's need --
-- p = log2(target / max(1, t)), lowered by the output's fill: p' = 1 + (p - 1) x
-- (1 - 0.9 x fill) (Zdendys: a production's shortage in TIME left, by its reciprocal;
-- products piling up need the supply less, a full output still leaves a little), a fuel that presses
-- above every build (fuel_rank) --, and the one table
-- of her stock's numbers: when it is short, what it is filled up to, the stack of a material that stays
-- hers, and the most she holds of an item while she supplies nothing (P8).
local F = require("commands.upkeep_feeds")
local priority = require("commands.priority")
local Fuel = require("commands.fuel_items")

local M = {}

-- (shared by the fuel upkeep and the feed upkeep, commands/upkeep_feed.lua)
-- a machine on a supply line delivering nothing is hers only under this many seconds of
-- fuel or input (a sparse belt's inserter waits now and then; a dead line's machine
-- drops below it, and a scan plus a walk fit in it while she is free)
M.LINE_DRY_S = 60
-- below this share of a stack her stock of an item is short (the stock upkeep's
-- trigger)
M.STOCK_LOW_SHARE = 0.5
-- what her stock of an item is filled up to (Zdendys: 70 % of a stack)
M.STOCK_TARGET_SHARE = 0.7
-- the stacks she holds at most while she supplies nothing (idle_stacks): of a material or an
-- intermediate, and of anything else
M.MATERIAL_STACKS = 2
M.OTHER_STACKS = 1
-- the stacks of a material that stay hers to work with: a part made ahead takes only what she holds
-- beyond them (stock_surplus), and a room request leaves them of a stock item (upkeep_surplus) -- more
-- than STOCK_TARGET_SHARE, so nothing is given away to be fetched back
M.WORKING_STACKS = 1
-- the share of her slots kept free for her builds while she carries coal for the burners (P4)
M.FREE_SHARE = 0.25
-- an underfed machine (its line delivering nothing) is logged at most once this long
M.UNDERFED_LOG_TICKS = 18000
-- the science packs are plain items, no item type marks them: their item subgroup does
local PACK_SUBGROUP = "science-pack"
-- the one material a floor can be laid of too (every other such item is made to be laid)
local FLOOR_MATERIAL = "stone-brick"
-- Zdendys 2026-11-09 (factorio-ai docs/architecture_roles.md Decided 5): a burner is
-- fuelled by hand -- to full -- once its fuel slot holds this share of a stack or less,
-- or its fuel lasts under FUEL_LOW_S, whichever comes first (a stone furnace's half slot
-- lasts ~18 min, a burner drill's ~11 min)
M.FUEL_SKIP_SHARE = 0.5
M.FUEL_LOW_S = 300
-- a burner whose slot takes fewer items than this is not fuelled (review: a hand-fed
-- boiler's full slot lasts ~111 s, always under FUEL_LOW_S -- a task for 1 coal after
-- every coal it burned); the upkeep's MIN_BATCH
M.MIN_ROOM = 5
-- the least priority of a low burner's or chest's need (its fuel may still last far
-- longer than the target -- a stone furnace's half slot ~1100 s: a task still, the
-- lowest)
M.MIN_P = 1.01
-- the most seconds of fuel or input a need's time left is measured against
M.TARGET_S = 300
-- Zdendys 2026-11-09 (Decided 5): a supply chest holds this many stacks of coal at
-- least -- filled up to it once it holds CHEST_LOW_STACKS or less (the half, as a
-- burner's slot) or its burners' fuel lasts under FUEL_LOW_S
M.CHEST_STACKS = 4
M.CHEST_LOW_STACKS = 2

-- P15 (the base is never short of power; the plant first): the plant's fuel -- a boiler's
-- own need and a fuel chest's whose burners include a boiler -- ranks by its urgency. A
-- dark plant (its fuel gone or lasting no longer than PLANT_DARK_S: a scan plus a walk to
-- a far boiler, as FED_DRY_S) outranks every other need: its p is PLANT_P, above the
-- log2 of the target in seconds any other need reaches (TARGET_S, 300 s: 8.2). A plant
-- only topping up keeps the p of its own time left -- a boiler's target is what its full
-- slot lasts (~111 s: at most 6.8), so a burner without fuel goes before it.
M.PLANT_P = 16
M.PLANT_DARK_S = 30

-- a need with no more than this many seconds of fuel is a burner about to go dry: it gets
-- coal even while another task awaits coal (upkeep_scan_tasks, task_pool_claims.short_of)
M.URGENT_FUEL_S = 60
-- the least rank of a fuel need that presses: a relocation's, the next above every build's
-- (priority.BUILD_MAX)
local PRESSING_P = priority.BASE.relocate

-- Why: one rule decides which fuel comes before everything else, for the upkeep tasks and the
-- coal fetch alike (priority.chore_below orders them). What: FIRST_PLANT for the plant's own
-- fuel, FIRST_DRY for another burner whose fuel lasts URGENT_FUEL_S or less at its full
-- consumption (upkeep_need.fuel_seconds) -- FIRST_DRY_YIELDS for one that goes after an open
-- restart (n.gives_way: restart_fires) --, else nil. `n`: a need or a short entry ({t, plant,
-- gives_way}).
function M.comes_first(n)
  if n.plant then
    return priority.FIRST_PLANT
  end
  if (n.t or math.huge) > M.URGENT_FUEL_S then
    return nil
  end
  return n.gives_way and priority.FIRST_DRY_YIELDS or priority.FIRST_DRY
end

-- Whether the item prototype `proto` is a material or an intermediate: nothing she places or lays, wears,
-- shoots or hands to a lab.
local function is_material(proto)
  if proto.type ~= "item" or proto.place_result or proto.place_as_equipment_result then
    return false
  end
  if proto.place_as_tile_result and proto.name ~= FLOOR_MATERIAL then
    return false
  end
  return proto.subgroup.name ~= PACK_SUBGROUP
end

-- Why: his one rule for all materials and intermediates (P8), so no put-away has a limit of its own.
-- What: the most stacks of `item` she holds while she supplies nothing -- MATERIAL_STACKS of a material
-- or an intermediate (is_material), OTHER_STACKS of anything else. What her tasks, her ready builds and
-- the controller's holds need comes on top (upkeep_kept_back), never into it.
function M.idle_stacks(item)
  return is_material(prototypes.item[item]) and M.MATERIAL_STACKS or M.OTHER_STACKS
end

-- The tick the burners of need `n` ({t}: their fuel's seconds left) run dry, or nil (none known):
-- an ended chore's own (priority.runs_dry_within).
function M.dry_tick(n)
  local t = n.t
  if not t or t == math.huge then
    return nil
  end
  return game.tick + math.floor(t * 60)
end

-- Why: a hand-fed boiler's full slot lasts under two minutes and its task always comes first (P15); a
-- coal round that gave way to each would go back to the plant after every store.
-- What: whether the open fuel task `t` cannot wait for the round's next store: a burner about to go
-- dry, or the plant dark or about to be (PLANT_DARK_S).
function M.cannot_wait(t)
  if t.comes_first == priority.FIRST_PLANT then
    return t.dry_tick ~= nil and t.dry_tick <= game.tick + M.PLANT_DARK_S * 60
  end
  return t.comes_first == priority.FIRST_DRY or t.comes_first == priority.FIRST_DRY_YIELDS
end

-- Why: what feeds many boilers lasts little longer than URGENT_FUEL_S when full: measured by that alone it
-- would press from its first burnt coal on and make her its stoker. What: whether `t` seconds of fuel against
-- the need's own `target` press: about to go dry, and less than half of the target left.
function M.presses(t, target)
  return t <= math.min(M.URGENT_FUEL_S, target / 2)
end

-- The comes_first of a fetch serving the needs `short` (upkeep_batch.short_entry): FIRST_DRY
-- when any of them is a burner about to go dry (it is never held); FIRST_DRY_YIELDS when each such
-- one goes after an open restart, but not while the fetch keeps the plant from going dark; else
-- FIRST_PLANT when any is the plant's, else nil.
function M.fetch_first(short)
  local seen, dark = {}, false
  for _, n in ipairs(short) do
    seen[M.comes_first(n) or "none"] = true
    dark = dark or (n.plant and n.t <= M.PLANT_DARK_S)
  end
  local yields = seen[priority.FIRST_DRY_YIELDS]
  if seen[priority.FIRST_DRY] or (yields and dark) then
    return priority.FIRST_DRY
  end
  return yields and priority.FIRST_DRY_YIELDS or seen[priority.FIRST_PLANT] and priority.FIRST_PLANT or nil
end

-- statuses in which a burner needs no fuel now (a mined-out drill, nothing to smelt)
M.NO_NEED = {
  [defines.entity_status.no_minable_resources] = true,
  [defines.entity_status.no_ingredients] = true,
}

-- Whether a burner needs no fuel now: NO_NEED, or a drill whose resource is gone
-- whatever its status (upkeep_feeds.drill_mined_out: one without fuel reads no_fuel).
function M.no_need(e)
  return M.NO_NEED[e.status] or (e.type == "mining-drill" and F.drill_mined_out(e))
end

-- (seconds its fuel lasts, seconds its slots filled would last -- each slot with the
-- fuel it holds, an empty one with `fuel` --, joules per tick, the joules it holds) at
-- full consumption; nil when not measurable. (review: a slot holding wood has no room
-- for coal -- measured by coal alone, its full slot was what it held, and it never
-- showed a need until the slot ran empty)
function M.fuel_seconds(e, fuel)
  local burner = e.burner
  if not burner or not burner.inventory then
    return nil
  end
  local usage = e.prototype.get_max_energy_usage(e.quality) -- joules per tick
  if not usage or usage <= 0 then
    return nil
  end
  local inv = burner.inventory
  local energy = (burner.remaining_burning_fuel or 0) + Fuel.energy(inv)
  local full = energy
  for i = 1, #inv do
    local stack = inv[i]
    local held = stack.valid_for_read
    local proto = held and stack.prototype or prototypes.item[fuel]
    if proto then
      full = full + math.max(0, proto.stack_size - (held and stack.count or 0)) * (proto.fuel_value or 0)
    end
  end
  return energy / (usage * 60), full / (usage * 60), usage, energy
end

-- Its output's fill, 0 .. 1 (products piling up -- nothing takes them off).
function M.output_fill(e)
  local s = e.status
  if
    s == defines.entity_status.full_output or s == defines.entity_status.waiting_for_space_in_destination
  then
    return 1
  end
  if e.type == "furnace" then
    local out = e.get_inventory(defines.inventory.crafter_output)
    if out and #out > 0 then
      local fill = 0
      for _, item in pairs(out.get_contents()) do
        local proto = prototypes.item[item.name]
        local stack = proto and proto.stack_size or 50
        fill = math.max(fill, item.count / stack)
      end
      return math.min(1, fill)
    end
  end
  return 0
end

-- The need `need` marked as the plant's fuel when `plant` (need.plant), and raised to
-- PLANT_P when the plant is dark (need.dark: its fuel lasts PLANT_DARK_S or less); a top-up
-- keeps its own p. The upkeep's task slots hold at most its PLANT_MAX_TASKS plant needs
-- that are not dark (upkeep_scan_tasks), so the plant's top-ups never crowd out the burners.
function M.plant_first(need, plant)
  if not (need and plant) then
    return need
  end
  need.plant = true
  if need.t and need.t <= M.PLANT_DARK_S then
    need.p, need.dark = M.PLANT_P, true
  end
  return need
end

-- The priority `p` lowered by an output's fill.
local function lowered(p, fill)
  return 1 + (p - 1) * (1 - 0.9 * fill)
end

-- The priority of a need from its time left and target, lowered by an output's fill
-- (nil: not short).
function M.priority_of(t, target, fill)
  if target <= 1 then
    return nil
  end
  local p = math.log(target / math.max(1, t), 2)
  return p > 1 and lowered(p, fill) or nil
end

-- Why: fuel is ranked by the time left alone (factorio-ai P25), never by how much is missing: many coal
-- short with minutes left kept the builds waiting. What: the rank of a fuel need (the round for them
-- all: upkeep_fetch): priority_of, above every build while it `presses`, at least MIN_P.
function M.fuel_rank(t, target, fill, presses)
  local p = math.max(M.priority_of(t, target, 0) or M.MIN_P, presses and PRESSING_P or M.MIN_P)
  return math.max(M.MIN_P, lowered(p, fill))
end

-- The share of its fuel slots' stacks a burner holds, 0 .. 1 (each slot by the fuel it
-- holds; an empty one counts a stack of `fuel` -- review of 0.16.176: the slot rule
-- judges items, not seconds), and the items its slots still take.
function M.fuel_slot_share(e, fuel)
  local inv = e.burner and e.burner.inventory
  if not inv or #inv == 0 then
    return 1, 0
  end
  local held, cap = 0, 0
  for i = 1, #inv do
    local stack = inv[i]
    local proto = stack.valid_for_read and stack.prototype or prototypes.item[fuel]
    if proto then
      cap = cap + proto.stack_size
      held = held + (stack.valid_for_read and stack.count or 0)
    end
  end
  if cap <= 0 then
    return 1, 0
  end
  return held / cap, cap - held
end

-- Whether a burner's fuel is low (Zdendys 2026-11-09): its slot at FUEL_SKIP_SHARE of a
-- stack or less, or its fuel lasting under FUEL_LOW_S -- whichever comes first.
function M.fuel_low(share, t)
  return share <= M.FUEL_SKIP_SHARE or t < M.FUEL_LOW_S
end

-- A burner's upkeep need -- its fuel slot filled to full (Zdendys 2026-11-09) once its
-- fuel is low (fuel_low), or while `filling` (a fill that brought less than full goes
-- on): {p, t, target, usage, fill, full = true}, or nil (no task: not measurable,
-- needing no fuel now, not low, or its slot taking fewer than MIN_ROOM items). p from
-- its seconds left against min(target_s, a full slot), lowered by its output's fill (fuel_rank).
function M.burner_need(e, target_s, fuel, filling)
  if M.no_need(e) then
    return nil
  end
  local share, room = M.fuel_slot_share(e, fuel)
  if share >= 1 or room < M.MIN_ROOM then
    return nil
  end
  local t, full, usage = M.fuel_seconds(e, fuel)
  if not t then
    return nil
  end
  if not (filling or M.fuel_low(share, t)) then
    return nil
  end
  local target = math.min(target_s, full)
  local fill = M.output_fill(e)
  local p = M.fuel_rank(t, target, fill, M.presses(t, target))
  return { p = p, t = t, target = target, usage = usage, fill = fill, full = true }
end

-- A fuel chest's need for the burners it feeds (group: {chest, usage = their joules per
-- tick together, energy = the joules they hold, fill = the least output fill among
-- them}) -- Zdendys 2026-11-09 (Decided 5): a supply chest is kept at CHEST_STACKS
-- stacks of `fuel` at least, a task now and then: once its fuel is worth CHEST_LOW_STACKS
-- stacks or less, or the chest's fuel and theirs last under min(FUEL_LOW_S, half of
-- what a full chest and theirs last) over their consumption together (review: each
-- burner counting the whole chest as its own overrated it N times), or while `filling`
-- (a fill that brought less goes on), it is filled up to CHEST_STACKS (missing_j, the
-- joules missing): {p, t, target, usage, fill, into = the chest, missing_j}, or nil
-- (fewer than MIN_ROOM items short of CHEST_STACKS). p from t against target =
-- min(target_s, what a full chest and theirs last) (fuel_rank).
function M.chest_need(group, target_s, fuel, filling)
  local proto = prototypes.item[fuel]
  if not proto or (proto.fuel_value or 0) <= 0 then
    return nil
  end
  local chest = group.chest
  local held_j = Fuel.energy(chest.get_inventory(defines.inventory.chest))
  local stack_j = proto.stack_size * proto.fuel_value
  local t = (group.energy + held_j) / (group.usage * 60)
  -- (its target and the low mark: min(target_s, what a full chest and their fuel
  -- last), its half -- review: 4 stacks last two boilers ~222 s, always under
  -- FUEL_LOW_S, a 5-coal task at nearly every scan)
  local full_t = (group.energy + M.CHEST_STACKS * stack_j) / (group.usage * 60)
  local target = math.min(target_s, full_t)
  local low_t = math.min(M.FUEL_LOW_S, full_t / 2)
  if not filling and held_j > M.CHEST_LOW_STACKS * stack_j and t >= low_t then
    return nil
  end
  local missing_j = M.CHEST_STACKS * stack_j - held_j
  if missing_j < M.MIN_ROOM * proto.fuel_value then
    return nil
  end
  return {
    p = M.fuel_rank(t, target, group.fill, M.presses(t, target)),
    t = t,
    target = target,
    usage = group.usage,
    fill = group.fill,
    into = chest,
    missing_j = missing_j,
  }
end

return M
