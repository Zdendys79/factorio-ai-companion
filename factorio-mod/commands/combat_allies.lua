-- The companions who fight a group together (factorio-ai docs/combat.md 3.4; P28, his words: the
-- helpers are the predators -- neither fights nor flees alone while the other can help in time).
--
-- Why: a group one companion cannot kill above her reserve may fall to two; her flight from units
-- that outrun her cannot succeed, while the other companion, armed and near, would have turned
-- the fight. The reckoning is the engage rule's (combat_engage_rule.killable: the group's rounds
-- at her gun's rate against the damage it does while they fall, nest_units_judge.group_damage),
-- with every helper's rate added.
-- What:
-- - wins(cid, e, group, kit, nums): the companions with whom she kills `group` and the seconds it
--   takes, or nil -- judged alone, nobody called (a guard asks it before she walks to a wave:
--   combat_errand);
-- - together(cid, e, group, kit, nums): whether she and the companions who reach the fight in time
--   kill `group` together (wins), and the seconds it takes -- a helper is another companion of the clearing
--   members' roles (nest_safety.members), armed (her rounds and rate: combat_arms.armed), in this
--   fight with her already or held by no fight, heal or clearing of her own (a call brings her from
--   any other work: combat_errand), whose run to her gun's range of the group's centre ends before
--   she alone falls to her reserve (the group's damage a second against her health above it);
--   together: the helpers' rounds and hers cover the group's, the group's rounds at their rates
--   added, she alone takes its whole damage a second until the last helper arrives -- never more
--   than the fight's in all -- and a share (one of them all) of what is left after, each helper a
--   share of what is left at her own arrival, each staying above her reserve; when they
--   do, each helper is called to the fight (call) and true and the seconds are returned, else false;
-- - call_of(cid): the fight companion `cid` is called to ({id, x, y, spread, deadline, help}: a
--   defend goal of combat_defend.goal), while its caller still fights it and its deadline (its
--   seconds and her run, WALK_SLACK x, set at the first call) has not passed; else nil, the call
--   dropped; release(cid): her call dropped (she reached it with nothing left there).
-- storage.combat_help[cid] = {by, x, y, spread, deadline}
local u = require("commands.init")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local nest_clear = require("commands.nest_clear")
local rest = require("commands.combat_rest")

local M = {}

local function calls()
  storage.combat_help = storage.combat_help or {}
  return storage.combat_help
end

-- Whether member `cid` fights beside `by` now or comes when called: in the fight one of them
-- called the other to (a standing call between the two), else held by nothing of her own --
-- none of her loop's states but her steps aside (out of no rest: combat_rest.under_way) or a walk to the
-- base's defence (a call outranks it: combat_defend.goal) and no nest clearing owning her (its order is
-- the group's: combat_errand).
local function comes(cid, by)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  local mine, theirs = calls()[cid], calls()[by]
  local linked = (mine and mine.by == by) or (theirs and theirs.by == cid)
  if linked and rec and rec.state == "engage" then
    return true
  end
  local free = rec == nil or rec.state == "defend" or rec.state == "aside"
  return free and not rest.under_way(rec) and not nest_clear.owns(cid)
end

-- The seconds member `m` takes to bring her gun's range to `group`'s centre, or nil when she
-- cannot help `cid`: unarmed, held by a fight, a heal or a clearing of her own (comes), or on
-- another surface.
local function arrival(cid, m, e, group)
  if not (m.kit and m.nums) or m.e.surface ~= e.surface or not comes(m.cid, cid) then
    return nil
  end
  local way = math.max(0, u.distance(m.e.position, group) - m.nums.range)
  return way / threat.run_speed(m.e) / 60
end

-- Each helper called to `group`'s fight by `cid` (module header); a standing call of the same
-- caller keeps its deadline.
local function call(cid, helpers, group, seconds)
  for _, h in ipairs(helpers) do
    local kept = calls()[h.m.cid]
    if not (kept and kept.by == cid and game.tick <= kept.deadline) then
      local ticks = math.ceil(threat.WALK_SLACK * (h.arrive + seconds) * 60)
      local deadline = game.tick + ticks
      calls()[h.m.cid] =
        { by = cid, x = group.x, y = group.y, spread = group.spread or 0, deadline = deadline }
    end
  end
end

-- The companions who reach `group`'s fight before she alone falls to her reserve ({m, arrive}),
-- and their rates, rounds and latest arrival added to hers.
local function helpers_of(cid, e, group, kit, nums)
  local alone = safety.spare_health(e) / group.dps
  local helpers, rate, rounds, last = {}, nums.rate, kit.rounds, 0
  for _, m in ipairs(safety.members()) do
    local arrive = m.cid ~= cid and arrival(cid, m, e, group)
    if arrive and arrive < alone then
      helpers[#helpers + 1] = { m = m, arrive = arrive }
      rate, rounds, last = rate + m.nums.rate, rounds + m.kit.rounds, math.max(last, arrive)
    end
  end
  return helpers, rate, rounds, last
end

function M.wins(cid, e, group, kit, nums)
  if not (kit and nums and group.x) or group.immune or (group.dps or 0) <= 0 then
    return nil
  end
  local helpers, rate, rounds, last = helpers_of(cid, e, group, kit, nums)
  if #helpers == 0 or group.rounds > rounds then
    return nil
  end
  local seconds, share = group.rounds / rate, 1 / (#helpers + 1)
  local total = safety.group_damage(group, seconds)
  local alone = math.min(group.dps * last, total)
  if alone + share * (total - alone) >= safety.spare_health(e) then
    return nil
  end
  for _, h in ipairs(helpers) do
    if share * math.max(0, total - group.dps * h.arrive) >= safety.spare_health(h.m.e) then
      return nil
    end
  end
  return helpers, seconds
end

function M.together(cid, e, group, kit, nums)
  local helpers, seconds = M.wins(cid, e, group, kit, nums)
  if not helpers then
    return false
  end
  call(cid, helpers, group, seconds)
  return true, seconds
end

function M.release(cid)
  calls()[cid] = nil
end

function M.call_of(cid)
  local help = calls()[cid]
  local by = help and storage.combat_loop and storage.combat_loop[help.by]
  if help and by and by.state == "engage" and game.tick <= help.deadline then
    return { id = "help:" .. help.by, x = help.x, y = help.y, spread = help.spread, deadline = help.deadline,
      help = true }
  end
  calls()[cid] = nil
  return nil
end

return M
