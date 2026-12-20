-- How many magazines she keeps now (factorio-ai docs/combat.md 3.7: the carry table's keep of her
-- ammo, commands/upkeep_carry.lua), by the threat she has met.
--
-- Why: her magazines are a need above every build -- asked from the start they would take the
-- opening's plates on a map where nothing threatens her.
-- What: magazines(c, full) --
-- - none on a peaceful surface;
-- - none before the force's first research by labs, unless a threat is in sight now -- or a nest
--   clearing asks for them once she met a threat or the base was attacked (its need is no stock:
--   the clearing waits for it; before any threat no combat keep competes with the opening);
-- - none until the base was attacked (the attack book) or she saw a threat -- an enemy unit within
--   her sight, or a seen nest structure she stands within its keep-off of -- latched per body
--   (storage.arms_keep.met, by her character's unit number): no combat keep before a threat;
-- - `full` (the carry table's keep) after that; while a nest clearing waits for her ammo
--   (commands/nest_clear.lua: its rounds x its margin), at least that (storage.arms_keep.clear) --
--   once a threat was met;
-- known(c, full): the same from the book alone, changing nothing (a threat in sight now aside);
-- armour(c): the one armour she wears (docs/combat.md step 5: light armour) once her keep by the
-- threat is full, else none; for_clearing(c, magazines): the magazines a clearing needs her to carry -- the
-- fewest of the nests refused for her ammo, the one she can clear first (nil: none);
-- for_items(c, items): a worm technique's items ({[item] = count}: grenades, gun turrets) a
-- clearing needs her to carry, the fewest of the nests so refused per item (nil: none);
-- item(c, item): that count of `item` (0: none, and none before any threat); asked(c, item):
-- what a clearing asks her to carry of `item` (her magazines or a technique's item; 0: none) --
-- the carry upkeep tops it up whole, not only under its low share.
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")

local M = {}

-- Whether a threat is in her sight now: an enemy unit within her sight, or a seen nest structure whose
-- keep-off (combat_threat.structure_reach: what her look reads) she stands within.
local function threat_in_sight(e)
  local units = e.surface.count_entities_filtered({
    position = e.position,
    radius = threat.SIGHT,
    force = "enemy",
    type = "unit",
    limit = 1,
  })
  return units > 0
    or nest_book.within(e.surface.index, e.position, function(rec)
        return threat.structure_reach(rec.name, e)
      end, threat.widest_reach(e))
      ~= nil
end

-- Whether the force has researched a technology by labs (one with unit ingredients).
local function researched(force)
  for _, tech in pairs(force.technologies) do
    if tech.researched and #tech.research_unit_ingredients > 0 then
      return true
    end
  end
  return false
end

-- Whether the base was attacked: the attack book holds an attack.
local function base_attacked()
  return storage.attack_book ~= nil and #(storage.attack_book.order or {}) > 0
end

-- Whether she met a threat (latched by body) or the base was attacked, read only.
local function threatened(c)
  local book = storage.arms_keep
  return (book and book.met and book.met[c.entity.unit_number]) or base_attacked()
end

-- Her keep by the threat met alone, read only: `full` once she met a threat after the first
-- research, else none.
local function threat_keep(c, full)
  local book = storage.arms_keep
  return book and book.researched and threatened(c) and full or 0
end

-- The magazines a clearing asks her to carry, read only: none on a peaceful surface or before any
-- threat (a peaceful opening's plates are the builds').
local function clearing_ask(c)
  local book = storage.arms_keep
  if c.entity.surface.peaceful_mode or not threatened(c) then
    return 0
  end
  return book and book.clear and book.clear[c.entity.unit_number] or 0
end

-- Her keep as the book holds it, read only (`full`: the carry table's keep): the planned stock of
-- the base's magazines (commands/upkeep_turret.lua kept_magazines) -- a threat in sight now aside.
-- An attack on the base counts for a companion whose own keep was never asked (the scout's).
function M.known(c, full)
  if c.entity.surface.peaceful_mode then
    return 0
  end
  return math.max(threat_keep(c, full), clearing_ask(c))
end

-- The book (made, and its parts added, on first use: nil-safe for any older save).
local function book_of()
  local book = storage.arms_keep or { met = {}, researched = false }
  book.met, book.clear, book.items = book.met or {}, book.clear or {}, book.items or {}
  storage.arms_keep = book
  return book
end

-- Her level by the threat read afresh: 0 (peaceful, or no threat met) or `full` (the book latched).
local function threat_level(c, full)
  local e = c.entity
  if e.surface.peaceful_mode then
    return 0
  end
  local book = book_of()
  local now = threat_in_sight(e)
  book.researched = book.researched or researched(e.force)
  book.met[e.unit_number] = book.met[e.unit_number] or now or base_attacked()
  return now and full or threat_keep(c, full)
end

-- The magazines companion `c` keeps now (module header): the clearing's ask on top.
function M.magazines(c, full)
  return math.max(threat_level(c, full), clearing_ask(c))
end

-- The armour she keeps worn (module header): one once her keep by the threat is full, else none
-- (a clearing's ask raises no armour).
function M.armour(c)
  return threat_level(c, 1) >= 1 and 1 or 0
end

function M.for_clearing(c, magazines)
  local clear, id = book_of().clear, c.entity.unit_number
  clear[id] = magazines and math.min(magazines, clear[id] or magazines)
end

function M.for_items(c, items)
  local book, id = book_of(), c.entity.unit_number
  if not items then
    book.items[id] = nil
    return
  end
  local kept = book.items[id] or {}
  for item, count in pairs(items) do
    kept[item] = math.min(count, kept[item] or count)
  end
  book.items[id] = kept
end

function M.asked(c, item)
  if item == "firearm-magazine" then
    return clearing_ask(c)
  end
  return M.item(c, item)
end

function M.item(c, item)
  if c.entity.surface.peaceful_mode or not threatened(c) then
    return 0
  end
  local book = storage.arms_keep
  local kept = book and book.items and book.items[c.entity.unit_number]
  return kept and kept[item] or 0
end

return M
