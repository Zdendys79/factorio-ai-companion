-- The magazines a member fills into her turrets of a clearing's backline (factorio-ai docs/combat.md
-- 3.5; P28).
--
-- Why: the lure waits until the backline is armed, and a backline that shot its magazines off in one round is
-- the refuge of the next only once it is filled again -- from what her own gun can spare.
-- What (hers: also a turret of a member who holds no magazine for it; the members' rounds are the group's):
-- - fill(order, cid, e): her move filling a backline turret of hers short of its magazines: her walk to it,
--   round the arc, or her work there; false and why when no way leads to it, nil when none is short or she
--   holds none;
-- - refill(order, cid, e, fought): ... in the fight, once she fought or fled since her last look at the lure
--   (`fought`) and a turret of hers is down to half its magazines, or one is empty: each of hers that
--   fired since its last refill gets an equal part of what she holds then, one part more is her gun's
--   (after each small fight, the way round the arc took longer than the nest breeds what had fallen);
--   false and why when no way leads to any of them and no member can refill another;
-- - load_up(order, each, more): every backline turret short of `each` magazines is to be loaded to that many
--   in the fight, by the member who placed it, and each member sets `more` (cid -> count) of hers beside them
--   (nest_backline_longer.set): the order reckons with more units than its line was set for;
-- - loading(order, cid): whether she still has such a turret to load ("home": on her way to the backline's
--   home first, which leads round the nest; "turrets"), nil; at_home(order, cid), loaded(order, cid): she is
--   there; she is done, or goes no farther with it;
-- - load(order, cid, e): her move loading the next of them, by a way into no danger; nil once none is left to
--   load so;
-- - can_refill(order): whether a member has such a part for a turret due, or an empty one, of hers, or the
--   line is being loaded or made longer (order.loads);
-- - carried(order): the magazines for the backline its members hold together;
-- - order.loads = {each, by = {cid -> loading's word}, more = {cid -> the turrets she still sets}};
--   order.refill[cid] = {unit -> true}: the turrets still due in her refill under way;
--   order.filled[unit] = the magazines in it after its last refill;
--   order.no_way[unit] = true: no way led to it in this lure (nest_lure), asked again after her next
--   fight.
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local command_args = require("commands.command_args")
local load = require("commands.nest_backline_load")
local lures = require("commands.nest_lure")
local supply = require("commands.nest_supply")
local turret_place = require("commands.turret_place")
local way = require("commands.nest_backline_way")

local M = {}

-- Whether `cid` fills the turret of `rec`: its placer does, any member that of one who holds nothing for it.
local function fills(order, cid, rec)
  local placer = rec.placer ~= cid and order.members[rec.placer] and u.body(rec.placer)
  return rec.placer == cid or not placer or arms_kept.carried(placer, order.backline.ammo) < 1
end

-- The standing backline turrets she fills (fills) short of their magazines, none that fired nothing since its
-- last refill or that no way led to in this lure; whether one of them is empty, and whether one is down to
-- half of them.
local function shorts(order, cid)
  local out, empty, low = {}, false, false
  for _, rec in ipairs(order.placed or {}) do
    if fills(order, cid, rec) and load.lacks(order, rec, order.backline.each) > 0 then
      local inside, unit = load.magazines_in(rec.turret), rec.turret.unit_number
      local fired = inside < (order.filled and order.filled[unit] or math.huge)
      if fired and not (order.no_way and order.no_way[unit] and lures.under_way(order, cid)) then
        out[#out + 1] = rec
        empty = empty or inside == 0
        low = low or 2 * inside <= order.backline.each
      end
    end
  end
  return out, empty, low
end

-- The turrets her refill is to fill now -- all of hers short once she `fought` and one is low, else those
-- still due, else all when one is empty -- and the equal part of what she holds for each.
local function due_of(order, cid, e, fought)
  local short, empty, low = shorts(order, cid)
  local open, out = order.refill and order.refill[cid] or {}, {}
  for _, rec in ipairs(short) do
    out[#out + 1] = open[rec.turret.unit_number] and rec or nil
  end
  if (fought and low) or (#out == 0 and empty) then
    out = short
  end
  return out, math.floor(arms_kept.carried(e, order.backline.ammo) / (#out + 1))
end

-- Her move filling up to `magazines` into the turret of `rec`; second, whether that is done; or false, done
-- and why no way leads there. In the fight also none into a danger: she would flee it and come back for the
-- turret, to and fro.
local function serve(order, cid, e, rec, magazines)
  if u.distance(e.position, rec.turret.position) > command_args.reach(e) - 0.5 then
    local move, why = way.go(order, cid, e, way.place_stand(order.backline, e, rec.turret.position))
    if move and order.phase == "fight" and not way.safe_walk(order, e, move.walk) then
      move, why = false, "a danger lies on her way to it"
    end
    return move, move == false, why
  end
  if supply.makes_room(e, rec.turret, order.backline.ammo) then
    turret_place.fill(e, rec.turret, order.backline.ammo, magazines)
  end
  return { stand = true }, true
end

function M.fill(order, cid, e)
  local short = shorts(order, cid)[1]
  if not short or arms_kept.carried(e, order.backline.ammo) < 1 then
    return nil
  end
  local move, _, why = serve(order, cid, e, short, load.lacks(order, short, order.backline.each))
  return move, why
end

function M.load_up(order, each, more)
  local by = {}
  for cid in pairs(more) do
    by[cid] = "home"
  end
  for _, rec in ipairs(order.placed or {}) do
    if load.lacks(order, rec, each) > 0 then
      by[rec.placer] = "home"
    end
  end
  order.loads = { each = each, by = by, more = more }
end

function M.loading(order, cid)
  return order.loads and order.loads.by[cid]
end

function M.at_home(order, cid)
  order.loads.by[cid] = "turrets"
end

function M.loaded(order, cid)
  order.loads.by[cid] = nil
  if next(order.loads.by) == nil then
    order.loads = nil
  end
end

function M.load(order, cid, e)
  for _, rec in ipairs(order.placed or {}) do
    local lacks = rec.placer == cid and load.lacks(order, rec, order.loads.each) or 0
    if lacks > 0 and arms_kept.carried(e, order.backline.ammo) > 0 then
      local move = serve(order, cid, e, rec, lacks)
      if move and (move.walk or load.lacks(order, rec, order.loads.each) < lacks) then
        return move
      end
    end
  end
  M.loaded(order, cid)
  return nil
end

function M.can_refill(order)
  if order.loads then
    return true
  end
  for cid in pairs(order.members) do
    local e = u.body(cid)
    if e then
      local due, part = due_of(order, cid, e, false)
      if #due > 0 and part > 0 then
        return true
      end
    end
  end
  return false
end

function M.carried(order)
  local magazines = 0
  for cid in pairs(order.members) do
    local e = u.body(cid)
    magazines = magazines + (e and arms_kept.carried(e, order.backline.ammo) or 0)
  end
  return magazines
end

-- Her new fight: the turrets no way led to are asked for again.
local function ask_ways_again(order, cid)
  for _, rec in ipairs(order.placed or {}) do
    if rec.placer == cid and rec.turret.valid then
      order.no_way[rec.turret.unit_number] = nil
    end
  end
end

function M.refill(order, cid, e, fought)
  order.refill, order.filled, order.no_way = order.refill or {}, order.filled or {}, order.no_way or {}
  if fought then
    ask_ways_again(order, cid)
  end
  local due, part = due_of(order, cid, e, fought)
  order.refill[cid] = nil
  if part < 1 then
    return nil
  end
  local open, no_way = {}, nil
  for _, rec in ipairs(due) do
    open[rec.turret.unit_number] = true
  end
  for _, rec in ipairs(due) do
    local unit = rec.turret.unit_number
    local magazines = math.min(part, load.lacks(order, rec, order.backline.each))
    local move, done, why = serve(order, cid, e, rec, magazines)
    if move then
      open[unit] = not done or nil
      order.filled[unit] = done and load.magazines_in(rec.turret) or order.filled[unit]
      order.refill[cid] = open
      return move
    end
    open[unit], order.no_way[unit], no_way = nil, true, why
  end
  if no_way and not M.can_refill(order) then
    return false, no_way
  end
  return nil
end

return M
