-- The gather queue's last resort (queues_gather.lua): her character entity destroyed and
-- a fresh one made in its place, all she carries kept -- a body whose selection or mining
-- is stuck, or which no route leaves.
local u = require("commands.init")
local core = require("commands.queues_core")
local carry = require("commands.inventory_carry")

local M = {}

-- SELECT-FAIL ENTITY RESPAWN (2026-07-11, Phase 3 of the mode-a-select-fail
-- investigation -- see memory/mode_a_select_fail_investigation_2026_07_11.md,
-- "Phase 2" section, for the full live-tested chain of evidence this is built on).
-- Phase 2 disambiguated (destroy-old-entity + respawn-same-id) that the "selected
-- never sticks" failure is NOT caused by any mod tick handler, queue type, or
-- companion id/registration state -- identical code/id/storage record worked
-- perfectly the instant the underlying entity was replaced. There is therefore no
-- "handler clobbering .selected" for THIS fix to stop -- the targeted recovery is
-- to destroy the entity currently exhibiting the failure and respawn a fresh one
-- under the same companion id, preserving position/inventory/name/color.
--
-- STREAK THRESHOLD REVISED SAME DAY, based on live regression evidence this fix's
-- OWN first test run produced (see scripts run 2026-07-11 late night, Phase 3):
-- an initial version required SELECT_FAIL_RESPAWN_STREAK=3 DIFFERENT candidate
-- tiles to fail in a row before respawning, on the (Phase 2-derived) theory that
-- one broken entity fails many different tiles identically. Live testing
-- immediately falsified the THRESHOLD choice (not the mechanism): a real
-- gather("stone",5) lockout reproduced (25/25 "mine" samples selm=false, entire
-- reachable stone field blacklisted, gathered=0) on a companion whose entity was
-- only ~1 real minute old (freshly spawned that same test run, and it had JUST
-- gathered coal perfectly moments before) -- directly contradicting Phase 2's
-- "long-lived entity" framing as the ONLY trigger. Worse, the streak=3 threshold
-- never even fired here: this map's reachable stone was apparently confined to
-- one patch neighborhood, so find_reachable_resource exhausted to "done" (no
-- candidates left) after just ONE blacklist episode -- never reaching a 2nd or
-- 3rd distinct failing tile to accumulate the streak. Across all 6 regression
-- trials run that night (2 each of coal/stone/iron-ore), the failure signature was
-- STRICTLY bimodal -- either 0 select-fail samples the whole attempt, or 100% of
-- samples failing until the SELECT_FAIL_TICKS budget ran out -- never a partial/
-- occasional miss. That bimodal shape means a single full lockout episode is
-- already a reliable signal (not noise), so waiting for repeats before recovering
-- only lets small reachable fields get wiped out first. Lowered to 1: respawn
-- immediately after the FIRST time SELECT_FAIL_TICKS's own retry budget is
-- exhausted for any one candidate. This is still an honest MITIGATION for the
-- observed symptom, not a fix for the underlying engine mystery (WHY selection
-- becomes unassignable, and why it is not strictly tied to entity age as Phase 2
-- believed, is still not understood -- see this file's own live-test log for the
-- falsifying data point).
M.STREAK = 1 -- (SELECT_FAIL_RESPAWN_STREAK)

function M.respawn(cid, c)
  local old = c.entity
  local pos, surf, force = old.position, old.surface, old.force
  -- (everything she carries is held aside: the old body's inventories end with it)
  local held = carry.hold(old, cid)
  if c.label and c.label.valid then
    c.label.destroy()
  end
  old.destroy()
  local new_pos = surf.find_non_colliding_position("character", pos, 5, 0.5) or pos
  local e = surf.create_entity { name = "character", position = new_pos, force = force }
  if not e then
    local spilled = carry.spill_hold(held, surf, pos)
    u.log_error(
      string.format(
        "respawn_companion_entity: failed to create a replacement character for companion "
          .. "%d at (%.1f,%.1f) -- companion is now WITHOUT AN ENTITY, will read as dead; her %d "
          .. "carried stack(s) were spilled at (%.1f,%.1f)",
        cid,
        new_pos.x,
        new_pos.y,
        spilled,
        pos.x,
        pos.y
      ),
      "gather_queue"
    )
    return false
  end
  e.color = c.color
  carry.release(held, e, cid)
  c.entity = e
  c.label = u.render_label(e, c.name, c.color)
  u.log_error(
    string.format(
      "respawn_companion_entity: companion %d's character entity replaced at (%.1f,%.1f) "
        .. "after %d consecutive select-fail blacklist events with no successful mine in between "
        .. "(Phase 2 mode-a-select-fail mitigation)",
      cid,
      new_pos.x,
      new_pos.y,
      M.STREAK
    ),
    "gather_queue"
  )
  game.print(
    "[" .. (c.name or ("#" .. cid)) .. " respawned -- entity was stuck (selection " .. "bug), continuing]",
    u.print_color(u.COLORS.system)
  )
  return true
end
-- Registers the function above with queues_core.lua's own indirection (2026-07-19
-- size-refactor split) so process_queue (now in that separate file) can still reach it --
-- see queues_core.lua's own comment on register_respawn_fn for the full "why".
core.register_respawn_fn(M.respawn)

return M
