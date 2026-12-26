-- How much more than an attack is reckoned to take its members carry (factorio-ai docs/combat.md 3.5; P28:
-- what ends an attack is spent rounds or health, and neither happens to a group supplied for twice the
-- fight) -- the one owner of that number.
--
-- Why: a kit that just reaches the reckoned need runs out in every fight that goes a little worse, and the
-- way back for more lets the nest grow again.
-- What:
-- - SHARE: the kit in fights as reckoned: her rounds, her turrets' magazines, grenades and repair packs;
-- - over(strength): the kit for a fight already reckoned `strength` times as hard (nest_strength: what its
--   enemies proved), in such fights: the spare covers what they proved first and never comes on top of it.
-- The kit is asked for the start alone: an open order spends it, and is judged by the bare fight.
local M = {}

M.SHARE = 2

function M.over(strength)
  return math.max(1, M.SHARE / strength)
end

return M
