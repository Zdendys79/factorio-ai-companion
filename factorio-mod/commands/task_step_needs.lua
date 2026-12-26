-- What a task's steps take out of its companion's inventory (pure: the steps alone are read).
--
-- Why: a task gathers, reserves and is judged ready by one reckoning of its step list, so what it holds
-- back of her stock is what it uses, no more.
-- What: derive(steps, upto, mode) -- item -> count, its modes there.
local rail_parts = require("commands.rail_parts")

local M = {}

-- `n` more of `item` owed by the steps so far in `needs` (M.derive: `now` the running balance --
-- a negative `n` is what a step brings back --, `most` the highest it stood at, above 0).
local function owe(needs, item, n)
  local now = (needs.now[item] or 0) + n
  needs.now[item] = now
  if now > (needs.most[item] or 0) then
    needs.most[item] = now
  end
end

-- A lay step's part of M.derive.
-- (a run of belt pieces, task_pool_lay.lua: every piece, as place steps, for
-- "places" -- task_ready compares the cumulative reservation, which a laid piece
-- stays in; else the pieces not yet laid -- the steps ahead against the task's
-- unused reservation, which a laid piece left; at submit none is laid yet)
local function add_lay_needs(needs, s, mode)
  for j = (mode == "places") and 1 or ((s.laid or 0) + 1), #(s.pieces or {}) do
    owe(needs, s.pieces[j].entity, 1)
  end
end

-- The item a placing step puts down and how many, or nil: a place, a replace (its NEW
-- building's item -- the OLD one comes back to her, not needed; a rail by its placing item --
-- rail_parts.item_of) and a swap_belt (its belt's last tile; the chest comes back to her).
local function placed_item(s)
  if s.type == "place" or s.type == "replace" then
    return rail_parts.item_of(s.entity)
  elseif s.type == "swap_belt" then
    return s.belt, 1
  end
  return nil
end

-- What of `count` of `item` the takes before a step (`taken`: item -> count left) do not bring.
local function beyond_takes(taken, item, count)
  local brought = math.min(taken[item] or 0, count)
  taken[item] = (taken[item] or 0) - brought
  return count - brought
end

-- Whether `s` is a fuel / insert step whose item counts as a need in M.derive's `mode`.
local function counts_fill(s, mode)
  return (s.type == "fuel" or s.type == "insert")
    and mode ~= "places"
    and not (mode == "required" and s.optional)
end

-- One step's part of M.derive (its modes there): added into `needs` in place; `taken`: what the
-- take_out steps before it bring.
local function add_step_needs(needs, s, mode, taken)
  local placed, count = placed_item(s)
  if placed then
    owe(needs, placed, count)
    for _, load in ipairs(s.loads or {}) do -- (what is put into the piece in the same act)
      owe(needs, load.item, load.count)
    end
  elseif s.type == "lay" then
    add_lay_needs(needs, s, mode)
  elseif counts_fill(s, mode) then
    owe(needs, s.item, beyond_takes(taken, s.item, s.count or 1))
  elseif s.type == "take_out" then
    taken[s.item] = (taken[s.item] or 0) + (s.count or 1)
  elseif s.type == "remove" then
    local item, n = rail_parts.item_of(s.entity)
    owe(needs, item, -n)
  end
end

-- What the steps 1..`upto` (default: all) take out of her inventory, item -> count. What the list
-- itself brings is no need, else she would hoard for it before it runs: a "remove" step's pick-up is
-- netted off the places after it, never off one before it (the most the list owes at any step: a
-- chest put down first and two lifted later still need that first chest), a "take_out" off the fuel /
-- insert steps after it (what it brought is the task's from then on: step_passed).
-- mode: nil -- every step (the reservation bookkeeping: an optional fill's item is reserved for it
-- too); "required" -- an OPTIONAL fuel / insert step (a build plan's fills) left out
-- (required_missing: the upkeep need not hold coal back for it); "places" -- only the place / remove
-- steps (task_ready: the cumulative count of their entities, and of what a piece is loaded with as it is set
-- down, against the cumulative reservation; a fuel / insert step is judged by its own unused reservation, as
-- one that put in less than its count left the cumulative sums apart).
function M.derive(steps, upto, mode)
  local needs, taken = { now = {}, most = {} }, {}
  -- (a cursor past the last step counts them all)
  for i = 1, math.min(upto or #steps, #steps) do
    add_step_needs(needs, steps[i], mode, taken)
  end
  return needs.most
end

return M
