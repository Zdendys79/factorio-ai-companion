-- Her own arms: which arms she keeps and what of an item she may give away (factorio-ai
-- docs/combat.md 3.7).
--
-- Why: P28 -- her own arms are above every build: her gun turret with its load and her gun's
-- magazines are no stock of a build, a feed, a put-away or a surplus deposit; one function answers
-- what she may give, so every such step asks the same. A module of its own, reading no threat:
-- the task pool's ledger asks it at every reservation (arms_keep reads her sight for her keep).
-- While the base has no whole turret group the iron for arms has one order (commands/first_group.lua):
-- her gun's magazines and light armour, that group, the rest of her keep -- so a group's steps are given
-- all but the first and what of the rest she had before it, else her own turret and its load would be made
-- before the group's first turret. The armour goes that early because it is the cheapest arm of all: it
-- halves a bite, so that a pair with it wins the fight a pair without it has to flee.
-- What:
-- MAGAZINES: the kinds of magazine her gun and the base's turrets fire, the weakest first; AMMO: the
--   first of them; FIRED: those a gun turret may be found loaded with, the weakest first -- a player's
--   uranium rounds too, which the base neither makes nor loads;
-- MAGAZINE_KEEP (with the submachine gun), PISTOL_KEEP (before it), TURRET (her own gun turret, carried
--   like gear), UPGRADES (her arms in their order: the submachine gun, light armour -- none once she
--   carries the heavy armour above it --, heavy armour, piercing rounds: `keep` of them beside her
--   gun's magazines, whose kind her turret's load and every kit is counted in);
-- ORDER: {[item] = its turn} among arms equally short: her gun's magazines, the light armour while she
--   wears none (first_load), the gun, what makes it stronger, the heavy armour, her own turret last;
-- is_ammo(item): whether it is a magazine kind of her keep;
-- loaded(turret): how many magazines gun turret `turret` holds and their kind, whatever was put into its one
--   slot, nil for none;
-- stronger(magazine, other): the stronger of two of FIRED, either may be nil;
-- armed(c): she keeps her arms by the book (not on a peaceful surface, the force researched by
--   labs: storage.arms_keep.researched);
-- researched(force): whether the force has researched a technology by labs (one with unit ingredients): the
--   opening's plates and hands go into that first;
-- in_slots(e, item): what her body `e` has of `item` in its gun, ammo and armour slots;
-- worn(e): all those slots hold ({[item] = count});
-- carried(e, item): what it carries of `item` in all: its main inventory and those slots;
-- carries(e, item): whether it carries any;
-- for_step(c, item, step): what of `item` a step or its need counts as hers: her main inventory's, for an
--   arms step (`step.arms`: her keep's top-up, a clearing's kit) also what she wears, wields and has loaded;
-- to_hand(e, item, most): at most `most` of the guns, ammo or armour `item` moved out of its slots into its
--   main inventory (what she crafts of them the engine puts into a free slot, where no step finds it: her
--   gun and armour are chosen from there by combat_arms.arm, a turret is loaded from there);
-- first_load(c, item): what of `item` goes before the base's first turret group -- her gun's magazines
--   (gun_keep) and, once she is armed by the book, the light armour while she carries no better one; no
--   other gear: the one owner of that order;
-- rest_had(e): what of the rest of her keep body `e` has while the base has no whole turret group on
--   its surface ({[item] = count}, as arms_keep last read it: storage.arms_keep.rest), nil once it has;
-- sets_turret(steps): whether the step list `steps` sets a gun turret of the base up;
-- held_off(c, off, item): whether the failed top-ups booked in `off` (the carry upkeep's back-off book
--   of her items) hold `item` off now -- one of the rest of her keep (its `rest`) never while she lacks
--   what goes before the group (first_load), whether that group stands or not;
-- is_gear(item); gun_keep(c, full): her gun's magazines (none on a peaceful surface), at most
--   `full`; turret_load(c): the magazines her own turret takes while she carries one (the
--   prototype's automated_ammo_count);
-- gear_at(c, item, level): the keep (`keep`, else 1) of a gear item at an arms level of 1 or more
--   once its recipe is unlocked and no better one is carried, else 0 (arms_keep.gear: the level read afresh);
-- note_had(c, item, count), had(c, item), keep_had(c): what of `item` is in her hand for a clearing
--   (storage.arms_keep.in_hand): noted as its judge counts it (arms_keep.note_asks) and as a kit of it is
--   made, never raised by what else she gathers -- a base group's step gets its own beside it --, and lowered
--   to what she still carries (keep_had: what is set down, fired or lost is hers no more); the turrets she
--   set down for a fight are hers again as she takes them back (clearing_turrets), whatever ended it;
-- fill_steps(turret): the step list of a fill of `turret`, for whoever asks what of her arms one may take
--   (its insert's `empty`: the turret holds nothing);
-- first_fill(): how many magazines the first load of a gun turret is (the prototype's
--   automated_ammo_count);
-- kept(c, item, steps): what of her main inventory's `item` is her own arms -- the gear's keep at the
--   book's level, her magazines' (her gun's and her turret's load), and what she has for a nest or camp still
--   to be cleared (note_had, arms_asks.most) -- less what her gun, ammo and armour slots hold of it;
--   `steps`: to the step list that asks -- one that sets the base's turrets up or loads them gets a
--   clearing's too while an attack hits its surface, and its magazines at any time for a turret that stands
--   empty or is only being set (P28: a turret is loaded the moment it is placed; what a kit is so
--   robbed of its next order names again: arms_asks.missing). What tops a turret up that still fires takes
--   none of them;
-- givable(c, item, free, steps): what of `free` (her count less other tasks' reservations) she may
--   give to a step: all but kept(c, item); an arms step list (`steps` with an ensure_item marked
--   `arms` and no insert: her keep's top-up, a clearing's kit -- a turret's fill gives the magazines
--   away) may take them all.

local BackOff = require("commands.back_off")
local Asks = require("commands.arms_asks")
local attack_hot = require("commands.attack_hot")
local clearing_turrets = require("commands.clearing_turrets")

local M = {}

M.MAGAZINES = { Asks.AMMO, "piercing-rounds-magazine" }
M.AMMO = M.MAGAZINES[1]
M.FIRED = { M.MAGAZINES[1], M.MAGAZINES[2], "uranium-rounds-magazine" }
M.MAGAZINE_KEEP = 10
M.PISTOL_KEEP = 6
M.TURRET = Asks.TURRET
M.ARMOUR = "light-armor" -- (the one that goes with her gun's magazines: first_load)
M.UPGRADES = {
  { item = "submachine-gun" },
  { item = M.ARMOUR, above = { "heavy-armor" } },
  { item = "heavy-armor" },
  { item = "piercing-rounds-magazine", keep = M.MAGAZINE_KEEP },
}
M.ORDER = {
  [M.AMMO] = 1,
  [M.ARMOUR] = 2,
  ["submachine-gun"] = 3,
  ["piercing-rounds-magazine"] = 4,
  ["heavy-armor"] = 5,
  [M.TURRET] = 6,
}
local FILL = { { type = "insert", entity = M.TURRET } }
local FILL_EMPTY = { { type = "insert", entity = M.TURRET, empty = true } }

-- her body's slots beside its main inventory
local SLOTS = { "character_guns", "character_ammo", "character_armor" }

local GEAR = { [M.TURRET] = { item = M.TURRET } }
for _, upgrade in ipairs(M.UPGRADES) do
  GEAR[upgrade.item] = upgrade
end

function M.armed(c)
  local book = storage.arms_keep
  return not c.entity.surface.peaceful_mode and book ~= nil and book.researched == true
end

function M.researched(force)
  for _, tech in pairs(force.technologies) do
    if tech.researched and #tech.research_unit_ingredients > 0 then
      return true
    end
  end
  return false
end

function M.is_gear(item)
  return GEAR[item] ~= nil
end

function M.is_ammo(item)
  for _, magazine in ipairs(M.MAGAZINES) do
    if magazine == item then
      return true
    end
  end
  return false
end

function M.loaded(turret)
  local inv = turret.get_inventory(defines.inventory.turret_ammo)
  local slot = inv and inv[1]
  if not (slot and slot.valid_for_read) then
    return 0, nil
  end
  return slot.count, slot.name
end

function M.fill_steps(turret)
  return M.loaded(turret) == 0 and FILL_EMPTY or FILL
end

function M.first_fill()
  local proto = prototypes.entity[M.TURRET]
  return proto and proto.automated_ammo_count or 0
end

function M.stronger(magazine, other)
  for i = #M.FIRED, 1, -1 do
    local one = M.FIRED[i]
    if one == magazine or one == other then
      return one
    end
  end
  return nil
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
  local kinds = {}
  for i, kind in ipairs(SLOTS) do
    kinds[i] = defines.inventory[kind]
  end
  return count_in(e, item, kinds)
end

function M.worn(e)
  local worn = {}
  for _, kind in ipairs(SLOTS) do
    local inv = e.get_inventory(defines.inventory[kind])
    for _, stack in pairs(inv and inv.get_contents() or {}) do
      worn[stack.name] = (worn[stack.name] or 0) + stack.count
    end
  end
  return worn
end

function M.carried(e, item)
  return count_in(e, item, { defines.inventory.character_main }) + M.in_slots(e, item)
end

function M.carries(e, item)
  return M.carried(e, item) > 0
end

function M.for_step(c, item, step)
  local worn = step.arms and M.in_slots(c.entity, item) or 0
  return c.entity.get_main_inventory().get_item_count(item) + worn
end

function M.to_hand(e, item, most)
  local main = e.get_main_inventory()
  for _, kind in ipairs(SLOTS) do
    local inv = e.get_inventory(defines.inventory[kind])
    local count = inv and math.min(most, inv.get_item_count(item)) or 0
    local moved = count > 0 and main.insert({ name = item, count = count }) or 0
    if moved > 0 then
      inv.remove({ name = item, count = moved })
      most = most - moved
    end
  end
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
  return M.first_fill()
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
  return upgrade.keep or 1
end

function M.first_load(c, item)
  if item == M.ARMOUR then
    return M.gear_at(c, item, M.armed(c) and 1 or 0)
  end
  return item == M.AMMO and M.gun_keep(c, M.MAGAZINE_KEEP) or 0
end

function M.rest_had(e)
  local rest = storage.arms_keep and storage.arms_keep.rest
  return rest and rest[e.unit_number]
end

function M.sets_turret(steps)
  for _, step in ipairs(steps or {}) do
    if step.type == "place" and step.entity == M.TURRET then
      return true
    end
  end
  return false
end

function M.held_off(c, off, item)
  if not BackOff.held(off, item) then
    return false
  end
  return not (off[item].rest and M.carried(c.entity, item) < M.first_load(c, item))
end

-- What of the `keep` of `item` her main inventory holds: less what her gun, ammo and armour slots do.
local function in_main(c, item, keep)
  return keep > 0 and math.max(0, keep - M.in_slots(c.entity, item)) or 0
end

-- How many gun turrets companion `c` set down for a fight and has not taken back yet.
local function set_down(c)
  local count = 0
  for _, cid in pairs(clearing_turrets.units()) do
    count = count + ((storage.companions or {})[cid] == c and 1 or 0)
  end
  return count
end

-- What of `item` she set down for a fight and has not taken back: the turrets alone are taken back.
local function away(c, item)
  return item == M.TURRET and set_down(c) or 0
end

-- What the book holds in the hand of `c` for a clearing, by item ({}: nothing).
local function had_by(c)
  return ((storage.arms_keep or {}).in_hand or {})[c.entity.unit_number] or {}
end

function M.note_had(c, item, count)
  local book = storage.arms_keep
  if not book then
    return
  end
  local had = had_by(c)
  had[item] = count + away(c, item)
  book.in_hand = book.in_hand or {}
  book.in_hand[c.entity.unit_number] = had
end

function M.had(c, item)
  local all = had_by(c)[item] or 0
  return all > 0 and math.max(0, all - away(c, item)) or 0
end

function M.keep_had(c)
  for item in pairs(had_by(c)) do
    M.note_had(c, item, math.min(M.had(c, item), M.carried(c.entity, item)))
  end
end

-- The first step of `steps` that loads a gun turret, or nil.
local function fill_of(steps)
  for _, step in ipairs(steps or {}) do
    if step.type == "insert" and step.entity == M.TURRET then
      return step
    end
  end
  return nil
end

-- What of `item` she has for a target to be cleared: what she had of it (had), at most what one asks;
-- none against `steps` that defend the attacked base (kept).
local function for_clearing(c, item, steps)
  local most = Asks.most(c.entity.unit_number, item)
  if most == 0 then
    return 0
  end
  local sets, fill = M.sets_turret(steps), fill_of(steps)
  if M.is_ammo(item) and (sets or fill and fill.empty) then
    return 0
  end
  if (sets or fill) and attack_hot.hot(c.entity.surface.index) then
    return 0
  end
  return math.min(M.had(c, item), most)
end

function M.kept(c, item, steps)
  local keep = 0
  if GEAR[item] then
    keep = M.gear_at(c, item, M.armed(c) and 1 or 0)
  elseif item == M.AMMO then
    keep = M.gun_keep(c, M.MAGAZINE_KEEP) + M.turret_load(c)
  end
  return in_main(c, item, math.max(keep, for_clearing(c, item, steps)))
end

-- Whether the step list `steps` is an arms one (an ensure_item step marked `arms`): what it gathers
-- stays hers -- never one that puts it into a machine.
local function arms_steps(steps)
  local arms = false
  for _, step in ipairs(steps or {}) do
    if step.type == "insert" then
      return false
    end
    arms = arms or step.arms == true
  end
  return arms
end

function M.givable(c, item, free, steps)
  if arms_steps(steps) then
    return free
  end
  local had = M.rest_had(c.entity)
  if had and had[item] and M.sets_turret(steps) then
    return math.max(0, free - in_main(c, item, M.first_load(c, item) + had[item]))
  end
  return math.max(0, free - M.kept(c, item, steps))
end

return M
