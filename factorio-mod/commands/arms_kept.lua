-- Her own arms, read only: which arms she keeps and what of an item she may give away (factorio-ai
-- docs/combat.md 3.7).
--
-- Why: P28 -- her own arms are above every build: her gun turret with its load and her gun's
-- magazines are no stock of a build, a feed, a put-away or a surplus deposit; one function answers
-- what she may give, so every such step asks the same. A module of its own, reading no threat:
-- the task pool's ledger asks it at every reservation (arms_keep reads her sight for her keep).
-- What:
-- AMMO, MAGAZINE_KEEP (with the submachine gun), PISTOL_KEEP (before it), TURRET (her own gun
--   turret, carried like gear), UPGRADES (her arms in their order: the submachine gun, light armour
--   -- none once she carries the heavy armour above it --, heavy armour);
-- armed(c): she keeps her arms by the book (not on a peaceful surface, the force researched by
--   labs: storage.arms_keep.researched);
-- in_slots(e, item): what her body `e` has of `item` in its gun, ammo and armour slots;
-- carried(e, item): what it carries of `item` in all: its main inventory and those slots;
-- carries(e, item): whether it carries any;
-- is_gear(item); gun_keep(c, full): her gun's magazines (none on a peaceful surface), at most
--   `full`; turret_load(c): the magazines her own turret takes while she carries one (the
--   prototype's automated_ammo_count);
-- gear_at(c, item, level): 1 of a gear item at an arms level of 1 or more once its recipe is
--   unlocked and no better one is carried, else 0 (arms_keep.gear: the level read afresh);
-- kept(c, item): what of her main inventory's `item` is her own arms -- the gear's keep at the
--   book's level and her magazines' (her gun's and her turret's load) less what her gun, ammo and
--   armour slots hold of it;
-- givable(c, item, free, steps): what of `free` (her count less other tasks' reservations) she may
--   give to a step: all but kept(c, item); an arms step list (`steps` with an ensure_item marked
--   `arms`: her keep's top-up, a clearing's kit) may take them all.

local M = {}

M.AMMO = "firearm-magazine"
M.MAGAZINE_KEEP = 10
M.PISTOL_KEEP = 6
M.TURRET = "gun-turret"
M.UPGRADES = {
  { item = "submachine-gun" },
  { item = "light-armor", above = { "heavy-armor" } },
  { item = "heavy-armor" },
}

local GEAR = { [M.TURRET] = { item = M.TURRET } }
for _, upgrade in ipairs(M.UPGRADES) do
  GEAR[upgrade.item] = upgrade
end

function M.armed(c)
  local book = storage.arms_keep
  return not c.entity.surface.peaceful_mode and book ~= nil and book.researched == true
end

function M.is_gear(item)
  return GEAR[item] ~= nil
end

-- The count of `item` in her body's inventories of `kinds`.
local function count_in(e, item, kinds)
  local n = 0
  for _, kind in ipairs(kinds) do
    local inv = e.get_inventory(kind)
    n = n + (inv and inv.get_item_count(item) or 0)
  end
  return n
end

function M.in_slots(e, item)
  return count_in(e, item, {
    defines.inventory.character_guns,
    defines.inventory.character_ammo,
    defines.inventory.character_armor,
  })
end

function M.carried(e, item)
  return count_in(e, item, { defines.inventory.character_main }) + M.in_slots(e, item)
end

function M.carries(e, item)
  return M.carried(e, item) > 0
end

function M.gun_keep(c, full)
  if c.entity.surface.peaceful_mode then
    return 0
  end
  local keep = M.carries(c.entity, "submachine-gun") and M.MAGAZINE_KEEP or M.PISTOL_KEEP
  return math.min(full, keep)
end

function M.turret_load(c)
  if c.entity.surface.peaceful_mode or not M.carries(c.entity, M.TURRET) then
    return 0
  end
  local proto = prototypes.entity[M.TURRET]
  return proto and proto.automated_ammo_count or 0
end

function M.gear_at(c, item, level)
  local upgrade = GEAR[item]
  local recipe = upgrade and c.entity.force.recipes[item]
  if not (recipe and recipe.enabled) or level < 1 then
    return 0
  end
  for _, better in ipairs(upgrade.above or {}) do
    if M.carries(c.entity, better) then
      return 0
    end
  end
  return 1
end

function M.kept(c, item)
  local keep
  if GEAR[item] then
    keep = M.gear_at(c, item, M.armed(c) and 1 or 0)
  elseif item == M.AMMO then
    keep = M.gun_keep(c, M.MAGAZINE_KEEP) + M.turret_load(c)
  else
    return 0
  end
  return math.max(0, keep - M.in_slots(c.entity, item))
end

-- Whether the step list `steps` is an arms one (an ensure_item step marked `arms`).
local function arms_steps(steps)
  for _, step in ipairs(steps or {}) do
    if step.arms then
      return true
    end
  end
  return false
end

function M.givable(c, item, free, steps)
  if arms_steps(steps) then
    return free
  end
  return math.max(0, free - M.kept(c, item))
end

return M
