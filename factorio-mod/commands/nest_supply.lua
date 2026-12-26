-- Magazines from the member of a clearing's order who holds them to one who has none left (factorio-ai
-- docs/combat.md 3.5; P28: the companions attack as one group, and what ends an attack is spent rounds or
-- health) -- for commands/nest_fight.lua, which leads both to the order's home.
--
-- Why: one member's rounds ran out while another still held hundreds, and the whole attack was lost for want
-- of rounds. The game lets no player put an item into another's hands: a gun turret takes any player's
-- magazines and gives them to any.
-- What:
-- - supplied(order, cid, home): whether member `cid` has no round left and another one's magazines are meant
--   for her: laid ready (order.handed), or to be brought by the one who holds the most (giver); while it
--   holds the others wait for her (nest_together.waits_for);
-- - held(order): the magazines its members hold together, each of the kind she would give;
-- - give(order, cid, e, home): the move of the giver `cid`, her body `e` at the order's `home`: an even
--   part of her magazines -- the line's kind while she holds enough of it, else her own gun's -- put into a
--   gun turret there: one of the line within reach of the home, magazines of another kind taken out of it
--   first, for it holds one kind, else one she sets down; false and why when that fails; nil: she has nobody
--   to supply, or is not there;
-- - lay(order, cid, e, home, due): the same for `due.count` magazines of hers, of the kind `due.ammo` (nil:
--   as give's), for the member `due.cid`; can_lay(order, cid, home): whether member `cid` has a turret for
--   it: one of the line in her reach at the `home`, or one she carries;
--   ready_for(order, cid): the magazines laid ready for member `cid` ({turret, count, ammo}), or nil;
-- - take(order, cid, e, home): the move of her who has none, at the `home`: they are taken out of that
--   turret, one left in it (its last may be half used); nil: none lie ready yet, or she is not there;
-- - makes_room(e, turret, ammo): whether `turret` takes `ammo` now, magazines of another kind in it taken
--   into the bag of `e`: it holds one kind at a time.
-- order.handed = {[cid] = {turret, count, ammo}}.
local u = require("commands.init")
local arms = require("commands.combat_arms")
local arms_kept = require("commands.arms_kept")
local command_args = require("commands.command_args")
local backline_rule = require("commands.nest_backline")
local load = require("commands.nest_backline_load")
local machine_empty = require("commands.machine_empty")
local nearest = require("commands.nearest")
local spots = require("commands.nest_turret_spots")
local turret_place = require("commands.turret_place")

local M = {}

M.FEWEST = 2 -- magazines each gets: one of them stays in the turret
local NO_GROUND = "no free ground for a turret"

-- The kind of magazine the giver `e` puts through a turret of `order`: its backline's while she holds enough
-- of it for one, else that of her own `kit`.
local function kind_of(order, e, kit)
  local line = order.backline and order.backline.ammo
  return line and arms_kept.carried(e, line) >= 2 * M.FEWEST and line or kit.ammo
end

local function is_out(cid)
  local e = u.body(cid)
  return e ~= nil and arms.is_spent(e)
end

-- The gun turret of the line of `order` nearest to `home` that whoever stands there reaches, or nil.
local function turret_at(order, e, home)
  local standing = {}
  for _, rec in ipairs(order.placed or {}) do
    standing[#standing + 1] = load.stands(order, rec) and rec.turret or nil
  end
  return nearest.closest_in(standing, home, function(turret)
    return u.distance(turret.position, home) <= command_args.reach(e) - 0.5
  end)
end

-- The magazines the armed `e` has to give (kind_of); 0 with no round left.
local function count_of(order, e)
  local kit = arms.armed(e)
  return kit and arms_kept.carried(e, kind_of(order, e, kit)) or 0
end

function M.held(order)
  local magazines = 0
  for cid in pairs(order.members) do
    local e = u.body(cid)
    magazines = magazines + (e and count_of(order, e) or 0)
  end
  return magazines
end

-- The member of `order` who holds the most magazines to give (of equals the lowest number), how many, and how
-- many members have no round left.
local function richest(order)
  local best, most, out = nil, 0, 0
  for cid in pairs(order.members) do
    local e = u.body(cid)
    local count = e and count_of(order, e) or 0
    if count > most or (best and count == most and cid < best) then
      best, most = cid, count
    end
    out = out + (is_out(cid) and 1 or 0)
  end
  return best, most, out
end

function M.can_lay(order, cid, home)
  local e = u.body(cid)
  return turret_at(order, e, home) ~= nil or backline_rule.free_turrets({ cid = cid, e = e }) > 0
end

-- The member who supplies those of `order` with no round left, and how many magazines each of them gets: the
-- richest, an even part staying hers; nil where hers make less than FEWEST each, or she has no turret to put
-- them into at the order's `home`.
local function giver(order, home)
  local best, most, out = richest(order)
  local part = math.floor(most / (out + 1))
  if part < M.FEWEST then
    return nil
  end
  return M.can_lay(order, best, home) and best or nil, part
end

function M.ready_for(order, cid)
  local handed = order.handed and order.handed[cid]
  return handed and handed.turret.valid and handed or nil
end

function M.supplied(order, cid, home)
  return is_out(cid) and (M.ready_for(order, cid) or giver(order, home)) ~= nil
end

-- The member `cid` is to supply now, with how many magazines, or nil.
local function asker(order, cid, home)
  for other in pairs(order.members) do
    if other ~= cid and is_out(other) and not M.ready_for(order, other) then
      local supplier, part = giver(order, home)
      return supplier == cid and other or nil, part
    end
  end
  return nil
end

-- A gun turret of hers set down empty near the `home`, booked as the order's; nil and why.
local function set_down(order, cid, e, home, ammo)
  local around = spots.around(e.position, home, command_args.reach(e) - 0.5)
  local spot = spots.first_of(around, 1, {}, function(at)
    return u.distance(at, home) >= spots.SPOT_GAP and spots.state(e.surface, e.force, at) == "free"
  end)[1]
  if not spot then
    return nil, NO_GROUND
  end
  local turret, why = turret_place.place(e, spot, ammo, 0)
  if turret then
    order.placed = order.placed or {}
    order.placed[#order.placed + 1] = { turret = turret, placer = cid }
  end
  return turret, why
end

-- Her walk into her reach of `turret`, or nil: she reaches it.
local function walk_to(e, turret)
  local reach = command_args.reach(e) - 0.5
  if u.distance(e.position, turret.position) <= reach then
    return nil
  end
  return { walk = u.toward(turret.position, e.position, reach - u.ARRIVE) }
end

function M.makes_room(e, turret, ammo)
  local count, kind = arms_kept.loaded(turret)
  if count == 0 or kind == ammo then
    return true
  end
  local inside = turret.get_inventory(defines.inventory.turret_ammo)
  return machine_empty.move({ entity = e }, inside, turret, kind, count) == count
end

-- The gun turret at the `home` the giver puts magazines of the kind `ammo` through (module header: give); nil
-- and why.
local function through(order, cid, e, home, ammo)
  local turret = turret_at(order, e, home)
  if turret and (walk_to(e, turret) or M.makes_room(e, turret, ammo)) then
    return turret
  end
  return set_down(order, cid, e, home, ammo)
end

-- Whether her body `e` is at the `home`: a turret there is in her reach, or a step off it.
local function is_at(e, home)
  return u.distance(e.position, home) <= command_args.reach(e)
end

function M.give(order, cid, e, home)
  local other, part = asker(order, cid, home)
  if not other then
    return nil
  end
  return M.lay(order, cid, e, home, { cid = other, count = part })
end

function M.lay(order, cid, e, home, due)
  if not is_at(e, home) then
    return nil
  end
  local other, part = due.cid, due.count
  local ammo = due.ammo or kind_of(order, e, arms.armed(e))
  local turret, why = through(order, cid, e, home, ammo)
  if not turret then
    local text = "unarmed: #%d lacks rounds, #%d sets no turret for hers: %s"
    return false, string.format(text, other, cid, why)
  end
  local walk = walk_to(e, turret)
  if walk then
    return walk
  end
  turret_place.fill(e, turret, ammo, part)
  local count = math.min(part, turret.get_item_count(ammo) - 1)
  if count < 1 then
    return false, string.format("unarmed: #%d lacks rounds, the turret takes none of #%d's", other, cid)
  end
  order.handed = order.handed or {}
  order.handed[other] = { turret = turret, count = count, ammo = ammo }
  local p = turret.position
  local text = "[ai-companion] clearing: #%d put %d %s for #%d into the turret at (%.0f,%.0f)"
  log(string.format(text, cid, count, ammo, other, p.x, p.y))
  return { stand = true }
end

function M.take(order, cid, e, home)
  local handed = M.ready_for(order, cid)
  if not handed or not is_at(e, home) then
    return nil
  end
  local walk = walk_to(e, handed.turret)
  if walk then
    return walk
  end
  order.handed[cid] = nil
  local inside = handed.turret.get_inventory(defines.inventory.turret_ammo)
  local count = math.min(handed.count, inside.get_item_count(handed.ammo) - 1)
  local got = count > 0 and machine_empty.move({ entity = e }, inside, handed.turret, handed.ammo, count) or 0
  log(string.format("[ai-companion] clearing: #%d took %d %s out of that turret", cid, got, handed.ammo))
  return { stand = true }
end

return M
