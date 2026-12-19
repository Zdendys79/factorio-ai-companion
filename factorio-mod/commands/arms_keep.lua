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
-- - `full` (the carry table's keep) after that.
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

-- The magazines companion `c` keeps now (module header).
function M.magazines(c, full)
  local e = c.entity
  if e.surface.peaceful_mode then
    return 0
  end
  storage.arms_keep = storage.arms_keep or { met = {}, researched = false }
  local book = storage.arms_keep
  local now = threat_in_sight(e)
  book.researched = book.researched or researched(e.force)
  if not (book.researched or now) then
    return 0
  end
  local attacked = storage.attack_book ~= nil and #(storage.attack_book.order or {}) > 0
  book.met[e.unit_number] = book.met[e.unit_number] or now or attacked
  return book.met[e.unit_number] and full or M.FIRST
end

return M
