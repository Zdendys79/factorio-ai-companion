-- What a companion holds of an item that is free to use (factorio-ai docs/game_principles.md P8,
-- P25): the one count of it.
--
-- Why: a count in her inventory is not hers to spend -- other tasks reserved a part of it, the
-- controller holds a part for the builds to come, her own arms stay hers. Every step and every part
-- of her upkeep asks here, so none takes what another left alone.
-- What:
-- - balance(cid, item, count, opts): `count` of `item` less what others have a right to: (the balance,
--   what of it other tasks hold reserved). Below 0 while the holds want more than she has;
-- - free(cid, c, item, opts): the balance of what her main inventory holds, less her own arms
--   (arms_kept.givable);
-- - of_step(t, item, count), givable(t, c, item, count): what of her `count` a step of task `t` (a
--   pseudo-task {cid} for a command) may use, and may give away (less her own arms): never below the
--   task's own reservation, whatever the builds still hold. Both also return what others reserved;
-- - own_of(t, item): what of `item` is task `t`'s own: its unused reservation and what its step got;
-- - build_rank(t): the rank task `t` goes by among the builds, nil for a chore of her upkeep that has none;
-- - takeable(t, c, item, count): what of her `count` a gather or a reservation of task `t` may take: the
--   balance less what the short tasks ranked above it claim (task_pool_claims.above, told by know_claims
--   as that module loads: it reads the needs this count books), less her own arms. Below 0 as balance;
-- - reservable(t, c, item): what task `t` may reserve of `item` beyond what is its own already: takeable,
--   for a chore without a rank what is free -- its own scan weighed the builds' needs before it was
--   made (task_pool_claims.short_of).
-- opts (nil: other tasks' reservations alone are left):
--   task -- who asks: what it reserved and its step gathered is its own, and the stocks it names
--     (stock_owners) are no hold against it; one that comes first (comes_first: a burner about to go
--     dry, the plant's own fuel) leaves no hold at all;
--   hold -- which of the controller's holds are left (commands/controller_hold.lua): "stock" the
--     builds' fetched stocks ranked at or above the task, "builds" these whatever their rank and the
--     queue's claims, "all" every hold;
--   fetched -- what of `item` she fetched for this very use (commands/upkeep_fetched.lua), a count (nil:
--     not asked): no hold keeps that back, and the holds keep back no more than she has (free is
--     then never below 0 for a hold: what the builds still want is not the asker's own shortage).
local R = require("commands.reservations")
local Hold = require("commands.controller_hold")
local ArmsKept = require("commands.arms_kept")
local Gathered = require("commands.task_pool_ensure_gathered")
local priority = require("commands.priority")
local task_book = require("commands.task_book")

local M = {}

-- What of `item` is task `t`'s own: its unused reservation and what its step gathered.
local function own_of(t, item)
  return t and R.own_unused(t, item) + Gathered.own(t, item) or 0
end
M.own_of = own_of

-- The rank task `t` goes by against the builds' stocks, or nil: none. An upkeep task's priority is on
-- another scale (a put-away's doubles without end) and would free every stock; only an arms top-up
-- of hers is ranked among the builds (upkeep_carry.ARMS_PRIORITY: armed first, P28), and a turret's fill
-- by its own rank (upkeep_turret.rank_of).
local function build_rank(t)
  if t.kind ~= priority.UPKEEP_KIND then
    return t.priority
  end
  for _, step in ipairs(t.steps or {}) do
    if step.arms then
      return t.priority
    end
  end
  return nil
end

M.build_rank = build_rank

local HELD = {
  stock = function(cid, item, t)
    return Hold.held_stock(cid, item, t.stock_owners, build_rank(t))
  end,
  builds = Hold.held_builds,
  all = Hold.held,
}

-- What of the holds `left` (owner -> count, counted down here) of `item` the open tasks naming those
-- owners (stock_owners) reserved already: it is missing from the free stock as their reservation, and
-- the hold would take it out a second time.
local function reserved_by_owners(cid, item, left)
  local reserved = 0
  for _, t in task_book.open_of(cid) do
    local own = t.stock_owners and R.own_unused(t, item) or 0
    for _, owner in ipairs(t.stock_owners or {}) do
      local part = math.min(own, left[owner] or 0)
      left[owner] = (left[owner] or 0) - part
      own, reserved = own - part, reserved + part
    end
  end
  return reserved
end

-- What the controller's holds of the kind `hold` keep back of `item` from task `t` ({}: none asks).
local function held_back(cid, item, hold, t)
  if not hold or t.comes_first then
    return 0
  end
  local total, by_owner = HELD[hold](cid, item, t)
  return total > 0 and total - reserved_by_owners(cid, item, by_owner) or 0
end

function M.balance(cid, item, count, opts)
  opts = opts or {}
  local others = math.max(0, R.get(cid, item) - own_of(opts.task, item))
  local unreserved = count - others
  local free = unreserved - held_back(cid, item, opts.hold, opts.task or {})
  return opts.fetched and math.max(free, math.min(unreserved, opts.fetched)) or free, others
end

function M.free(cid, c, item, opts)
  local free = M.balance(cid, item, c.entity.get_main_inventory().get_item_count(item), opts)
  return free > 0 and ArmsKept.givable(c, item, free, opts and opts.task and opts.task.steps) or free
end

function M.of_step(t, item, count)
  local free, others = M.balance(t.cid, item, count, { task = t, hold = "stock" })
  return math.max(free, math.min(own_of(t, item), count - others)), others
end

function M.givable(t, c, item, count)
  local free, others = M.of_step(t, item, count)
  return ArmsKept.givable(c, item, math.max(0, free), t.steps), others
end

local claims_above = function()
  return 0
end

function M.know_claims(above)
  claims_above = above
end

function M.takeable(t, c, item, count)
  local claimed = claims_above(t, item, c.entity.get_main_inventory())
  local free = M.balance(t.cid, item, count, { task = t, hold = "stock" }) - claimed
  return free > 0 and ArmsKept.givable(c, item, free, t.steps) or free
end

function M.reservable(t, c, item)
  local free
  if build_rank(t) then
    free = M.takeable(t, c, item, c.entity.get_main_inventory().get_item_count(item))
  else
    free = M.free(t.cid, c, item, { task = t, hold = "stock" })
  end
  return math.max(0, free - own_of(t, item))
end

return M
