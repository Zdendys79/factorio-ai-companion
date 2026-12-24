-- How strong the enemies of a nest or a camp proved in the last fight lost there (factorio-ai
-- docs/combat.md 3.5; P28: a fight that was lost is not fought again the same way).
--
-- Why: a lost fight tells what the prototypes do not: its enemies did more than the judge reckoned. That is
-- one number, their strength: how many of its units, for each one reckoned, the judge counts from then on
-- (nest_units_judge.fought) -- so the turrets, the rounds and the guns that win come out of its one
-- reckoning: a nest with fewer spawners takes fewer, better arms win again by themselves, and weaker ones
-- teach nothing less. The seconds, and with them her rounds, are as many times more: a
-- spawner heals whenever the group draws back, which no prototype tells.
-- What:
-- - of(parts, evo): the strength booked, the highest of the nest's structures; 1 with none, and once its
--   spawners send other unit kinds at evolution `evo` than in the lost fight: it told how strong those were;
--   and whether its units won a fight there: they count whole from then on (nest_units_judge.in_parts), also
--   once spent (lost for want of rounds tells nothing of them);
-- - won(evo, surface, area): whether the units of any spawner in a nest's `area` won a fight, a
--   neighbour's too: they stand in the same crowd (nest_crowd.near);
-- - of_order(order, evo): the same of what `order` fights, its nest or its camp;
-- - of_worms(parts, evo): the same for its worms (their gun seconds, their grenades), at most WORMS_MOST;
-- - names(camp, counts): a camp's units (name -> count) at its strength;
-- - lesson(order, group, evo, near, turrets): the strength a loss of `order`, given now, will book for its
--   target (order.lesson): one unit more than the group holds beside its `turrets` gun turrets (0: the guns
--   alone) -- at a nest beside one fewer than a turret a member more, so the next fight takes those; a camp's
--   that holds against every turret they may stand is not gone to until it shrinks or their arms are better.
--   SPENT when half of its turrets (a nest's: MIN_TURRETS at least) win what is reckoned: lost with TWICE
--   those it was not for the units' number, and the next one is judged at the strength 1 (none is refused
--   for good, none asks for turrets without end). A nest of worms alone: WORMS_MORE times its strength
--   before, to WORMS_MOST;
-- - dry_lesson(share): what one ended for want of rounds teaches (order.dry), gone to with `share` times the
--   rounds the plain reckoning takes: ROUNDS_MORE times those, to TWICE the plain ones; SPENT with TWICE;
-- - begin(order): the order's gather over, its fight begins: its deadline from now on, and the rounds each
--   member and each of their turrets has (order.rounds);
-- - look(order): one look at its fight: whether those of them still there have fewer rounds than at the
--   last one, or an act of its technique was made (order.fired) -- a member or a turret lost before that
--   tells nothing;
-- - note(order, dry): the fight of `order` lost (`dry`: for want of rounds): its lesson booked; the head of
--   the reason it ends with -- "stalemate: ", "spent: ", or "" (its fight had not begun, or no round of it
--   was fired: nothing is learned).
-- storage.nest_strength = {[a structure's unit number | "camp:<id>"] = {strength, evo = the evolution of
--   the lost fight (a camp: nil, its units are what they are), dry = true: no fight was lost to its units}}
local u = require("commands.init")
local arms = require("commands.combat_arms")
local nest_book = require("commands.nest_book")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")
local backline_rule = require("commands.nest_backline")

local M = {}

local CAMP = "camp:"
local TWICE = 2
local ROUNDS_MORE = 1.5
local WORMS_MORE, WORMS_MOST = 1.5, 2
local SPENT = 0
M.SPENT_HEAD = "spent: "
local MOST_UNITS = 1000 -- (units that hurt nobody are held in any number)

-- The unit kinds the spawners of `parts` send at evolution `evo`, as one text.
local function kinds(parts, evo)
  local names = {}
  for _, rec in ipairs(parts) do
    for _, name in ipairs(rec.type == "unit-spawner" and units.spawned(rec.name, evo) or {}) do
      names[#names + 1] = name
    end
  end
  return table.concat(names, " ")
end

function M.of(parts, evo)
  local book, most, whole = storage.nest_strength or {}, 1, false
  for _, rec in ipairs(parts) do
    local proved = book[rec.unit]
    if proved and (not proved.evo or kinds(parts, proved.evo) == kinds(parts, evo)) then
      most, whole = math.max(most, proved.strength), whole or not proved.dry
    end
  end
  return most, whole
end

local function key_of(id)
  return CAMP .. id
end

function M.won(evo, surface, area)
  for unit in pairs(storage.nest_strength or {}) do
    local part = type(unit) == "number" and nest_book.entity_of(unit)
    local spawner = part and part.valid and part.type == "unit-spawner"
    if spawner and part.surface == surface and u.distance(part.position, area) <= area.radius then
      local _, whole = M.of({ { unit = unit, type = part.type, name = part.name } }, evo)
      if whole then
        return true
      end
    end
  end
  return false
end

function M.of_order(order, evo)
  return M.of(order.camp and { { unit = key_of(order.camp.id) } } or order.parts, evo)
end

function M.of_worms(parts, evo)
  return math.min(M.of(parts, evo), WORMS_MOST)
end

function M.names(camp, counts)
  local strength, names = M.of_order({ camp = camp }), {}
  for name, count in pairs(counts) do
    names[name] = units.at_strength(count, strength)
  end
  return names
end

-- Whether the fight is SPENT (lesson): `fewest` turrets or more, half of its own, win what is reckoned.
local function is_spent(wins, reckoned, turrets, fewest)
  local half = math.floor(turrets / TWICE)
  return half >= fewest and wins(reckoned, half)
end

function M.lesson(order, group, evo, near, turrets)
  local parts, nest = order.parts, #order.parts > 0
  if nest and units.defenders(parts) == 0 then
    local before = M.of(parts, evo)
    return before < WORMS_MOST and before * WORMS_MORE or SPENT
  end
  local reckoned = units.fought(parts, near)
  local turret = turrets > 0 and tools.turret(group[1].e.force, group[1].kit.ammo) or nil
  local function wins(count, beside)
    local crowd = { live = near.live, booked = near.booked, names = near.names, whole = true,
      strength = count / reckoned }
    local armed = turret and { count = beside, turret = turret, on_turret = units.on_turret(turret) }
    return not units.defenders_why(group, parts, evo, armed, crowd)
  end
  if is_spent(wins, reckoned, turrets, nest and backline_rule.MIN_TURRETS or 1) then
    return SPENT
  end
  local beside, held = nest and turrets + #group - 1 or turrets, reckoned
  while held < MOST_UNITS and wins(held + 1, beside) do
    held = held + 1
  end
  return (held + 1) / reckoned
end

function M.dry_lesson(share)
  return share < TWICE and math.min(TWICE, ROUNDS_MORE * share) or SPENT
end

-- The rounds the magazines in the gun turret `turret` hold: of a backline's `ammo`, else of what it holds.
local function loaded(turret, ammo)
  if ammo then
    return turret.get_item_count(ammo) * prototypes.item[ammo].magazine_size
  end
  local slot = turret.get_inventory(defines.inventory.turret_ammo)[1]
  return slot.valid_for_read and slot.count * slot.prototype.magazine_size or 0
end

-- The rounds each member of `order` ("#<cid>") and each of its placed turrets (its unit number) has now;
-- of one that is gone none.
local function rounds_of(order)
  local rounds = {}
  for cid in pairs(order.members) do
    local c = (storage.companions or {})[cid]
    if c and c.entity and c.entity.valid then
      local kit = arms.armed(c.entity)
      rounds["#" .. cid] = kit and kit.rounds or 0
    end
  end
  for _, rec in ipairs(order.placed or {}) do
    if rec.turret and rec.turret.valid then
      rounds[rec.turret.unit_number] = loaded(rec.turret, order.backline and order.backline.ammo)
    end
  end
  return rounds
end

function M.begin(order)
  order.phase, order.deadline = "fight", game.tick + order.span
  order.rounds, order.fired = rounds_of(order), nil
end

function M.look(order)
  if order.fired or not order.rounds then
    return
  end
  local held, before, now = rounds_of(order), 0, 0 -- (together: rounds one hands to another are not fired)
  for who, rounds in pairs(held) do
    before, now = before + (order.rounds[who] or 0), now + rounds
  end
  order.rounds = held
  order.fired = now < before or (order.acts or 0) > 0 or nil
end

-- What the fight of `order` lost now teaches (`dry`: for want of rounds), or nil: it had not begun, or no
-- round of it was fired.
local function taught(order, dry)
  if order.phase ~= "fight" then
    return nil
  end
  M.look(order)
  return order.fired and (dry and order.dry or order.lesson) or nil
end

-- What `lesson` books of the lost fight of `order` (`dry`: for want of rounds), or nil: nothing to keep.
local function record_of(order, lesson, dry)
  local spent, _, beaten = lesson == SPENT, M.of_order(order, order.evo)
  local dry_only = dry and not beaten or nil -- (no fight was lost there to the units)
  if spent and dry_only then
    return nil
  end
  return { strength = spent and 1 or lesson, evo = order.evo, dry = dry_only }
end

function M.note(order, dry)
  local lesson = taught(order, dry)
  if not lesson then
    return ""
  end
  local book = storage.nest_strength or {}
  storage.nest_strength = book
  for key in pairs(book) do
    local camp = type(key) == "string" and tonumber(key:sub(#CAMP + 1)) or nil
    if not nest_book.to_clear({ camp = camp, units = { [key] = true } }) then
      book[key] = nil
    end
  end
  local record = record_of(order, lesson, dry)
  for key in pairs(order.camp and { [key_of(order.camp.id)] = true } or order.units) do
    book[key] = record
  end
  return lesson == SPENT and M.SPENT_HEAD or "stalemate: "
end

return M
