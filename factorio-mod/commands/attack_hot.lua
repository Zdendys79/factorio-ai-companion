-- The attack that hits a surface now (factorio-ai docs/combat.md 3.6; P28), read from the attack book.
--
-- Why: what a companion may give of her own arms follows an attack on the base (commands/arms_kept.lua),
-- and the book's writer (commands/attack_book.lua) needs modules that ask her arms: the one read both and
-- everybody else ask is a module of its own, needing nothing.
-- What: on(rec, si) -- whether the attack `rec` hits surface `si` now: damage dealt, its last hit within
-- TICKS; hot(si, keep) -- the one of them whose last hit is the newest (of those `keep(rec)` takes, when
-- given), or nil; GAP -- how long after its last hit an attack, and its wave, still goes on; lasts(id) --
-- whether the attack `id` does.
local M = {}

M.TICKS = 1200 -- a wave is at the base while its last hit is this recent
M.GAP = 1800 -- ticks: damage in a chunk within this of its last hit is the same attack

function M.on(rec, si)
  return rec ~= nil
    and rec.surface == si
    and rec.x1 ~= nil
    and (rec.damage or 0) > 0
    and game.tick - rec.last <= M.TICKS
end

function M.lasts(id)
  local rec = ((storage.attack_book or {}).attacks or {})[id]
  return rec ~= nil and game.tick - rec.last <= M.GAP
end

function M.hot(si, keep)
  local book, best = storage.attack_book or {}, nil
  for _, id in pairs(book.open or {}) do
    local rec = book.attacks[id]
    if M.on(rec, si) and (not best or rec.last > best.last) and (not keep or keep(rec)) then
      best = rec
    end
  end
  return best
end

return M
