-- The read of a nest clearing's plan (factorio-ai docs/combat.md 3.5; commands/nest_clear.lua).
--
-- Why: a clearing's walk that ends in a death is judged from what the mod itself computes -- the
-- nest's parts, their keep-offs, the gather point -- and from what her look reads at a place,
-- never from a second computation outside the mod. What: one read, changing nothing.
--
-- /fac_nest_plan <x> <y> [px py] -> {
--   body = {cid, x, y, run_speed, look_run} (the first member: the plan's keep-offs are hers),
--   live = every enemy structure on the map within LIVE tiles of (x, y): {name, x, y, unit,
--          booked (in the nest book)},
--   why (nest_clear.plan's refusal, nil when none), members, parts ({name, x, y, unit, keep:
--          combat_threat.structure_reach for her body}), gather, base,
--   at = for (px, py): {x, y, structures (each live one within her watch of it: name, unit,
--          distance, keep, inside, owned: the fighting order's, skipped by her look), danger
--          (the in_danger structure there, the fighting order's skipped), danger_all (none skipped)} }
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local nest_clear = require("commands.nest_clear")
local safety = require("commands.nest_safety")

local LIVE = 80 -- tiles round the nest the live structures are read in

local function structures(surface, p, radius)
  return surface.find_entities_filtered({
    position = p,
    radius = radius,
    force = "enemy",
    type = { "turret", "unit-spawner" },
  })
end

local function rows(recs, e)
  local out = {}
  for _, rec in ipairs(recs or {}) do
    local keep = threat.structure_reach(rec.name, e)
    out[#out + 1] = { name = rec.name, x = rec.x, y = rec.y, unit = rec.unit, keep = keep }
  end
  return out
end

local function danger_row(rec)
  return rec and { name = rec.name, x = rec.x, y = rec.y, unit = rec.unit } or nil
end

-- What her look reads at point `p` for her body `e` (module header's `at`).
local function at_point(cid, e, p)
  local owned = nest_clear.fighting(cid) or {}
  local out = { x = p.x, y = p.y, structures = {} }
  for _, s in ipairs(structures(e.surface, p, threat.WATCH)) do
    local distance = u.distance(s.position, p)
    local keep = threat.structure_reach(s.name, e)
    out.structures[#out.structures + 1] = {
      name = s.name,
      unit = s.unit_number,
      distance = distance,
      keep = keep,
      inside = distance <= keep,
      owned = owned[s.unit_number] == true,
    }
  end
  out.danger = danger_row(flight_way.in_danger(e, p, nil, nest_clear.fighting(cid)))
  out.danger_all = danger_row(flight_way.in_danger(e, p))
  return out
end

local function read(x, y, point)
  local first = safety.members()[1]
  if not first then
    return { error = "no companion" }
  end
  local e = first.e
  local body = { cid = first.cid, x = e.position.x, y = e.position.y }
  body.run_speed, body.look_run = threat.run_speed(e), threat.look_run(e)
  local out = { body = body, live = {} }
  for _, s in ipairs(structures(e.surface, { x = x, y = y }, LIVE)) do
    local booked = storage.nest_units and storage.nest_units[s.unit_number] ~= nil
    out.live[#out.live + 1] =
      { name = s.name, x = s.position.x, y = s.position.y, unit = s.unit_number, booked = booked == true }
  end
  local plan, why = nest_clear.plan(x, y)
  out.why = why
  if plan then
    out.members, out.parts = rows(plan.members, e), rows(plan.parts, e)
    out.gather, out.base = plan.gather, plan.base
  end
  out.at = point and at_point(first.cid, e, point) or nil
  return out
end

commands.add_command("fac_nest_plan", nil, function(cmd)
  u.safe_command(function()
    local w = {}
    for word in (cmd.parameter or ""):gmatch("%S+") do
      w[#w + 1] = tonumber(word)
    end
    if not (w[1] and w[2]) or (w[3] ~= nil) ~= (w[4] ~= nil) then
      u.json_response({ error = "usage: /fac_nest_plan <x> <y> [px py]" })
      return
    end
    u.json_response(read(w[1], w[2], w[3] and { x = w[3], y = w[4] } or nil))
  end)
end)
