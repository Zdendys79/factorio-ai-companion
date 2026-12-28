-- The task pool's "fuel" step (task_pool.lua acting state): her free fuel item handed to
-- the burners at the step's target, the one AT the target first (its other fuel swapped
-- out when the step asks).
local u = require("commands.init")
local ledger = require("commands.task_pool_ledger")
local machine_fill = require("commands.machine_fill")
local Free = require("commands.free_stock")
local targeting = require("commands.task_pool_targeting")
local steps = require("commands.task_pool_steps")
local step_cause = require("commands.step_cause")
local Beside = require("commands.upkeep_fuel_beside")
local faults = require("commands.faults")

local M = {}

local FUEL_REACH = 3 -- mirrors fac_building_fuel's own radius (building.lua)

-- The burners within FUEL_REACH of `pos`, nearest first.
local function burners_at(c, pos)
  -- TYPE-FILTER BUG (2026-07-28, live-caught: belt-row-tap iron-output-
  -- inserter refuel stuck at "still starved" for 790+ consecutive cycles
  -- despite "topped up unit" logging success every time): "burner-inserter"
  -- is an entity NAME, not a `type` -- Factorio 2.0's real `type` value for
  -- every inserter (burner/fast/long-handed/etc) is "inserter". Using the
  -- name here in a `type=` filter matched ZERO inserters, always, silently
  -- -- live-reproduced via RCON: the identical query at the iron-output-
  -- inserter's own position (radius=3) returned only nearby furnaces/drills,
  -- never the inserter itself even at distance 0. Fixed to the real type;
  -- the `if fi then` check right below already skips non-burner inserters
  -- (no fuel_inventory), so widening to all "inserter"-type entities is safe.
  local es = c.entity.surface.find_entities_filtered {
    position = pos,
    radius = FUEL_REACH,
    type = { "furnace", "boiler", "inserter", "mining-drill" },
  }
  -- NEAREST-FIRST BUG (2026-07-28, live-caught during coal-row-refuel discard-
  -- pause investigation, episode 69): find_entities_filtered's return order is
  -- NOT distance-sorted (engine-internal order, observed live: a burner-inserter
  -- 1.58 tiles away was returned BEFORE the actual target burner-mining-drill
  -- sitting AT `pos`, distance 0). The delivery loop below spends `remaining`
  -- (the whole step.count budget) on whichever entity it reaches FIRST -- live-
  -- confirmed at (-55,-7): every refuel call handed its entire 10-coal budget to
  -- the row's own local fuel-inserter (room for 45 more, so it absorbed all 10
  -- every time) and the drill AT the query position never received any, despite
  -- the caller (_build_coal_row_refuel, belt_connect_ops.py) walking the
  -- companion to the drill's own exact position and issuing the fuel step
  -- targeted there -- 29+ consecutive low-fuel reads on the drill while its own
  -- neighbor inserter looked "fed". Same root class the mod's OTHER fuel queue
  -- (queues_fuel.lua's find_next_burner) already guards against via its own
  -- explicit table.sort by distance -- this step never got that same sort.
  -- Sorting nearest-to-`pos` first guarantees the entity the caller actually
  -- meant to target gets first claim on the budget; any leftover still spills
  -- over to a genuinely-nearby neighbor exactly as before.
  table.sort(es, function(a, b)
    return u.distance(a.position, pos) < u.distance(b.position, pos)
  end)
  return es
end

-- The places of the burners es[from..], in words.
local function places_of(es, from)
  local out = {}
  for i = from, #es do
    out[#out + 1] = string.format("(%.1f,%.1f)", es[i].position.x, es[i].position.y)
  end
  return table.concat(out, " ")
end

-- `have` of the step's item handed to the burners `es` in order, at most the step's count;
-- the amount delivered, and why burners were left unfed (nil: none was).
local function deliver(c, step, es, have)
  local remaining = step.count or 1
  local delivered = 0
  for i, e in ipairs(es) do
    if remaining <= 0 then
      break
    end
    if have <= 0 then -- (an insert of none is refused by the game: the rest is told, not fed)
      local text = "fuel: %d burner(s) left unfed at %s: her free %s was all given, %d of %d short"
      local left = #es - i + 1
      return delivered, string.format(text, left, places_of(es, i), step.item, remaining, step.count or 1)
    end
    local given = machine_fill.put_fuel(c, e, step.item, math.min(remaining, have))
    remaining, have, delivered = remaining - given, have - given, delivered + given
  end
  return delivered
end

-- Whether `burner`'s fuel inventory holds `item` and has no room for one more: fuelled with
-- the step's own fuel to full (a wrong fuel is swapped out first, when the step asks).
local function full_of(burner, item)
  local fi = burner.get_fuel_inventory()
  if not fi then
    return false
  end
  return fi.get_item_count(item) > 0 and not fi.can_insert({ name = item, count = 1 })
end

-- Why the burner the step is for, `burner`, takes none of `item`, or nil: its fuel slots hold others. Asked
-- before the hand-over, whose items then go to its neighbours alone.
local function refuses(burner, item)
  local fi = burner.get_fuel_inventory()
  if not fi or fi.can_insert({ name = item, count = 1 }) or full_of(burner, item) then
    return nil
  end
  local text = "fuel: the %s at (%.1f,%.1f) took no %s: its slots hold other fuel"
  return string.format(text, burner.name, burner.position.x, burner.position.y, item)
end

-- the [COALPUT] trace of a fuel step's coal (the early coal wait's trace: where her coal goes)
local function log_coal(t, pos, delivered)
  log(
    string.format(
      "[ai-companion] [COALPUT] fuel step: %d coal into burners at " .. "(%.1f,%.1f) (task %s kind %s)",
      delivered,
      pos.x,
      pos.y,
      tostring(t.id),
      tostring(t.kind)
    )
  )
end

-- Returns ok, err, result ({inserted, item}, reported in step_results).
function M.run(c, t, step)
  local pos = targeting.step_target_pos(t, step)
  local inv = c.entity.get_main_inventory()
  -- what she holds free: her task's own reservation and what no other task
  -- reserved (free_stock.givable -- an optional fuel step runs without its full
  -- reservation since 0.16.173, review)
  local have = Free.givable(t, c, step.item, inv.get_item_count(step.item))
  -- NIL-POS CRASH (2026-07-28, live-caught: this exact step permanently wedged
  -- storage.active_step[cid] for the rest of a live episode -- `pos` reaching
  -- here nil, then flowing unguarded into the table.sort comparator added by
  -- THIS SAME NIGHT's nearest-first fix a few hours earlier, crashed every ~5
  -- ticks forever with "attempt to index local 'b' (a nil value)" inside
  -- init.lua's M.distance -- the crash happened BEFORE ok/err was ever
  -- assigned, so the cursor-advance/active_step-release cleanup below never
  -- ran, and go_to()/move_to() (companion.py) reject EVERY subsequent walk
  -- request while active_step[cid] stays set -- explaining why "could not
  -- reach drill" then appeared at many UNRELATED iron/copper positions: the
  -- failure had nothing to do with any specific target, the companion was
  -- simply locked. step_target_pos() legitimately returns nil (see its own
  -- docstring, task_pool_targeting.lua) whenever a step's ctx position isn't
  -- resolved yet -- pick_next() (this file, ~line 190) already guards this
  -- exact case (`pos and u.distance(...) or 0`); this step never got the same
  -- guard. Fail the step cleanly instead of touching pos at all -- matches
  -- this function's own established "ok, err = false, ..." convention used
  -- for every other unresolvable-step case just below.
  if not pos then
    return false, "fuel: no target position resolved"
  end
  if have <= 0 then
    return false, "no " .. step.item .. " free in inventory"
  end
  local es = burners_at(c, pos)
  if #es == 0 then
    return false, "no burner near target", step_cause.gone()
  end
  -- swap: the target's other fuel (wood) into her inventory first, so the
  -- item fits it (task_pool_steps.swap_at_target) -- only at her own burner AT
  -- the position; one she cannot empty fails the step, no item handed to
  -- its neighbours (review: they took the whole budget, the step "done")
  local swap_err = steps.swap_at_target(c, step, es[1], pos, have)
  if swap_err then
    return false, swap_err
  end
  local refused = refuses(es[1], step.item)
  local delivered, unfed = deliver(c, step, es, have)
  if unfed then
    ledger.note_step(t, unfed)
  end
  -- FALSE-SUCCESS BUG (2026-07-28, same live incident): `ok` was never
  -- set in this branch once `es` was non-empty, so a cycle where every
  -- nearby burner already had a full fuel inventory (confirmed live: all
  -- 4 furnaces/drills sat at fuel=50/50 the whole stall) silently
  -- "succeeded" with delivered=0 -- the caller (_build_coal_row_refuel,
  -- belt_connect_ops.py) logged "topped up unit" every single attempt
  -- while the real fuel count never moved, hiding the failure completely.
  if delivered == 0 and full_of(es[1], step.item) then
    -- (its burner already holds a full slot of the item: what the step is for stands)
    return true, nil, { inserted = 0, item = step.item, full = true }
  end
  if delivered == 0 then
    local why = "no burner nearby had room for " .. step.item .. ": " .. places_of(es, 1)
    return false, refused or why, refused and step_cause.fuelled()
  end
  if refused then -- (its neighbours got it: the burner itself burns what it holds)
    faults.usual(refused, "burner_fuelled")
  end
  ledger.consume(t, step.item, delivered) -- used up: out of the reservations
  if step.item == "coal" then
    log_coal(t, pos, delivered)
  end
  local beside = t.kind == "upkeep" and Beside.give(c, t, step.item) or nil
  -- (reported in step_results)
  return true, nil, { inserted = delivered, item = step.item, beside = beside }
end

return M
