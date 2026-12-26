-- The magazines a clearing's backline still takes (factorio-ai docs/combat.md 3.5; P28).
--
-- Why: the lure waits until every turret of the backline holds its magazines, and a backline that is to fire
-- more than it was planned for is loaded with more while its members carry them.
-- What:
-- - stands(order, rec, also): whether the record `rec` of order.placed is a standing backline turret: none is
--   one gone, one to be moved, one left where it stands nearer the nest (counted too with `also` "left"),
--   one inside the nest (with `also` "forward"); of_line(order, rec, also): ... whether it stands or not;
-- - lacks(order, rec, each): the magazines the standing backline turret `rec` of order.placed lacks of `each`
--   (any other record: none);
-- - left(order, each): member -> the magazines she still loads until every backline turret of hers holds
--   `each`: those not placed yet, and what the placed ones lack;
-- - due(order): ... those she loads now: before the fight what the backline was planned with, in it what its
--   turrets were raised to (nest_backline_rearm.load_up), none else;
-- - held(bodies, kind): the magazines of `kind` the companions' `bodies` carry together;
-- - magazines_in(turret): the magazines in it, of whatever kind;
-- - most_kind(order, bodies): whether the line of `order` takes another kind of magazines (backline.ammo)
--   from now on, the one its members `bodies` hold most of: turrets set for a kind of which too few are left
--   to fill them stand empty beside hundreds of another; keep_kind(order, bodies): so once none is left;
-- - now(order, turret, planned): the gun turrets `turret` beside the members' guns now, {count, rounds (what
--   they hold), empty (whether one of them holds none), inside, inside_rounds (of those the ones inside the
--   nest, which nobody loads)}; none while no turret of the line stands: those inside the nest are no refuge,
--   the line is set anew (nest_backline_longer); before the fight `planned` ones, each loaded as planned.
local arms_kept = require("commands.arms_kept")
local tools = require("commands.combat_tools")

local M = {}

-- Whether the placed record `rec` of `order` is one of a backline turret; `also`, a field of a record's or
-- a spot's: one the caller counts beside them.
function M.of_line(order, rec, also)
  local spot = rec.spot and order.backline and order.backline.spots[rec.spot] -- (none: one adopted)
  local forward = spot ~= nil and spot.forward == true
  return not rec.move
    and (not rec.left or also == "left")
    and (not forward or also == "forward")
end

function M.stands(order, rec, also)
  return rec.turret.valid and M.of_line(order, rec, also)
end

function M.magazines_in(turret)
  return (arms_kept.loaded(turret))
end

function M.lacks(order, rec, each)
  if not M.stands(order, rec) then
    return 0
  end
  return math.max(0, each - M.magazines_in(rec.turret))
end

function M.held(bodies, kind)
  local count = 0
  for _, e in ipairs(bodies) do
    count = count + arms_kept.carried(e, kind)
  end
  return count
end

function M.most_kind(order, bodies)
  local line = order.backline
  local kind, most = line.ammo, 0
  for _, magazine in ipairs(arms_kept.FIRED) do
    local count = M.held(bodies, magazine)
    if count >= most and count > 0 then
      kind, most = magazine, count
    end
  end
  if kind == line.ammo or most <= M.held(bodies, line.ammo) then
    return false
  end
  local text = "[ai-companion] backline: its turrets take %s now, too few %s are held to fill them"
  log(string.format(text, kind, line.ammo))
  line.ammo = kind
  return true
end

function M.keep_kind(order, bodies)
  if order.backline and M.held(bodies, order.backline.ammo) == 0 then
    M.most_kind(order, bodies)
  end
end

function M.left(order, each)
  local magazines, placed = {}, {}
  local function add(cid, count)
    magazines[cid] = (magazines[cid] or 0) + count
  end
  for _, rec in ipairs(order.placed or {}) do
    placed[rec.spot or 0] = true
    add(rec.placer, M.lacks(order, rec, each))
  end
  for i, spot in ipairs(order.backline.spots) do
    if not (placed[i] or spot.forward or spot.dropped) then
      add(spot.placer, each)
    end
  end
  return magazines
end

function M.due(order)
  if order.phase == "fight" then
    return order.loads and M.left(order, order.loads.each) or {}
  end
  return order.backline and M.left(order, order.backline.each) or {}
end

function M.now(order, turret, planned)
  local backline = order.backline
  if order.phase ~= "fight" then
    local rounds = planned * backline.each * turret.magazine
    return { count = planned, rounds = rounds, inside = 0, inside_rounds = 0 }
  end
  local now = { count = 0, rounds = 0, inside = 0, inside_rounds = 0 }
  for _, rec in ipairs(order.placed or {}) do
    -- (the ones inside the nest too: they fire on its units as the others do; an empty one nobody loads)
    local in_line = M.stands(order, rec)
    if in_line or (M.stands(order, rec, "forward") and tools.armed(rec.turret)) then
      local rounds = M.magazines_in(rec.turret) * turret.magazine
      now.count, now.rounds, now.empty = now.count + 1, now.rounds + rounds, now.empty or rounds == 0
      if not in_line then
        now.inside, now.inside_rounds = now.inside + 1, now.inside_rounds + rounds
      end
    end
  end
  if now.count == now.inside then
    return { count = 0, rounds = 0, inside = 0, inside_rounds = 0 }
  end
  return now
end

return M
