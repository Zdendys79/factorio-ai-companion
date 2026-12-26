-- How a clearing's order ends, goes on planned anew, waits or pauses (factorio-ai docs/combat.md 3.5; P28) --
-- for commands/nest_clear.lua, which keeps the open order and finds out when.
--
-- Why: every end lets the members go, books the turrets left and tells the controller why; an attack planned
-- anew is let go in the same way and ordered again from where its members stand. One the base's defence takes
-- them from is no end: ended, it was asked for a whole new kit and the nest it had half won lived on.
-- What:
-- - finish(order, outcome, why, need): the order's end ("done" or "interrupted"), booked for the controller
--   (storage.nest_cleared; `need`: step_cause.need), its members called home -- but by the controller's stop
--   ("stopped") and the base's defence;
-- - done_without(order): the end of one whose nest is dead and whose members do not come to their turrets;
-- - anew(order, cause): planned anew at once for a fault of ours, or ended;
-- - stands_still(order): nothing was gained in a whole stretch (clear_progress.idle), told as a fault
--   of ours with what each member did and what they wait for -- never its end, that is spent rounds or
--   health:
--   with every turret of its backline armed the fight begins; else it is planned anew from where its members
--   stand, from another gather point where they did not come together at this one or it stood still before
--   with nothing fallen since; it ends only for what the judge then says keeps it from going on;
-- - short_of(order, why, need): more stands at its nest than it reckoned, and it is not won with what its
--   members carry: it goes on judged anew, waits for what it lacks (commands/nest_waits.lua) or ends;
-- - pause(order, why): its members let go and called home for the defence of the base, the order kept
--   (storage.nest_paused); paused(): that one, or nil;
-- - resume(short, lacks): asked at every look: with no order open the paused order goes on at the same
--   target once its cause is over and every member is safe and armed -- judged by the bare fight, what fell
--   kept. Lacking anything for that, it needs its whole kit: one of whose nest something fell stays paused
--   till all hold it (order.kit: what they lack of it now), its members at the base, where they build
--   meanwhile; one whose nest stands whole ends: nothing is lost, and the controller orders it again with its
--   kit in hand; so does one that only a research wins: the controller asks for that at its end. `short`,
--   `lacks`: why the defence of the base is not won now and what it lacks (step_cause.need; nil: nothing),
--   told as the order's own (order.paused, order.lacks): it goes on once nothing is lacking any more, and
--   ends where nobody makes that kit;
-- - stop(): the open order (never the defence) or the paused one ended by the controller.
local u = require("commands.init")
local clear_progress = require("commands.clear_progress")
local approach = require("commands.nest_approach")
local combat_log = require("commands.combat_log")
local faults = require("commands.faults")
local giving = require("commands.nest_order")
local place = require("commands.nest_backline_place")
local recall = require("commands.home_recall")
local roam_book = require("commands.roam_book")
local stages = require("commands.nest_stage")
local strengths = require("commands.nest_strength")
local waits = require("commands.nest_waits")

local M = {}
local orders = giving.orders

-- The members let go of `order`, its turrets left standing booked.
local function release(order)
  if order.camp then
    roam_book.fight(order.si, order.camp, false)
  end
  place.check(order)
  place.book(order)
  for cid in pairs(order.members) do
    orders()[cid] = nil
  end
end

-- The end of the released `order` booked (nest_cleared's `outcome`, `why`, `need`), its members called home
-- -- neither for the base's defence: it is no order of the controller's, and is judged on at the next look.
local function book_end(order, outcome, why, need)
  if not order.defends then
    storage.nest_cleared = { outcome = outcome, why = why, need = need, x = order.x, y = order.y,
      tick = game.tick, killed = (order.killed or 0) + (order.earlier or 0) }
  end
  local about = string.format("nest=(%.0f,%.0f)", order.x, order.y)
  for cid in pairs(order.members) do
    -- (a stop is the controller's own decision)
    if outcome ~= "done" and why ~= "stopped" and not order.defends then
      recall.book(cid, string.format("her clearing at (%.0f,%.0f) %s: %s", order.x, order.y, outcome, why))
    end
    local e = u.body(cid)
    if e then
      combat_log.change(cid, e, "clear-" .. outcome, about, why)
    end
  end
end

function M.finish(order, ...)
  release(order)
  book_end(order, ...)
end

-- The attack on the target of the released `order` ordered from where its members stand (nest_order's reply),
-- what it did so far kept; planned anew once more only after something fell. After a wait for its kit or a
-- pause it begins anew: something was gained, and they were at the base (clear_progress.away).
local function order_again(order)
  local ok, why, need = (order.camp and giving.order_camp or giving.order)(order.x, order.y, order)
  if ok then
    local _, fresh = next(orders())
    local anew = order.short ~= nil or order.paused ~= nil
    fresh.again, fresh.earlier = not anew or nil, (order.earlier or 0) + (order.killed or 0)
    fresh.first, fresh.told = not anew and (order.first or order.started) or nil, order.told
  end
  return ok, why, need
end

-- Whether the refusal `why` is none: the judge goes on at the next order (nest_approach, nest_arc_search).
local function is_judged_on(why)
  return why:find("^gather: another point") ~= nil or why:find("carried on)", 1, true) ~= nil
end

-- Whether the released `order`, judged anew for its whole kit, goes on or waits for what that takes (`why`,
-- `need`: what it is judged anew for); else the refusal and what its members lack for it.
local function goes_on_whole(order, why, need)
  order.whole = true
  local ok, refused, lacking = order_again(order)
  local was_waiting = order.short ~= nil
  local due, told = lacking or need, why
  if was_waiting then
    due, told = lacking, refused -- (what it waited for before is there)
  end
  if ok or ((lacking or is_judged_on(refused)) and waits.starts(order, told, due)) then
    return true
  end
  return false, refused, due
end

-- More stands at the nest of `order` than it reckoned (`why`; `need`: what its members lack for it): judged
-- anew, it goes on, waits for what that takes (module header), or ends -- a camp's and the base's defence,
-- and one judged anew before with nothing fallen since, at once.
function M.short_of(order, why, need)
  if not need or order.camp or order.again then
    return M.finish(order, "interrupted", why, need)
  end
  release(order)
  local was_waiting = order.short ~= nil
  local goes, refused, lacking = goes_on_whole(order, why, need)
  if goes then
    return nil
  end
  -- (`why` names what its next order takes; what kept it from going on from here is told beside it)
  local text = "[ai-companion] clearing: tick=%d the attack on (%.0f,%.0f) does not go on from where its "
    .. "members stand: %s"
  log(string.format(text, game.tick, order.x, order.y, refused))
  book_end(order, "interrupted", was_waiting and refused or why, was_waiting and lacking or need)
end

function M.paused()
  return storage.nest_paused
end

-- The paused order goes on or is over: its call home ends.
local function unpause()
  local order = storage.nest_paused
  for cid in pairs(order.members) do
    recall.clear(cid, "recall")
  end
  order.paused, order.lacks, order.kit, storage.nest_paused = nil, nil, nil, nil
end

function M.pause(order, why)
  if not order.camp then
    order.left = stages.left(order)
    order.killed = #order.parts - order.left
  end
  release(order)
  order.paused, order.phase = why, "gather"
  storage.nest_paused = order
  for cid in pairs(order.members) do
    recall.book(cid, string.format("her attack on (%.0f,%.0f) pauses: %s", order.x, order.y, why))
  end
  local text = "[ai-companion] clearing: tick=%d the attack on (%.0f,%.0f) pauses, %d left: %s"
  log(string.format(text, game.tick, order.x, order.y, order.left, why))
end

-- Whether nothing stands any more of what `order` attacks: it fell while the order paused.
local function is_gone(order)
  if order.camp then
    return roam_book.cleared(game.surfaces[order.si], order.camp)
  end
  return stages.left(order) == 0
end

-- Whether the refusal `why` is for units round a member (nest_gather.busy, until its bound) or for one with
-- no round in her gun, which her own keep fills (arms_keep): asked again.
local function is_unready(why)
  return why:find("^busy: ") ~= nil or why:find("^unarmed: ") ~= nil
end

-- Whether anything of what `order` attacks fell by it.
local function is_begun(order)
  return (order.killed or 0) + (order.earlier or 0) > 0
end

-- The paused `order` ordered from where its members stand; why it can never go on so and what they lack, or
-- nil: it is given, or asked again at the next look, once its kit is in their hands.
local function goes_on(order)
  if order.kit then
    if waits.is_asked(order) then
      return nil
    end
    return order.paused .. waits.UNMADE, order.kit
  end
  local ok, why, need = order_again(order)
  if not ok and need and not order.camp then -- (what the bare fight lacks is made as a whole kit)
    order.whole = true
    ok, why, need = order_again(order)
  end
  if ok then
    return unpause()
  end
  local by_kit = need and need.item and not order.camp and is_begun(order)
  if by_kit or is_judged_on(why) or is_unready(why) then
    order.paused, order.kit = why, need
    return nil
  end
  return why, need
end

function M.resume(short, lacks)
  local order = M.paused()
  if not order then
    return
  end
  order.kit = order.kit and waits.still_short(order.kit)
  order.paused, order.lacks = short or order.paused, lacks or order.kit
  if next(orders()) or clear_progress.base_hit(order) then
    return
  end
  local outcome, why, need = "interrupted", nil, nil
  if is_gone(order) then
    outcome, why = "done", "it fell while the attack paused"
  elseif not lacks then
    why, need = goes_on(order)
  elseif not waits.is_asked(order) then
    why, need = short .. waits.UNMADE, lacks
  end
  if why then
    unpause()
    book_end(order, outcome, why, need)
  end
end

function M.stop()
  local _, order = next(orders())
  if order and not order.defends then
    M.finish(order, "interrupted", "stopped")
  elseif M.paused() then
    local paused = M.paused()
    unpause()
    book_end(paused, "interrupted", "stopped")
  end
end

-- The end of `order`, every structure of its nest killed, whose members gain nothing on the way to the
-- turrets they set: those left behind are told, and booked for their pick-up (release).
function M.done_without(order)
  local at = {}
  for _, rec in ipairs(order.placed or {}) do
    if rec.turret.valid then
      at[#at + 1] = string.format("(%.0f,%.0f)", rec.turret.position.x, rec.turret.position.y)
    end
  end
  local left = "its turrets not picked up, booked for later: " .. table.concat(at, " ")
  faults.hold_fault(string.format("the nest at (%.0f,%.0f) is dead, %s -- %s", order.x, order.y, left,
    clear_progress.told(order)), "clearing")
  M.finish(order, "done", "every structure killed")
end

-- Whether the judge refused an attack for want of rounds: their `need`, or a member with none at all, whose
-- refusal `why` names no need.
local function wants_rounds(why, need)
  return need ~= nil and need.kind == "ammo" or why:find("^unarmed: ") ~= nil
end

-- The attack of the released `order` planned anew at once from where its members stand, or ended where no new
-- plan is had: `text`, what went wrong with it, and the judge's cause.
local function go_on_or_end(order, text)
  local ok, why, need = order_again(order)
  local dry = not ok and wants_rounds(why, need)
  if dry then -- (the need is the next order's whole kit, asked before this fight is booked as spent)
    order.whole = true
    ok, why, need = order_again(order)
  end
  if not ok then
    local lost = dry and strengths.note(order, true) or ""
    local head = lost ~= "" and lost .. "unarmed" or "idle"
    return book_end(order, "interrupted", string.format("%s: %s; judged anew: %s", head, text, why), need)
  end
end

-- The attack of `order` planned anew at once (module header), `cause` what went wrong with it: a fault of
-- ours, told with what each member did; ended where it was planned anew already and nothing fell since, or no
-- new plan is had.
function M.anew(order, cause)
  local text = string.format("%s: %s", cause, clear_progress.told(order))
  faults.hold_fault(string.format("the attack on (%.0f,%.0f): %s -- %s", order.x, order.y, text,
    order.again and "planned anew before with nothing fallen since: ended" or "planned anew"), "clearing")
  release(order)
  if order.again or order.defends then
    return book_end(order, "interrupted", "idle: " .. text)
  end
  return go_on_or_end(order, text)
end

function M.stands_still(order)
  local text = string.format("nothing gained for %d ticks: %s", clear_progress.IDLE_TICKS,
    clear_progress.told(order))
  local armed = order.phase == "backline" and not place.unready(order)
  faults.hold_fault(string.format("the attack on (%.0f,%.0f): %s -- %s", order.x, order.y, text,
    armed and "the fight begins" or "planned anew"), "clearing")
  if armed then
    return strengths.begin(order)
  end
  release(order)
  if order.defends then
    return book_end(order, "interrupted", "idle: " .. text) -- (the defence is judged again at the next look)
  elseif order.phase == "gather" or order.again then
    approach.unreached(order, u.body((next(order.members))), clear_progress.waits_for(order) or text)
  end
  return go_on_or_end(order, text)
end

return M
