-- How many magazines she keeps now (factorio-ai docs/combat.md 3.7: the carry table's keep of her
-- ammo, commands/upkeep_carry.lua), by the threat she has met.
--
-- Why: her magazines are a need above every build -- asked from the start they would take the
-- opening's plates on a map where nothing threatens her.
-- What: magazines(c, full) --
-- - none on a peaceful surface;
-- - none before the force's first research by labs, unless a threat is in sight now;
-- - FIRST until the base was attacked (the attack book) or she saw a threat -- an enemy unit within
--   her sight, or a seen nest structure she stands within its reach of -- latched per body
--   (storage.arms_keep.met, by her character's unit number);
-- - `full` (the carry table's keep) after that; while a nest clearing waits for her ammo
--   (commands/nest_clear.lua: its rounds x its margin), at least that (storage.arms_keep.clear);
-- known(c, full): the same from the book alone, changing nothing (a threat in sight now aside);
-- armour(c): the one armour she wears (docs/combat.md step 5: light armour) once her keep is
-- full, else none; for_clearing(c, magazines): the magazines a clearing needs her to carry -- the
-- fewest of the nests refused for her ammo, the one she can clear first (nil: none).
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")

local M = {}

M.FIRST = 5 -- magazines before any threat was met

-- Whether a threat is in her sight now: an enemy unit within her sight, or a seen nest structure whose
-- reach (a worm's range, a spawner's call for help) she stands within.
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
        return numbers.reach(rec.name)
      end)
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

-- Her keep as the book holds it, read only (`full`: the carry table's keep): the planned stock of
-- the base's magazines (commands/upkeep_turret.lua kept_magazines) -- a threat in sight now aside.
-- An attack on the base counts for a companion whose own keep was never asked (the scout's).
function M.known(c, full)
  local book = storage.arms_keep
  if c.entity.surface.peaceful_mode or not (book and book.researched) then
    return 0
  end
  local unit = c.entity.unit_number
  local keep = (book.met[unit] or base_attacked()) and full or M.FIRST
  return math.max(keep, book.clear and book.clear[unit] or 0)
end

-- The book (made, and its parts added, on first use: nil-safe for any older save).
local function book_of()
  local book = storage.arms_keep or { met = {}, researched = false }
  book.met, book.clear = book.met or {}, book.clear or {}
  storage.arms_keep = book
  return book
end

-- Her level read afresh: 0 (peaceful), FIRST, or `full`; the clearing's need on top.
local function level(c, full)
  local e = c.entity
  if e.surface.peaceful_mode then
    return 0
  end
  local book = book_of()
  local now = threat_in_sight(e)
  book.researched = book.researched or researched(e.force)
  book.met[e.unit_number] = book.met[e.unit_number] or now or base_attacked()
  return now and math.max(full, book.clear[e.unit_number] or 0) or M.known(c, full)
end

-- The magazines companion `c` keeps now (module header).
function M.magazines(c, full)
  return level(c, full)
end

-- The armour she keeps worn (module header): one once her keep is full, else none.
function M.armour(c)
  local full = M.FIRST + 1
  return level(c, full) >= full and 1 or 0
end

function M.for_clearing(c, magazines)
  local clear, id = book_of().clear, c.entity.unit_number
  clear[id] = magazines and math.min(magazines, clear[id] or magazines)
end

return M
