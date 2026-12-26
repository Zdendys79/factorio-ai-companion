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
-- - names(camp, counts): a camp's units (name -> count) at its strength, and that strength;
-- - lesson(order, group, evo, near, turrets): the strength a loss of `order`, given now, will book for its
--   target (order.on_loss): one unit more than the group holds beside its `turrets` gun turrets (0: the guns
--   alone) -- at a nest beside one fewer than a turret a member more, so the next fight takes those; a camp's
--   that holds against every turret they may stand is not gone to until it shrinks or their arms are better.
--   It is {strength, spent, arms = what they go with (nest_spent.arms)}: spent when half of its turrets (a
--   nest's: MIN_TURRETS at least) win what is reckoned -- lost with TWICE those it was not for the units'
--   number, and a nest is set aside with the strength it proved (set_aside). A nest of worms alone:
--   WORMS_MORE times its strength before, to WORMS_MOST, spent past it;
-- - dry_lesson(share): what one ended for want of rounds teaches (order.on_dry), gone to with `share` times
--   the rounds the plain reckoning takes: that share, to a whole kit's (fight_kit.SHARE), and spent with it
--   (less only an attack planned anew has, its kit part spent): the next one starts with a whole kit again;
-- - set_aside(group, parts): why the nest of `parts`, lost as spent, is not fought by `group` now, or nil:
--   its structures are fewer or the arms better (nest_spent.changed: judged as never fought, its units
--   whole), or nothing else is on offer (nest_spent.hold: judged with the strength it proved);
-- - begin(order): the order's gather over, its fight begins with the rounds each member and each of their
--   turrets has (order.rounds);
-- - look(order): one look at the order: whether those of them still there have fewer rounds than at the last
--   one (their fire); once so in its fight, or an act of its technique made, order.fired -- a member or a
--   turret lost before that tells nothing;
-- - note(order, dry): the fight of `order` lost (`dry`: for want of rounds): its lesson booked; the head of
--   the reason it ends with -- "stalemate: ", "spent: ", or "" (its fight had not begun, or no round of it
--   was fired: nothing is learned).
-- storage.nest_strength = {[a structure's unit number | "camp:<id>"] = {strength, evo = the evolution of
--   the lost fight (a camp: nil, its units are what they are), dry = true: no fight was lost to its units,
--   spent = nest_spent's record: set aside}}
local u = require("commands.init")
local arms = require("commands.combat_arms")
local arms_kept = require("commands.arms_kept")
local nest_book = require("commands.nest_book")
local fight_kit = require("commands.fight_kit")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")
local backline_rule = require("commands.nest_backline")
local spent_rule = require("commands.nest_spent")

local M = {}

local CAMP = "camp:"
local TWICE = 2
local ROUNDING = 1e-6 -- (of the share reckoned back from whole rounds)
local WORMS_MORE, WORMS_MOST = 1.5, 2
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
  return names, strength
end

-- Whether the fight is spent (lesson): `fewest` turrets or more, half of its own, win what is reckoned.
local function is_spent(wins, reckoned, turrets, fewest)
  local half = math.floor(turrets / TWICE)
  return half >= fewest and wins(reckoned, half)
end

function M.lesson(order, group, evo, near, turrets)
  local parts, nest = order.parts, #order.parts > 0
  if nest and units.defenders(parts) == 0 then
    local before = M.of(parts, evo)
    local strength = math.min(before * WORMS_MORE, WORMS_MOST)
    return { strength = strength, spent = before >= WORMS_MOST, arms = spent_rule.arms(group) }
  end
  local reckoned = units.fought(parts, near)
  local turret = turrets > 0 and tools.turret(group[1].e.force, group[1].kit.ammo) or nil
  local function wins(count, beside)
    local crowd = { live = near.live, booked = near.booked, names = near.names, whole = true,
      strength = count / reckoned }
    local armed = turret and { count = beside, turret = turret, on_turret = units.on_turret(turret) }
    return not units.defenders_why(group, parts, evo, armed, crowd)
  end
  local beside, held = nest and turrets + #group - 1 or turrets, reckoned
  while held < MOST_UNITS and wins(held + 1, beside) do
    held = held + 1
  end
  local spent = is_spent(wins, reckoned, turrets, nest and backline_rule.MIN_TURRETS or 1)
  return { strength = (held + 1) / reckoned, spent = spent, arms = spent_rule.arms(group) }
end

function M.dry_lesson(share)
  local most = fight_kit.SHARE
  return { strength = math.max(1, math.min(most, share)), spent = share >= most - ROUNDING }
end

-- The record of a structure of `parts` whose nest is set aside, or nil.
local function record_aside(parts)
  for _, rec in ipairs(parts) do
    local proved = (storage.nest_strength or {})[rec.unit]
    if proved and proved.spent then
      return proved
    end
  end
  return nil
end

function M.set_aside(group, parts)
  local proved = record_aside(parts)
  if not proved then
    return nil
  end
  if spent_rule.changed(proved.spent, group) then
    for unit in pairs(proved.spent.units) do
      storage.nest_strength[unit] = { strength = 1, evo = proved.evo, dry = proved.dry }
    end
    return nil
  end
  if not spent_rule.hold(proved.spent) then
    return nil
  end
  return M.SPENT_HEAD .. "lost with twice what its reckoning takes: offered again once fewer of its "
    .. "structures stand or the arms are better"
end

-- The rounds the magazines in the gun turret `turret` hold.
local function loaded(turret)
  local count, magazine = arms_kept.loaded(turret)
  return magazine and count * prototypes.item[magazine].magazine_size or 0
end

-- The rounds each member of `order` ("#<cid>") and each of its placed turrets (its unit number) has now;
-- of one that is gone none.
local function rounds_of(order)
  local rounds = {}
  for cid in pairs(order.members) do
    local e = u.body(cid)
    if e then
      local kit = arms.armed(e)
      rounds["#" .. cid] = kit and kit.rounds or 0
    end
  end
  for _, rec in ipairs(order.placed or {}) do
    if rec.turret and rec.turret.valid then
      rounds[rec.turret.unit_number] = loaded(rec.turret)
    end
  end
  return rounds
end

function M.begin(order)
  order.phase, order.rounds, order.fired = "fight", rounds_of(order), nil
end

function M.look(order)
  local held, before, now = rounds_of(order), 0, 0 -- (together: rounds one hands to another are not fired)
  local had = order.rounds or held
  for who, rounds in pairs(held) do
    before, now = before + (had[who] or 0), now + rounds
  end
  local fires = now < before
  order.rounds = held
  order.fired = order.fired or fires or (order.acts or 0) > 0 or nil
  return fires
end

-- What the fight of `order` lost now teaches (`dry`: for want of rounds), or nil: it had not begun, no round
-- of it was fired, or it is a dry one of an order that reckoned none (never on_loss for it: that tells of the
-- units, which did not win).
local function taught(order, dry)
  if order.phase ~= "fight" then
    return nil
  end
  M.look(order)
  if not order.fired then
    return nil
  elseif dry then
    return order.on_dry
  end
  return order.on_loss
end

-- What `lesson` books of the lost fight of `order` (`dry`: for want of rounds). (A spent camp is not set
-- aside -- its units move on or come to the base --: it is judged as never fought.)
local function record_of(order, lesson, dry)
  local _, beaten = M.of_order(order, order.evo)
  local dry_only = dry and not beaten or nil -- (no fight was lost there to the units)
  if lesson.spent and order.camp then
    return { strength = 1, dry = dry_only }
  end
  local aside = lesson.spent and spent_rule.loss(order.units, order.on_loss.arms) or nil
  return { strength = lesson.strength, evo = order.evo, dry = dry_only, spent = aside }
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
  return lesson.spent and M.SPENT_HEAD or "stalemate: "
end

return M
