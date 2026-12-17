-- The fuel chests she supplies (the fuel upkeep, commands/upkeep.lua; Zdendys
-- 2026-11-09, factorio-ai docs/architecture_roles.md Decided 5: a supply chest is the
-- burners' inventory extended, kept at 4 stacks): a book per companion, the chests found
-- through their burners (upkeep.lua's scan: a burner's nearest fuel chest) and from the chest
-- roles (a fuel chest at a belt's start, upkeep_tap.lua: its burners are those its belt feeds,
-- P4), each judged at every scan while it stands on her surface (review: one judged only
-- through a burner passing the scan's gate had its task cancelled whenever its burners stood
-- idle or full) -- one need for all the burners it feeds (upkeep_need.chest_need).
local F = require("commands.upkeep_feeds")
local N = require("commands.upkeep_need")
local roles = require("commands.chest_roles")
local Tap = require("commands.upkeep_tap")

local M = {}

local function key_of(e)
  return string.format("%.1f,%.1f", e.position.x, e.position.y)
end

-- The companion's book: {[chest key] = {chest, burners = the burners it feeds, tick =
-- when they were read}} (storage.upkeep.chests[cid]).
function M.book(cid)
  storage.upkeep.chests = storage.upkeep.chests or {}
  storage.upkeep.chests[cid] = storage.upkeep.chests[cid] or {}
  return storage.upkeep.chests[cid]
end

-- The chest in the book (a new entity at the key starts afresh); `tap`: a fuel chest at a
-- belt's start (its burners read through its belt).
function M.remember(book, chest, tap)
  local ck = key_of(chest)
  if not book[ck] or book[ck].chest ~= chest then
    book[ck] = { chest = chest }
  end
  if tap then
    book[ck].tap = true
  end
end

-- Every fuel chest at a belt's start of her force on `surface` (chest roles, upkeep_tap.is_tap)
-- in the book.
function M.remember_taps(book, surface, force)
  for _, r in ipairs(roles.entries(surface, force)) do
    if Tap.is_tap(r) then
      M.remember(book, r.entity, true)
    end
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

-- The burners of a tap's list no tap judged before it books (`claimed`: unit number -> true;
-- those it keeps are booked to it): one tap per burner, so two taps on one belt never both
-- count its burners.
local function own_burners(burners, claimed)
  local out = {}
  for _, b in ipairs(burners) do
    local unit = b.valid and b.unit_number
    if unit and not claimed[unit] then
      claimed[unit] = true
      out[#out + 1] = b
    end
  end
  return out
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

-- The burners the book's chest `rec` feeds, read again after ctx.recheck (a tap's: those its
-- belt feeds, each booked to one tap).
local function burners_of(rec, ctx)
  if not rec.tick or game.tick - rec.tick >= ctx.recheck then
    rec.burners = rec.tap and Tap.burners(rec.chest) or F.chest_burners(rec.chest)
    rec.surplus = not rec.tap and feeds_lined_boiler(rec.burners)
    rec.tick = game.tick
  end
  return rec.tap and own_burners(rec.burners, ctx.claimed) or rec.burners
end

-- One chest of the book judged (see M.judge).
local function judge_one(book, ck, rec, ctx)
  local chest = rec.chest
  if not (chest and chest.valid) or chest.surface ~= ctx.surface then
    book[ck] = nil
    return
  end
  local burners = burners_of(rec, ctx)
  -- (a surplus chest, one an older save booked too, leaves the book at its first reading)
  if rec.surplus then
    book[ck] = nil
    return
  end
  local g = burner_group(chest, burners, ctx.fuel)
  local inv = chest.get_inventory(defines.inventory.chest)
  if g.usage <= 0 then
    -- (a tap is found again at every scan: kept with its reading until its recheck)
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
-- e)}): one need for all the burners it feeds (review: the whole chest's burners, not
-- only those under the scan's cheap check) -- their list read again after `recheck`
-- (review: area searches per chest at every scan); a burner idle for want of
-- ingredients counts (the chest is its buffer -- review: the chest's task was cancelled
-- at every gap in its ore), a mined-out drill does not; a chest on another surface, gone
-- or feeding nothing that burns is forgotten (a tap kept, its burners read at its recheck); a
-- chest with no room for coal or wood is full of fuel -- no need (review: serving its burners
-- by hand then went to burners whose chest supplies them). A chest's filling mark is dropped
-- once it needs nothing. The chests are judged in the order of their keys, so a burner two taps
-- feed is booked to the same tap at every scan (own_burners).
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
