-- The wait after a failure: the one rule of every "tried again later" of the mod (factorio-ai P4,
-- P7: a step that failed is not walked to again at every scan, nor given up without a word).
--
-- Why: each module that spaced its tries kept its own counter, its own doubling and its own shape
-- of the entry, and the copies disagreed on when a failure repeats and how long it may wait. It
-- requires no module, so every module may ask it.
-- What: an entry of a book is {until_tick, n}: the tick its wait ends and the failures in a row; an
-- entry of another shape (an older save's) counts as none. A `rule` is {base, doublings, tries}:
-- the ticks of the first wait, how often it doubles while the failure repeats (nil: never), and the
-- tries after which it is given up (nil: never).
-- - hold_off(book, key, rule): one more failure of `key` booked and its wait begun; its entry. A
--   failure repeats the last one unless that one's wait ended longer ago than it lasted: then the
--   count starts afresh. Under a rule with `tries` every failure counts until its owner clears it;
-- - held(book, key): the tick the wait of `key` ends, or nil when it does not wait now;
-- - spent(book, key, rule): whether the tries of `key` are used up;
-- - over(book, key, rule): whether nothing of `key` is worth keeping: no entry, or one whose next
--   failure would start afresh.
local M = {}

local function entry_of(book, key)
  local entry = book and book[key]
  return type(entry) == "table" and entry.until_tick and entry.n and entry or nil
end

local function ticks_of(rule, n)
  return rule.base * 2 ^ math.min(n - 1, rule.doublings or 0)
end

function M.over(book, key, rule)
  local entry = entry_of(book, key)
  if not entry then
    return true
  end
  return not rule.tries and game.tick - entry.until_tick > ticks_of(rule, entry.n)
end

function M.hold_off(book, key, rule)
  local n = (M.over(book, key, rule) and 0 or book[key].n) + 1
  book[key] = { until_tick = game.tick + ticks_of(rule, n), n = n }
  return book[key]
end

function M.held(book, key)
  local entry = entry_of(book, key)
  return entry and game.tick < entry.until_tick and entry.until_tick or nil
end

function M.spent(book, key, rule)
  local entry = entry_of(book, key)
  return entry ~= nil and entry.n >= rule.tries
end

return M
