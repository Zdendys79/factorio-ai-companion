-- Her magazines full before she leaves the base (factorio-ai docs/combat.md 3.7; P28: the
-- companions are the predators, armed before every errand).
--
-- Why: a top-up only under half her keep let her leave the base with few magazines, and a group
-- she would have killed with a full keep chased her to death. The base is where her magazines are
-- made; out on her way she only crafts what her iron makes.
-- What:
-- - MAGAZINE: the ammo she keeps (her pistol's and the submachine gun's);
-- - short(c): the magazines she lacks of her keep (arms_keep.magazines of MAGAZINE_KEEP), counted
--   in her main inventory and her ammo slots;
-- - at_base(e): whether she stands at the base proper -- a building of ours within her watch
--   that is no turret, wall or gate (a clearing's backline turrets are no base);
-- - top_up_share(c): under which share of her keep her magazines are topped up -- 1 at the base
--   (any of it full), else LOW_SHARE (on her way she crafts below half);
-- - waits(cid, c, errand): whether an errand that leaves the base (charting, a clearing's walk)
--   waits for her keep: at the base, short of it, its top-up not held off (a top-up that can get
--   none -- upkeep_carry's backoff -- never holds an errand) and the wait within BOUND_TICKS of
--   its start (B2: past it a [HOLD FAULT] once, and she goes with what she has); logged once a
--   wait; a defence of the base is never held (it goes with what she has, crafting on the way);
-- - holds(): the waits now, as the companions' watch reports holds ({["arms:<cid>"] = {state,
--   why, until}}: Python's hold registry, src/rl/combat_holds.py).
-- storage.arms_ready_wait[cid] = {since, errand, told, fault}: her wait now.
local threat = require("commands.combat_threat")
local arms_keep = require("commands.arms_keep")

local M = {}

M.MAGAZINE = "firearm-magazine"
M.LOW_SHARE = 0.5 -- (out of the base: below half her keep she crafts)
-- a wait's bound: two retry windows of her top-up (upkeep_carry FAIL_BACKOFF_TICKS 3600), time for
-- a fetch and the crafts of a whole keep (20 magazines x 1 s)
M.BOUND_TICKS = 7200
-- our entities that make no base: she herself, and a clearing's backline (turrets, walls)
local NOT_BASE = { "character", "ammo-turret", "electric-turret", "fluid-turret", "wall", "gate" }

-- The magazines she carries: her main inventory and her ammo slots.
local function carried(e)
  local main = e.get_main_inventory()
  local ammo = e.get_inventory(defines.inventory.character_ammo)
  return (main and main.get_item_count(M.MAGAZINE) or 0) + (ammo and ammo.get_item_count(M.MAGAZINE) or 0)
end

function M.short(c)
  return math.max(0, arms_keep.magazines(c, arms_keep.MAGAZINE_KEEP) - carried(c.entity))
end

function M.at_base(e)
  local near = { force = "player", position = e.position, radius = threat.WATCH }
  local apart = { force = "player", position = e.position, radius = threat.WATCH, type = NOT_BASE }
  return e.surface.count_entities_filtered(near) > e.surface.count_entities_filtered(apart)
end

function M.top_up_share(c)
  return M.at_base(c.entity) and 1 or M.LOW_SHARE
end

-- Whether her magazines' top-up is held off now (upkeep_carry's book: it could get none).
local function held_off(cid)
  local carry = storage.upkeep and storage.upkeep.carry
  local off = carry and carry.backoff and carry.backoff[cid] and carry.backoff[cid][M.MAGAZINE]
  return off ~= nil and game.tick < off.until_tick
end

-- Her wait's record, begun when none is (logged once a wait); past its bound a fault once.
local function wait_of(cid, short, errand)
  storage.arms_ready_wait = storage.arms_ready_wait or {}
  local wait = storage.arms_ready_wait[cid]
  if not wait then
    wait = { since = game.tick, errand = errand }
    storage.arms_ready_wait[cid] = wait
    local text = "[ai-companion] [WHY] arms: #%d waits at the base for %d magazines before %s"
    log(string.format(text, cid, short, errand))
  end
  return wait
end

function M.waits(cid, c, errand)
  local short = M.short(c)
  local waits = short > 0 and not held_off(cid) and M.at_base(c.entity)
  if not waits then
    storage.arms_ready_wait = storage.arms_ready_wait or {}
    storage.arms_ready_wait[cid] = nil
    return false
  end
  local wait = wait_of(cid, short, errand)
  if game.tick - wait.since <= M.BOUND_TICKS then
    return true
  end
  if not wait.fault then
    wait.fault = true
    local text = "[ai-companion] [HOLD FAULT] arms: #%d waited %d ticks for %d magazines before %s, "
      .. "past its bound %d -- she goes with what she has"
    log(string.format(text, cid, game.tick - wait.since, short, errand, M.BOUND_TICKS))
  end
  return false
end

function M.holds()
  local out = {}
  for cid, wait in pairs(storage.arms_ready_wait or {}) do
    if not wait.fault then
      out["arms:" .. cid] = { state = "arms", why = "magazines before " .. wait.errand,
        ["until"] = wait.since + M.BOUND_TICKS }
    end
  end
  return out
end

return M
