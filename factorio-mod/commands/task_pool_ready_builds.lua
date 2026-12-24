-- Her ready builds: whether one can go on, and what of her stock they still need (factorio-ai
-- docs/game_principles.md P8: a planned build raises the limit of what she carries for its materials
-- until it is done).
--
-- Why: her stock's and her parts' top-ups stand back while she builds, and both of her put-aways (the
-- surplus and the room made on request) leave her what the builds still use -- as much of it as they
-- use: the rest is surplus, whatever she carries (P8).
-- What:
-- - building(cid): whether a build / relocate / dismantle task of hers is ready to run (its needs
--   reserved -- a task submitted ahead, waiting for its parts, is no building);
-- - build_parts(cid, free_of): {item = count}, what of the stock she holds free (free_of(item)) the
--   steps still ahead of her ready builds use: what each still misses beyond its own reservation, of
--   the item itself first, and the parts of the build that follows it (t.later: she would fetch them
--   again at once), for the rest of what its hand recipe takes
--   (task_pool_claims.of_free, the claims' own expansion); and what they hand from her inventory into a
--   chest or a machine (a fill, a module swap), which no reservation covers: what she holds of it, never
--   made. What the controller's hold of the queued builds or of these builds' own fetched stock
--   (controller_hold.lua) keeps back already is no part of it: the larger of the two counts, never
--   their sum (the queue's claims hold no hand-over: those stay on top of its hold).
local task_book = require("commands.task_book")
local targeting = require("commands.task_pool_targeting")
local Claims = require("commands.task_pool_claims")
local Gathered = require("commands.task_pool_ensure_gathered")
local Hold = require("commands.controller_hold")
local R = require("commands.reservations")
local rail_parts = require("commands.rail_parts")

local M = {}

local BUILDING = { build = true, relocate = true, dismantle = true }

-- Companion `cid`'s open build / relocate / dismantle tasks that are ready to run.
local function ready_builds(cid)
  local out = {}
  for _, t in task_book.open_of(cid) do
    if BUILDING[t.kind or "build"] and t.cursor <= #t.steps and targeting.task_ready(t) then
      out[#out + 1] = t
    end
  end
  return out
end

function M.building(cid)
  return #ready_builds(cid) > 0
end

-- The item the step `s` itself brings her and how many, or nil: it need not be held before it.
local function brings(s)
  if s.type == "remove" then
    return rail_parts.item_of(s.entity)
  elseif s.type == "take_out" then
    return s.item, s.count or 1
  end
  return nil
end

-- the steps that hand over what she holds free of their item: no need of the task (task_pool_ledger)
local HANDS_OVER = { fill = true, module_swap = true }

-- The count the ensure_item step `s` asks her to hold; one that asks for `more` on top of what she has
-- (`own`: the task's, `free`: the rest) keeps what she has too, from its first start on a fixed count.
local function to_hold(t, s, own, free)
  if type(s.more) ~= "number" then
    return s.count
  end
  local fixed = s.fixed
  return fixed and fixed.cid == t.cid and fixed.count or own + free + s.more
end

-- What the steps ahead of the task `t` still take of her stock beyond the task's own and what the steps
-- before them bring, two books item -> count: what must be had or made (its unmet needs: what it places,
-- loads and lays; what its ensure_item steps gather), and what is only handed over (HANDS_OVER).
local function missing(t, free_of)
  local gathers, hands, in_hand = {}, {}, {}
  local function hand_of(item)
    return in_hand[item] or Gathered.own(t, item)
  end
  for i = t.cursor, #t.steps do
    local s = t.steps[i]
    local item, count = brings(s)
    if item then
      in_hand[item] = hand_of(item) + count
    elseif s.type == "ensure_item" then
      local own = R.own_unused(t, s.item) + hand_of(s.item)
      local short = math.max(0, to_hold(t, s, own, free_of(s.item)) - own)
      gathers[s.item] = (gathers[s.item] or 0) + short
      in_hand[s.item] = hand_of(s.item) + short
    elseif HANDS_OVER[s.type] then
      local brought = math.min(hand_of(s.item), s.count or 1)
      hands[s.item] = (hands[s.item] or 0) + (s.count or 1) - brought
      in_hand[s.item] = hand_of(s.item) - brought
    end
  end
  for item, count in pairs(Gathered.open_needs(t)) do
    gathers[item] = math.max(gathers[item] or 0, count)
  end
  for item, count in pairs(t.later or {}) do
    gathers[item] = (gathers[item] or 0) + count
  end
  return gathers, hands
end

-- What the controller holds of `item`: for the queued builds, and for the fetched stocks of `builds`
-- less what these reserved of their stock already.
local function held_for(cid, item, builds)
  local _, by_owner = Hold.held_builds(cid, item)
  local stocks = 0
  for _, t in ipairs(builds) do
    local stock = 0
    for _, owner in ipairs(t.stock_owners or {}) do
      stock = stock + (by_owner[owner] or 0)
    end
    stocks = stocks + math.max(0, stock - R.own_unused(t, item))
  end
  return by_owner[Hold.QUEUE_OWNER] or 0, stocks
end

-- What the steps ahead of `builds` take of her stock (missing): what each must have or make, a list in
-- the order of `builds`, and what all of them hand over, item -> count, no more than she holds free.
local function wanted_by(builds, free_of)
  local wants, handed = {}, {}
  for i, t in ipairs(builds) do
    local gathers, hands = missing(t, free_of)
    wants[i] = gathers
    for item, count in pairs(hands) do
      handed[item] = math.min((handed[item] or 0) + count, math.max(0, free_of(item)))
    end
  end
  return wants, handed
end

function M.build_parts(cid, free_of)
  local builds = ready_builds(cid)
  local wants, handed = wanted_by(builds, free_of)
  local parts = Claims.of_free(wants, function(item)
    return free_of(item) - (handed[item] or 0)
  end)
  for item in pairs(handed) do
    parts[item] = parts[item] or 0
  end
  for item, claimed in pairs(parts) do
    local queue, stocks = held_for(cid, item, builds)
    local beyond = math.max(0, claimed - queue) + (handed[item] or 0) - stocks
    parts[item] = beyond > 0 and beyond or nil
  end
  return parts
end

return M
