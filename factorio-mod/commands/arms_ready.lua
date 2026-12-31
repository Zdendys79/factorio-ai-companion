-- Her magazines full before she leaves the base (factorio-ai docs/combat.md 3.7; P28: the
-- companions are the predators, armed before every errand).
--
-- Why: a top-up only under half her keep let her leave the base with few magazines, and a group
-- she would have killed with a full keep chased her to death. The base is where her magazines are
-- made; out on her way she only crafts what her iron makes.
-- What:
-- - short(c, share): the magazines she lacks of `share` (nil: all) of her keep
--   (arms_keep.magazines of MAGAZINE_KEEP; of her gun's
--   alone while the base has no whole turret group: the rest is made after that one, first_group),
--   of what she carries (arms_kept.carried);
-- - at_base(e, place): whether `place` (nil: where she stands) is at the base proper (base_map.ours_at
--   within her watch: a clearing's backline turrets are no base, nor is a chest the scout left);
-- - top_up_share(c): under which share of her keep her magazines are topped up -- 1 at the base
--   (any of it full), else LOW_SHARE (on her way she crafts below half);
-- - waits(cid, c, errand): whether an errand that leaves the base (charting) waits
--   for her keep: at the base, short of it, its top-up not held off (a top-up that can get
--   none -- upkeep_carry's backoff, or its shortage -- never holds an errand) and the wait within
--   BOUND_TICKS of its start (B2: past it a [HOLD FAULT] once, and she goes with what she has); logged once a
--   wait; a defence of the base is never held (it goes with what she has, crafting on the way).
--   Her wait is the bounded hold "arms:<cid>" (commands/bounded_hold.lua), one wait across asks at
--   most KEEP_TICKS apart; an errand asked for later begins its own;
-- - forget(cid): her wait dropped (she is removed).
local threat = require("commands.combat_threat")
local arms_keep = require("commands.arms_keep")
local arms_kept = require("commands.arms_kept")
local base_map = require("commands.base_map")
local bounded_hold = require("commands.bounded_hold")

local M = {}

M.LOW_SHARE = 0.5 -- (out of the base: below half her keep she crafts)
-- a wait's bound: two first retry waits of her top-up (upkeep_part.RULE), time for
-- a fetch and the crafts of a whole keep (20 magazines x 1 s)
M.BOUND_TICKS = 7200
-- the longest pause between two asks of one wait: the first retry wait of her top-up, whose own task runs
-- while the errand asks nothing
M.KEEP_TICKS = 3600

function M.short(c, share)
  local keep = arms_kept.rest_had(c.entity) and arms_kept.first_load(c, arms_kept.AMMO)
    or arms_keep.magazines(c, arms_keep.MAGAZINE_KEEP)
  return math.max(0, math.ceil((share or 1) * keep) - arms_kept.carried(c.entity, arms_kept.AMMO))
end

function M.at_base(e, place)
  return base_map.ours_at(e.surface, place or e.position, threat.WATCH)
end

function M.top_up_share(c)
  return M.at_base(c.entity) and 1 or M.LOW_SHARE
end

-- Whether her magazines' top-up is held off now or found too little at hand at its last look
-- (upkeep_carry's book: it could get none).
local function held_off(cid, c)
  local carry = storage.upkeep and storage.upkeep.carry
  local short = carry and carry.short and carry.short[cid]
  if short and short[arms_kept.AMMO] then
    return true
  end
  local off = carry and carry.backoff and carry.backoff[cid]
  return arms_kept.held_off(c, off or {}, arms_kept.AMMO)
end

local function key_of(cid)
  return "arms:" .. cid
end

function M.forget(cid)
  bounded_hold.clear(key_of(cid))
end

function M.waits(cid, c, errand)
  local key = key_of(cid)
  local short = M.short(c)
  if short == 0 or held_off(cid, c) or not M.at_base(c.entity) then
    bounded_hold.clear(key)
    return false
  end
  if not bounded_hold.since(key) then
    local text = "[ai-companion] [WHY] arms: #%d waits at the base for %d magazines before %s"
    log(string.format(text, cid, short, errand))
  end
  local what = string.format("#%d waited for %d magazines before %s", cid, short, errand)
  return bounded_hold.wait(key, {
    state = "arms",
    why = "magazines before " .. errand,
    bound = M.BOUND_TICKS,
    keep = M.KEEP_TICKS,
    keep_past = true, -- (let go past it, she is not held again on her way out of the base)
    fault = { what = what, after = "she goes with what she has" },
  }) == "held"
end

return M
