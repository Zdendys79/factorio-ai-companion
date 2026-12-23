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
--   it), at most `full` (the carry table's keep), and with her own gun turret carried its load
--   (the turret prototype's automated_ammo_count), from the start -- threat or none (the book's
--   latches -- the force researched by labs: storage.arms_keep.researched; a threat met -- are
--   kept as she is read: an enemy unit within her sight, or a seen nest structure she stands
--   within its keep-off of);
-- - while the base's first turret group is built (first_group.goes_first) her gun's keep alone;
-- - while a nest clearing waits for her ammo (commands/nest_clear.lua: its rounds x its margin),
--   at least that (storage.arms_keep.clear) -- once she is armed, met a threat (latched per
--   body: storage.arms_keep.met, by her character's unit number) or the base was attacked (the
--   attack book);
-- known(c, full): the same from the book alone, changing nothing (a threat in sight now aside);
-- gear(c, item): 1 of an UPGRADES item or of her own gun turret (TURRET: each companion carries
--   one with its magazines as soon as they can be made, P28) once she is armed and its recipe is
--   unlocked and no better one of it is carried, else 0 (arms_kept.gear_at, her level read afresh)
--   -- and 0 while the base's first turret group is built;
-- the book's rest ({[unit_number] = {[item] = count}}: arms_kept.rest_had) is read afresh with her
--   keep: her own turret and its load, as far as she has them; what comes in while a group is built is
--   the group's;
-- AMMO, MAGAZINE_KEEP, PISTOL_KEEP, TURRET, UPGRADES, carries, is_gear: arms_kept's (her own arms
--   read only, and kept/givable: what she may give away);
-- for_clearing(c, magazines): the magazines a clearing needs her to carry -- the
-- fewest of the nests refused for her ammo, the one she can clear first (nil: none);
-- for_items(c, items): a clearing's items ({[item] = count}: grenades, the backline's turrets) a
-- clearing needs her to carry, the fewest of the nests so refused per item (nil: none);
-- item(c, item): that count of `item` (0: none, and none before a clearing may ask); asked(c, item):
-- what a clearing asks her to carry of `item` (her magazines or a technique's item; 0: none) --
-- the carry upkeep tops it up whole, not only under its low share;

local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local Kept = require("commands.arms_kept")
local FirstGroup = require("commands.first_group")

local M = {}

M.AMMO = Kept.AMMO
M.MAGAZINE_KEEP = Kept.MAGAZINE_KEEP
M.PISTOL_KEEP = Kept.PISTOL_KEEP
M.TURRET = Kept.TURRET
M.UPGRADES = Kept.UPGRADES
M.carries = Kept.carries
M.is_gear = Kept.is_gear
local armed, gun_keep, turret_load = Kept.armed, Kept.gun_keep, Kept.turret_load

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

-- Her keep as the book holds it, read only (`full`: the carry table's keep): the planned stock of
-- the base's magazines (commands/upkeep_turret.lua kept_magazines).
function M.known(c, full)
  return math.max(gun_keep(c, full) + turret_load(c), clearing_ask(c))
end

-- The book (made, and its parts added, on first use: nil-safe for any older save).
local function book_of()
  local book = storage.arms_keep or { met = {}, researched = false }
  book.met, book.clear, book.items = book.met or {}, book.clear or {}, book.items or {}
  book.rest = book.rest or {}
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

-- What of the rest of her keep she has while the base has no whole turret group, booked (module header).
local function read_rest(c)
  local e, rest = c.entity, book_of().rest
  if FirstGroup.stands(e) then
    rest[e.unit_number] = nil
    return
  end
  local before = FirstGroup.goes_first(e) and rest[e.unit_number] or {}
  local has = {}
  for item, keep in pairs({ [M.TURRET] = 1, [M.AMMO] = turret_load(c) }) do
    local beyond = math.max(0, Kept.carried(e, item) - Kept.first_load(c, item))
    has[item] = math.min(keep, beyond, before[item] or keep)
  end
  rest[e.unit_number] = has
end

-- The magazines companion `c` keeps now (module header): her own keep, a clearing's ask apart
-- (asked); the book's latches read afresh.
function M.magazines(c, full)
  arms_level(c, full)
  read_rest(c)
  local load = turret_load(c)
  if load > 0 and FirstGroup.goes_first(c.entity) then
    load = 0
  end
  return gun_keep(c, full) + load
end

-- The count of the gear `item` she keeps now (module header; a clearing's ask raises none).
function M.gear(c, item)
  local count = Kept.gear_at(c, item, arms_level(c, 1))
  return count > 0 and FirstGroup.goes_first(c.entity) and 0 or count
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
  if item == M.AMMO then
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
