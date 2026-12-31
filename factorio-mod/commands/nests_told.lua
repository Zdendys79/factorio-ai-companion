-- What the controller is told of the enemies' places seen (factorio-ai docs/combat.md 3.5 and 3.7; P28).
--
-- Why: the controller picks what the companions clear next, and when; it knows of the map only what the
-- books here hold. The nests (commands/nest_book.lua), the waves they sent (commands/nest_waves.lua) and the
-- camps (commands/roam_book.lua) are three books that must not know one another: they are put together where
-- they are told.
-- What: /fac_nests [surface_index] -> {structures, nests = nest_book.nests' rows, each with waves (how many
--   it was seen to send at the base: nest_waves.sent), parts (each structure's {x, y, danger}: together the
--   nest's danger, as nest_book.danger_among tests it) and unseen (the ground beside its structures nobody
--   saw, where more of it may stand: look_stand.beside) and research (of a nest with worms, while the grenade
--   is not researched: the recipes whose research wins it, nest_safety.research -- the controller researches
--   ahead of an order it may not give yet), camps = roam_book.camps' rows, each with in_base (a
--   building of the base in its danger, base_map.ours_at), camps_gone = the ids of the camps destroyed
--   lately (roam_book.gone), stranded = the members stranded out of the base (combat_stranded.lua: {cid,
--   since, bound, x, y, name of the structure barring her way home, walking: past its bound the hold is over,
--   her least exposed way home taken})}
local u = require("commands.init")
local base_map = require("commands.base_map")
local cleared_tally = require("commands.cleared_tally")
local gathering = require("commands.nest_gather")
local numbers = require("commands.combat_numbers")
local look_stand = require("commands.look_stand")
local nest_book = require("commands.nest_book")
local nest_waves = require("commands.nest_waves")
local safety = require("commands.nest_safety")
local tools = require("commands.combat_tools")
local roam_book = require("commands.roam_book")

-- Each of a nest's `records` as {x, y, danger}.
local function parts_told(records)
  local told = {}
  for i, rec in ipairs(records) do
    told[i] = { x = rec.x, y = rec.y, danger = numbers.danger(rec.name) }
  end
  return told
end

-- The companions who would fight at a nest with worms on `surface`, or nil: nobody is at war there, or they
-- have the grenade.
local function without_grenades(surface)
  local group = safety.members()
  if #group == 0 or surface.peaceful_mode or tools.usable(group, tools.GRENADE) then
    return nil
  end
  return group
end

-- The nests of surface `si` as the header tells them, and how many structures are booked.
local function nests_told(si)
  local nests, count, parts = nest_book.nests(si)
  local surface = game.surfaces[si]
  local group = #nests > 0 and without_grenades(surface)
  local evo = group and game.forces.enemy.get_evolution_factor(surface)
  for _, nest in ipairs(nests) do
    nest.waves, nest.parts = nest_waves.sent(si, parts[nest]), parts_told(parts[nest])
    nest.unseen = look_stand.beside(surface, parts[nest], nest_book.NEST_GAP, cleared_tally.CENTRE)
    if group and nest.worms > 0 then
      local living = gathering.parts_of(group[1].e, parts[nest])
      nest.research = safety.research(group, living, evo, gathering.nest_area(living, nest.x, nest.y))
    end
  end
  return nests, count
end

-- The camps of surface `si`, each told whether it sits in the base.
local function camps_told(si)
  local camps, surface = roam_book.camps(si), game.surfaces[si]
  for _, camp in ipairs(camps) do
    camp.in_base = surface ~= nil and base_map.ours_at(surface, camp, camp.radius)
  end
  return camps
end

-- The members stranded out of the base (storage.combat_stranded, owned by commands/combat_stranded.lua), each
-- living one's record without her way points.
local function stranded()
  local list = {}
  for cid, rec in pairs(storage.combat_stranded or {}) do
    if u.body(cid) then
      local at = { cid = cid, since = rec.since, bound = rec.bound, walking = rec.over == true }
      at.x, at.y, at.name = rec.x, rec.y, rec.name
      list[#list + 1] = at
    end
  end
  table.sort(list, function(a, b)
    return a.cid < b.cid
  end)
  return list
end

commands.add_command("fac_nests", nil, function(cmd)
  u.safe_command(function()
    local si = tonumber(u.words(cmd.parameter)[1]) or 1
    local nests, count = nests_told(si)
    u.json_response({
      surface = si,
      structures = count,
      nests = nests,
      camps = camps_told(si),
      camps_gone = roam_book.gone(si),
      stranded = stranded(),
    })
  end)
end)
