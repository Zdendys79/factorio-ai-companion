-- The fuel chests she supplies (the fuel upkeep, commands/upkeep.lua; factorio-ai
-- docs/architecture_roles.md Decided 5: a supply chest is the burners' inventory extended,
-- kept at 4 stacks).
-- Why: a chest that fills burners must be judged as a whole -- one need for all the burners it
-- feeds -- and at every scan while it stands, not only when one of its burners passes the
-- scan's gate.
-- What: a book per companion of the chests found through their burners (upkeep.lua's scan: a
-- burner's nearest fuel chest), each judged at every scan while it stands on her surface
-- (upkeep_need.chest_need). A surplus chest of a fuel at a belt's start is never hers to fill
-- (factorio-ai P9: it is emptied onto its belt); it feeds no burner itself, so it never enters
-- the book. Only an entry an older save booked as such a chest (rec.tap) is still served, until
-- its belt is fed otherwise or the chest is gone (the old saves' transition, upkeep_legacy_tap).
local F = require("commands.upkeep_feeds")
local LegacyTap = require("commands.upkeep_legacy_tap")
local N = require("commands.upkeep_need")

local M = {}

local function key_of(e)
  return string.format("%.1f,%.1f", e.position.x, e.position.y)
end

-- The companion's book: {[chest key] = {chest, burners = the burners it feeds, tick =
-- when they were read, tap = an older save's head chest, fed = its belt is fed otherwise}}
-- (storage.upkeep.chests[cid]).
function M.book(cid)
  storage.upkeep.chests = storage.upkeep.chests or {}
  storage.upkeep.chests[cid] = storage.upkeep.chests[cid] or {}
  return storage.upkeep.chests[cid]
end

-- The chest in the book (a new entity at the key starts afresh).
function M.remember(book, chest)
  local ck = key_of(chest)
  if not book[ck] or book[ck].chest ~= chest then
    book[ck] = { chest = chest }
  end
end

-- The joint draw of the burners a chest feeds: {chest, usage, energy, fill = the
-- lowest output fill}; an invalid burner or a mined-out drill does not count.
local function burner_group(chest, burners, fuel)
  local g = { chest = chest, usage = 0, energy = 0, fill = 1 }
  for _, b in ipairs(burners) do
    local usage, energy
    if b.valid and not (b.type == "mining-drill" and F.drill_mined_out(b)) then
      usage, energy = select(3, N.fuel_seconds(b, fuel))
    end
    if usage then
      g.usage, g.energy = g.usage + usage, g.energy + energy
      g.fill = math.min(g.fill, N.output_fill(b))
    end
  end
  return g
end

-- Whether a chest feeds a boiler (its need is the plant's fuel: upkeep_need.plant_first).
local function feeds_plant(burners)
  for _, b in ipairs(burners) do
    if b.valid and b.type == "boiler" then
      return true
    end
  end
  return false
end

-- Whether `burners` hold a boiler a belt line feeds: its fuel chest is the plant's surplus
-- chest, an overflow buffer the belt fills (factorio-ai P15) -- never hers to fill.
local function feeds_lined_boiler(burners)
  for _, b in ipairs(burners) do
    if b.valid and b.type == "boiler" and F.feeds(b).other then
      return true
    end
  end
  return false
end

-- The burners the book's chest `rec` feeds, read again after ctx.recheck (an older save's
-- head chest: those its belt feeds, each booked to one such chest).
local function burners_of(rec, ctx)
  if not rec.tick or game.tick - rec.tick >= ctx.recheck then
    if rec.tap then
      rec.burners, rec.fed = LegacyTap.burners(rec.chest)
    else
      rec.burners = F.chest_burners(rec.chest)
      rec.surplus = feeds_lined_boiler(rec.burners)
    end
    rec.tick = game.tick
  end
  return rec.tap and LegacyTap.own(rec.burners, ctx.claimed) or rec.burners
end

-- One chest of the book judged (see M.judge).
local function judge_one(book, ck, rec, ctx)
  local chest = rec.chest
  if not (chest and chest.valid) or chest.surface ~= ctx.surface then
    book[ck] = nil
    return
  end
  local burners = burners_of(rec, ctx)
  -- (a surplus chest, one an older save booked too, leaves the book at its first reading; an
  -- older save's head chest once its belt is fed otherwise)
  if rec.surplus or rec.fed then
    book[ck] = nil
    return
  end
  local g = burner_group(chest, burners, ctx.fuel)
  local inv = chest.get_inventory(defines.inventory.chest)
  if g.usage <= 0 then
    -- (an older save's head chest stays booked until its belt is fed: its burners may stand
    -- idle for a while)
    if not rec.tap then
      book[ck] = nil
    end
  elseif
    inv
    and (inv.get_insertable_count(ctx.fuel) > 0 or inv.get_insertable_count(ctx.wood) > 0)
    and not ctx.is_off(chest)
  then
    local need = N.plant_first(
      N.chest_need(g, ctx.target_s, ctx.fuel, ctx.fill[ck] ~= nil),
      feeds_plant(burners)
    )
    if not need then
      ctx.fill[ck] = nil
    end
    ctx.add(need, chest)
  end
end

-- Each chest of the book judged (ctx: {surface = her surface,
-- recheck = ticks after which its burners are read again, fuel, wood = the fuels whose
-- room makes it fillable, target_s, fill = the filling marks by key, is_off(e), add(need,
-- e)}): one need for all the burners it feeds, not only those under the scan's cheap check
-- -- their list read again after `recheck`, not by area searches per chest at every scan; a
-- burner idle for want of ingredients counts (the chest is its buffer), a mined-out drill
-- does not; a chest on another surface, gone or feeding nothing that burns is forgotten; a
-- chest with no room for coal or wood is full of fuel -- no need, so the hand feeding never
-- goes to burners whose chest supplies them. A chest's filling mark is dropped once it needs
-- nothing. The chests are judged in the order of their keys, so a burner two older head chests
-- feed is booked to the same one at every scan.
function M.judge(book, ctx)
  local keys = {}
  for ck in pairs(book) do
    keys[#keys + 1] = ck
  end
  table.sort(keys)
  ctx.claimed = {}
  for _, ck in ipairs(keys) do
    judge_one(book, ck, book[ck], ctx)
  end
end

return M
