-- The turret creep's turrets an order left standing (factorio-ai docs/combat.md 3.5;
-- commands/nest_worm_fight.lua places them, commands/nest_clear.lua ends the orders), and a stand's
-- turrets once its fight is over (3.4; commands/combat_stand.lua).
--
-- Why: an order that ends before its worms are dead (a stalemate, a flight, a stop, a member gone)
-- and a fight beside her turrets must leave no turret of hers behind: they are her items, made of
-- the base's plates (P6).
-- What:
-- - book(placed, holder): the turrets still standing ({turret, worm} records; a stand's have no
--   worm) booked with the companion who placed them (storage.nest_turrets_left);
-- - armed(units, ammo): the booked turrets of the worms `units` standing with `ammo` in them now
--   (a new order's judge counts them in its fight: nest_technique.beside);
-- - adopt(units): the booked turrets of the worms `units` ({[unit] = true}) handed to a new order
--   on their nest (its placed list) and dropped from the book;
-- - sweep(): each booked turret gone is dropped; one whose worm is dead (or none) and that stands
--   off every seen nest's keep-off and every wave's area (combat_flight.in_danger: her walk to it
--   is no fight) becomes a pick-up task of her own ("remove": her mining, its magazines with it --
--   task_pool_remove.lua) at the dismantling's priority, tried again RETRY_TICKS after one that
--   ended with the turret still standing or was refused, at most TRIES times -- then a fault
--   logged and the turret given up as lost (a stand's no longer marked short-lived: a guard of the
--   base while it stands).
local tools = require("commands.combat_tools")
local turret_place = require("commands.turret_place")
local flight_way = require("commands.combat_flight")
local nest_book = require("commands.nest_book")
-- (at load: the game allows require only while control.lua is parsed)
local ledger = require("commands.task_pool_ledger")

local M = {}

M.RETRY_TICKS = 3600 -- a pick-up that ended with the turret standing, or was refused, tried again
M.TRIES = 3 -- pick-ups tried before the turret is given up as lost (a fault)

local function left()
  storage.nest_turrets_left = storage.nest_turrets_left or {}
  return storage.nest_turrets_left
end

function M.book(placed, holder)
  for _, rec in ipairs(placed or {}) do
    if rec.turret.valid then
      local list = left()
      list[#list + 1] = { turret = rec.turret, worm = rec.worm, holder = holder }
    end
  end
end

function M.armed(units, ammo)
  local out = {}
  for _, rec in ipairs(left()) do
    local turret = rec.turret
    if turret.valid and units[rec.worm] and not rec.task and turret.get_item_count(ammo) > 0 then
      out[#out + 1] = turret
    end
  end
  return out
end

function M.adopt(units)
  local kept, adopted = {}, {}
  for _, rec in ipairs(left()) do
    if rec.turret.valid and units[rec.worm] and not rec.task then
      adopted[#adopted + 1] = { turret = rec.turret, worm = rec.worm }
    elseif rec.turret.valid then
      kept[#kept + 1] = rec
    end
  end
  storage.nest_turrets_left = kept
  return adopted
end

-- Whether the pick-up task of `rec` is still open.
local function open(rec)
  local t = rec.task and storage.tasks and storage.tasks[rec.task]
  return t ~= nil and t.status == "active"
end

-- Her pick-up task of the booked turret `rec` submitted; logged either way.
local function submit(rec)
  local p = rec.turret.position
  local r = ledger.submit_task(rec.holder, {
    { type = "remove", entity = tools.TURRET, x = p.x, y = p.y },
  }, "dismantle")
  rec.task, rec.retry, rec.tries = r.task_id, game.tick + M.RETRY_TICKS, (rec.tries or 0) + 1
  log(
    string.format(
      "[ai-companion] nest turrets: the turret at (%.1f,%.1f) left by an order or a stand -- pick-up %s",
      p.x,
      p.y,
      r.task_id and ("task " .. r.task_id) or ("not submitted: " .. tostring(r.error))
    )
  )
end

-- The body of the companion who placed `rec`'s turret, or nil.
local function body(rec)
  local c = rec.holder and storage.companions and storage.companions[rec.holder]
  return c and c.entity and c.entity.valid and c.entity or nil
end

-- Whether a pick-up of `rec` is due now: its worm dead (a stand's: none), its place off every seen
-- nest's keep-off and wave's area for her body (none: the submit refuses it, counted as a try), no
-- task of it open and its retry passed.
local function due(rec)
  local worm = nest_book.entity_of(rec.worm)
  local e = body(rec)
  return not (worm and worm.valid)
    and not (e and flight_way.in_danger(e, rec.turret.position))
    and not open(rec)
    and game.tick >= (rec.retry or 0)
end

-- The turret of `rec` given up as lost after TRIES pick-ups (a fault); a stand's is unmarked, so
-- that, standing on, it counts as a guard of the base (turret_place.marked_near).
local function lost(rec)
  turret_place.unmark(rec.turret)
  local p = rec.turret.position
  log(
    string.format(
      "[ai-companion] [FAULT] nest turrets: the turret at (%.1f,%.1f) not picked up in %d tries"
        .. " -- given up as lost",
      p.x,
      p.y,
      rec.tries
    )
  )
end

function M.sweep()
  local kept = {}
  for _, rec in ipairs(left()) do
    local give_up = rec.turret.valid and due(rec) and (rec.tries or 0) >= M.TRIES
    if give_up then
      lost(rec)
    elseif rec.turret.valid then
      if due(rec) then
        submit(rec)
      end
      kept[#kept + 1] = rec
    end
  end
  storage.nest_turrets_left = kept
end

return M
