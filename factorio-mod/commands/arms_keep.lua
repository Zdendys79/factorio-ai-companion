-- How many magazines she keeps now and which arms she carries (factorio-ai docs/combat.md 3.7 and
-- "Arming in the opening": the carry table's keeps of her ammo and gear, commands/upkeep_carry.lua).
--
-- Why: P28 -- the companions are the predators on the map; arming is part of the opening, not an
-- answer to an attack: both carry their gun, ammo and armour before the first nest; magazines are
-- made steadily, from the first iron on (two pistols with 6 magazines beat about 17 small
-- biters, two submachine guns with 10 about 31 -- the first waves' size). Her gear waits for the
-- force's first research by labs (P23: power, the lab and 'automation' first) unless a threat is
-- in sight.
-- What: magazines(c, full) --
-- - none on a peaceful surface;
-- - else her gun's keep (PISTOL_KEEP before she carries the submachine gun, MAGAZINE_KEEP with
--   it), at most `full` (the carry table's keep), from the start -- threat or none (the book's
--   latches -- the force researched by labs: storage.arms_keep.researched; a threat met -- are
--   kept as she is read: an enemy unit within her sight, or a seen nest structure she stands
--   within its keep-off of);
-- - while a nest clearing waits for her ammo (commands/nest_clear.lua: its rounds x its margin),
--   at least that (storage.arms_keep.clear) -- once she is armed, met a threat (latched per
--   body: storage.arms_keep.met, by her character's unit number) or the base was attacked (the
--   attack book);
-- known(c, full): the same from the book alone, changing nothing (a threat in sight now aside);
-- UPGRADES: her arms in their order, each once its recipe is unlocked -- the submachine gun, light
--   armour (none once she carries the heavy armour above it), heavy armour (nest_safety's refusal
--   for the group's arms reads the same table);
-- carries(e, item): whether her body `e` carries `item` anywhere -- her main inventory, her gun and
--   armour slots (nest_safety's arms check reads the same);
-- gear(c, item): 1 of an UPGRADES item once she is armed and its recipe is unlocked and no better
--   one of it is carried, else 0; is_gear(item): whether `item` is one of them;
-- for_clearing(c, magazines): the magazines a clearing needs her to carry -- the
-- fewest of the nests refused for her ammo, the one she can clear first (nil: none);
-- for_items(c, items): a clearing's items ({[item] = count}: grenades, the backline's turrets) a
-- clearing needs her to carry, the fewest of the nests so refused per item (nil: none);
-- item(c, item): that count of `item` (0: none, and none before a clearing may ask); asked(c, item):
-- what a clearing asks her to carry of `item` (her magazines or a technique's item; 0: none) --
-- the carry upkeep tops it up whole, not only under its low share.
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")

local M = {}

M.MAGAZINE_KEEP = 10 -- with her submachine gun (the carry table's keep)
M.PISTOL_KEEP = 6 -- before it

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

M.UPGRADES = {
  { item = "submachine-gun" },
  { item = "light-armor", above = { "heavy-armor" } },
  { item = "heavy-armor" },
}

local GEAR = {}
for _, upgrade in ipairs(M.UPGRADES) do
  GEAR[upgrade.item] = upgrade
end

-- Whether she keeps her arms by the book, read only: not on a peaceful surface, once the force
-- researched by labs (P28: arming is part of the opening).
local function armed(c)
  local book = storage.arms_keep
  return not c.entity.surface.peaceful_mode and book ~= nil and book.researched == true
end

-- Whether a clearing may ask her to carry its items, read only: she is armed, she met a threat
-- (latched by body) or the base was attacked -- before any of those an opening's plates are the
-- builds'.
local function askable(c)
  if c.entity.surface.peaceful_mode then
    return false
  end
  local book = storage.arms_keep
  return armed(c) or (book and book.met and book.met[c.entity.unit_number]) or base_attacked()
end

-- The magazines a clearing asks her to carry, read only (askable).
local function clearing_ask(c)
  local book = storage.arms_keep
  if not askable(c) then
    return 0
  end
  return book and book.clear and book.clear[c.entity.unit_number] or 0
end

-- Her gun's magazine keep, read only: none on a peaceful surface, else MAGAZINE_KEEP once she
-- carries the submachine gun, PISTOL_KEEP before it -- at most `full`.
local function gun_keep(c, full)
  if c.entity.surface.peaceful_mode then
    return 0
  end
  local keep = M.carries(c.entity, "submachine-gun") and M.MAGAZINE_KEEP or M.PISTOL_KEEP
  return math.min(full, keep)
end

-- Her keep as the book holds it, read only (`full`: the carry table's keep): the planned stock of
-- the base's magazines (commands/upkeep_turret.lua kept_magazines).
function M.known(c, full)
  return math.max(gun_keep(c, full), clearing_ask(c))
end

-- The book (made, and its parts added, on first use: nil-safe for any older save).
local function book_of()
  local book = storage.arms_keep or { met = {}, researched = false }
  book.met, book.clear, book.items = book.met or {}, book.clear or {}, book.items or {}
  storage.arms_keep = book
  return book
end

-- Her level read afresh, the book latched: 0 (peaceful, or not armed) or `full`.
local function arms_level(c, full)
  local e = c.entity
  if e.surface.peaceful_mode then
    return 0
  end
  local book = book_of()
  local now = threat_in_sight(e)
  book.researched = book.researched or researched(e.force)
  book.met[e.unit_number] = book.met[e.unit_number] or now or base_attacked()
  return (now or armed(c)) and full or 0
end

-- The magazines companion `c` keeps now (module header): her own keep, a clearing's ask apart
-- (asked); the book's latches read afresh.
function M.magazines(c, full)
  arms_level(c, full)
  return gun_keep(c, full)
end

function M.is_gear(item)
  return GEAR[item] ~= nil
end

function M.carries(e, item)
  for _, kind in ipairs({
    defines.inventory.character_main,
    defines.inventory.character_guns,
    defines.inventory.character_armor,
  }) do
    local inv = e.get_inventory(kind)
    if inv and inv.get_item_count(item) > 0 then
      return true
    end
  end
  return false
end

-- The count of the gear `item` she keeps now (module header; a clearing's ask raises none).
function M.gear(c, item)
  local upgrade = GEAR[item]
  local recipe = upgrade and c.entity.force.recipes[item]
  if not (recipe and recipe.enabled) or arms_level(c, 1) < 1 then
    return 0
  end
  for _, better in ipairs(upgrade.above or {}) do
    if M.carries(c.entity, better) then
      return 0
    end
  end
  return 1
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
  if not askable(c) then
    return 0
  end
  local book = storage.arms_keep
  local kept = book and book.items and book.items[c.entity.unit_number]
  return kept and kept[item] or 0
end

return M
