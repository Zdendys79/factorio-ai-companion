-- Which labs science packs go into, and how many into each (factorio-ai P8, P22, P23).
--
-- Why: the packs a job of hers made (task_pool_ensure_step) and those that lie over in her bag
-- (upkeep_lab_fill) are for the same labs: one choice, so that the labs work side by side and none of them
-- stands empty beside a full one.
-- What:
-- - open(c, free_of, barred): the labs that take a pack companion `c` holds, an entry {lab, pack, key, own,
--   others, distance} a lab and pack: `own` of that pack and `others` of every other kind in its input,
--   `key` "unit|pack"; free_of(pack) -- how many of it she may give; barred(key) -- whether that lab is left
--   out for that pack. The labs with power, or, while none has any, all of them: a lab without power
--   researches nothing with packs one beside it would burn. A pack is what the lab's prototype takes
--   (lab_inputs: the science packs are plain items, no item type marks them). With them, why a lab that
--   would take them is closed to her (item_sources), or nil;
-- - best(labs, free_of): of these the one that holds the most packs of the other kinds (a kind made by hand
--   joins the kinds an assembler line feeds it), then the fewest of this one, then the nearest, or nil; and
--   how many it gets: as many as level the labs that hold alike;
-- - runs_dry(c, pack): whether a lab with power that takes `pack` of her holds none of it: what she has made
--   is carried now, the first lab's packs as a further one's that comes to stand meanwhile;
-- - deliveries(c, pack, count): the insert steps that bring `count` of `pack` into the labs, none where no
--   lab takes it.
local base_map = require("commands.base_map")
local Sources = require("commands.item_sources")

local M = {}

local function powered_or_all(e)
  local labs, lit = base_map.find({ surface = e.surface, force = e.force, type = "lab" }), {}
  for _, lab in ipairs(labs) do
    lit[#lit + 1] = lab.energy > 0 and lab or nil
  end
  return #lit > 0 and lit or labs
end

-- Whether a lab's input takes another `pack`. Its get_insertable_count ignores the slot each kind has;
-- can_insert knows the slot, but answers only whether any fit, not how many -- the insert then puts in what
-- fits.
local function takes(inv, pack)
  return inv.can_insert({ name = pack, count = 1 })
end

-- The packs a lab's input holds: of `pack`, and of every other kind.
local function packs_in(inv, pack)
  local own, others = 0, 0
  for _, it in pairs(inv.get_contents()) do
    if it.name == pack then
      own = own + it.count
    else
      others = others + it.count
    end
  end
  return own, others
end

local function entry(c, lab, inv, pack, key)
  local own, others = packs_in(inv, pack)
  local at, from = lab.position, c.entity.position
  local distance = (at.x - from.x) ^ 2 + (at.y - from.y) ^ 2
  return { lab = lab, pack = pack, key = key, own = own, others = others, distance = distance }
end

function M.open(c, free_of, barred)
  local labs, closed = {}, nil
  for _, lab in ipairs(powered_or_all(c.entity)) do
    local inv = lab.get_inventory(defines.inventory.lab_input)
    for _, pack in ipairs(lab.prototype.lab_inputs or {}) do
      local key = lab.unit_number .. "|" .. pack
      if free_of(pack) > 0 and takes(inv, pack) and not barred(key) then
        local open, why = Sources.open_place(lab)
        closed = closed or why
        labs[#labs + 1] = open and entry(c, lab, inv, pack, key) or nil
      end
    end
  end
  return labs, closed
end

local function better(a, b)
  if not b then
    return true
  end
  if a.others ~= b.others then
    return a.others > b.others
  end
  if a.own ~= b.own then
    return a.own < b.own
  end
  return a.distance < b.distance
end

-- How many of `free` packs the lab `best` gets: what levels it with those of `labs` that take the same pack
-- beside as many others -- one lab with all of them works alone while the next stands empty.
local function level_share(best, labs, free)
  local n, held = 0, 0
  for _, cand in ipairs(labs) do
    if cand.pack == best.pack and cand.others == best.others then
      n, held = n + 1, held + cand.own
    end
  end
  return math.max(1, math.min(free, math.ceil((held + free) / n) - best.own))
end

function M.best(labs, free_of)
  local best
  for _, cand in ipairs(labs) do
    best = better(cand, best) and cand or best
  end
  return best, best and level_share(best, labs, free_of(best.pack)) or 0
end

function M.runs_dry(c, pack)
  local labs = M.open(c, function(kind)
    return kind == pack and 1 or 0
  end, function()
    return false
  end)
  for _, cand in ipairs(labs) do
    if cand.own == 0 and cand.lab.energy > 0 then
      return true
    end
  end
  return false
end

function M.deliveries(c, pack, count)
  local left, served, steps = count, {}, {}
  local function free_of(kind)
    return kind == pack and left or 0
  end
  local function barred(key)
    return served[key]
  end
  while left > 0 do
    local best, share = M.best(M.open(c, free_of, barred), free_of)
    if not best then
      break
    end
    local at = best.lab.position
    steps[#steps + 1] = { type = "insert", x = at.x, y = at.y, entity = best.lab.name, item = pack,
      count = share, optional = true }
    served[best.key], left = true, left - share
  end
  return steps
end

return M
