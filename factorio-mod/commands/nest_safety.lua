-- Whether the companions clear a seen nest safely together (factorio-ai docs/combat.md 3.5; P28:
-- they destroy the enemies' bases together) -- every number from the prototypes
-- (commands/combat_numbers.lua) and the live structures.
--
-- Why: a nest one gun cannot clear may fall to the group's guns firing together, and one the group
-- cannot clear must not be walked into: the group's guns and ammo are judged together.
-- What:
-- - members(): every companion with a valid character and a known role (combat_threat.ROLES),
--   each {cid, c, e, kit, nums} (kit nil: unarmed);
-- - too_strong(name, nums, health): why one enemy kind kills one gun's holder first (the engage
--   rule for one of it), or nil -- the defence's rule for a single companion;
-- - judge(members, parts, evo, gather, area, starts): why the nest `parts` is not safe for the group now and
--   what the members lack for it (`starts`: an attack about to begin takes its whole kit, fight_kit; one
--   under way the bare fight) -- the whole of it at once: grenades, turrets, repair packs and the
--   magazines of both, of every member (step_cause.need, also) --, or nil,
--   the seconds the fight takes, its worm technique and its backline; the units seen near the nest
--   are those in `area` (nest_gather.nest_area). Safe is all of: every member
--   armed; a nest with a worm among its parts only with a worm technique and its items in hand
--   (commands/nest_technique.lua: circling with her gun, else grenades -- never a gun fight
--   standing in a worm's range, never static turrets: the needs as why, "grenade: ...", "worm:
--   ...", the missing items noted: arms_keep); the units: every unit kind the spawners spawn at the
--   enemy's evolution now or that is seen there, all the nest's defenders or -- with no spawner too --
--   all those seen, of it at once, take the group no lower than its reserve while they are killed one by
--   one -- by the backline's turrets beside its guns
--   (commands/nest_backline.lua: at least three, the fewest that win, none of them destroyed; its
--   needs as why, "turret: ..."), else by the guns alone where they win (P28: turrets make it surer,
--   no attack waits for them; neither wins and the gun turret is neither researched nor held:
--   NO_BACKLINE, the guns' own cause in brackets); the fight's
--   seconds -- each structure at its live max health, each spawner's owned and owned defensive
--   units of its dearest kind, and the units its spawn cooldown at that evolution adds while they
--   fight, and what each structure heals while it is shot -- held by the members' rounds, each at her rate,
--   the backline's magazines of her spots on top; what each takes is asked of her (arms_asks), and the nest
--   waits while the group together lacks it, or one of them her part of the bare fight ("ammo: ...");
--   the rounds they hold beyond that may fill turrets inside the nest
--   (nest_backline_forward.forward); after a lost fight the units, the worms and the seconds count at the
--   strength they proved there (nest_strength), so what lost it wins it no more, and a nest lost as spent is
--   refused, no kit asked, while it is set aside ("spent: ...": nest_strength.set_aside);
-- - research(group, parts, evo, area): the recipes whose research wins the nest `parts` for the group as
--   it is armed now (nest_arms.research; as last judged while a member's gun is empty), nil where it wins
--   without, or no arms win: judge's own fight by the numbers alone, nothing ordered, no ground searched
--   and nothing asked of a member;
-- - fight_seconds(group, parts, evo, strength, technique), rounds_for(m, seconds, loads): that fight's
--   seconds (of a worm fought in goes by `technique` the guns' for what it regrows between them too) and what
--   it takes of one member's rounds;
-- - technique_of(group, parts, evo, near): the technique against the worms of `parts` among the units `near`
--   (nest_crowd.near), or why none covers them and what a member lacks for it; nil with no worm among them;
-- - dry(group, parts, evo, backline, technique): what the fight, should a member's rounds run out in it,
--   teaches (nest_strength.dry_lesson), or nil;
-- - reload_short(group, parts, evo, magazines, technique, shared): whether the group's rounds do not hold the
--   fight with `parts` once its members load `magazines` (cid -> count) more into the backline; second why,
--   in the words of that wait ("ammo: #cid needs ..."), third the need's record (step_cause.need); fourth,
--   when they hold it, each member's magazines beyond her need (cid -> count); `shared`: in the fight, where
--   a member out of rounds gets another's (nest_supply), only what she loads is asked of each;
-- - swarm_damage, group_damage, above_reserve, spare_health, defenders: nest_units_judge's (the
--   clearing's and the fight's other readers);
-- - a refusal for the group's guns, or for a worm no technique covers by her arms, asks for the
--   fewest arms with which the same judge lets them win (nest_arms.lua: "arms: #cid needs N item
--   (gun: ...)", SMG, light, heavy armour, piercing rounds); only locked ones do: its own words, the need's
--   place taken by the research that wins it (step_cause.research); none: "unwinnable: ...", nothing asked.
--   With the arms it names all that the same fight takes of the group so armed (magazines, turrets, ...): one
--   kit gathers the whole; a second refusal, told once the arms were made, came after the crowd outgrew them;
-- - held(m, item): how many of `item` member `m` has for a fight, the one count of it for its judge and for a
--   kit booked: of the turrets those no other task of hers reserved, of the magazines, whatever their kind,
--   as many as her rounds fill of the kind a kit is made of (arms_kept.AMMO), as every need of them is
--   counted -- needs told in the stronger kind in her gun were never met with what is made --, one shot into
--   counted as the item it is: one part-fired magazine asked for a new one;
-- - unarmed(group), ammo_short(group, fight), holds_rounds(group, fight) (whether that is nil),
--   arms_short(group, why, lost, nest, rest), dry_of(group, plain, loads): what the judge of a camp
--   (commands/nest_camp_judge.lua) shares with it.
local nest_book = require("commands.nest_book")
local combat_arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local nest_arms = require("commands.nest_arms")
local ArmsKept = require("commands.arms_kept")
local Asks = require("commands.arms_asks")
local fight_kit = require("commands.fight_kit")
local technique_rule = require("commands.nest_technique")
local units = require("commands.nest_units_judge")
local crowds = require("commands.nest_crowd")
local tools = require("commands.combat_tools")
local backline_rule = require("commands.nest_backline")
local forward_rule = require("commands.nest_backline_forward")
local step_cause = require("commands.step_cause")
local strengths = require("commands.nest_strength")

local M = {}

M.NO_BACKLINE = "backline: no gun turret researched" -- (the refusal's cause: its research)

M.swarm_damage, M.group_damage, M.defenders = units.swarm_damage, units.group_damage, units.defenders
M.above_reserve, M.spare_health = units.above_reserve, units.spare_health

function M.members()
  local out = {}
  for cid, c in pairs(storage.companions or {}) do
    local e = c.entity
    if e and e.valid and threat.role(c) then
      local kit, nums = combat_arms.armed(e)
      out[#out + 1] = { cid = cid, c = c, e = e, kit = kit, nums = nums }
    end
  end
  table.sort(out, function(a, b)
    return a.cid < b.cid
  end)
  return out
end

function M.too_strong(name, nums, health)
  local row = nums.by_name[name]
  if not (row and row.rounds) then
    return "gun: her ammo cannot hurt " .. name
  end
  local seconds = row.rounds / nums.rate
  if seconds * (row.dps or 0) >= health * (1 - threat.RESERVE_SHARE) then
    return string.format("gun: %s kills her first (%.1f s x %.1f/s)", name, seconds, row.dps or 0)
  end
  return nil
end

-- A structure's live max health (evolution raises it), else its kind's (health_of).
local function live_hp(rec, group)
  local entity = nest_book.entity_of(rec.unit)
  return entity and entity.valid and entity.max_health or units.health_of(group, rec.name)
end

-- The backline the units there are fought beside (nest_backline.judge), or nil where the guns win without
-- one (P28: no attack waits for turrets), as they do at once where no spawner sends more; else why the units
-- are too strong: the backline's needs (with them the backline they are for) or cause, or -- with no gun
-- turret to be had -- a refusal naming the backline's research. One the guns win without asks for what it
-- takes only when it is in hand: the fight waits for none of it, so nothing of it is made (P28).
local function units_judged(group, parts, evo, gather, near)
  local lose = units.defenders_why(group, parts, evo, nil, near)
  if not lose then
    if units.defenders(parts) == 0 then
      return nil
    end
    local judged = Asks.apart(group)
    local spare = backline_rule.judge(judged, parts, evo, gather, near)
    Asks.join(group, spare and judged or {})
    return spare
  end
  local backline, why, need, lacking = backline_rule.judge(group, parts, evo, gather, near, true)
  if backline then
    return backline
  end
  return nil, why or string.format("%s (%s)", M.NO_BACKLINE, lose), need, lacking
end

-- The seconds the guns take to kill kind `name` (`hp`: as seconds_to_kill) -- 0 for one they do
-- not hurt (a worm: its technique's seconds count it) --, or nil and why its health is unknown.
local function gun_seconds(group, name, hp)
  local seconds, why = units.seconds_to_kill(group, name, hp)
  if seconds or not why:find("^numbers:") then
    return seconds or 0
  end
  return nil, why
end

-- ... and the structure `rec`, which heals while it is shot (its prototype's healing), or nil and why not.
local function structure_seconds(group, rec)
  local hp = live_hp(rec, group)
  local own, why = gun_seconds(group, rec.name, hp)
  if not own then
    return nil, why
  end
  local healed = (prototypes.entity[rec.name].healing_per_tick or 0) * 60 * own / hp
  if healed >= 1 then
    return nil, "gun: " .. rec.name .. " heals faster than the group hurts it"
  end
  return own / (1 - healed)
end

-- The seconds of the guns for what each worm regrows between the goes of `technique` (nil: none), by unit.
local function regrown_of(technique)
  local out = {}
  for _, worm in ipairs(technique and technique.worms or {}) do
    out[worm.unit] = worm.regrown
  end
  return out
end

-- The seconds of the whole fight (module header) `strength` times over, or nil and why: a structure heals
-- or the spawners spawn faster than the group kills, or a kind's health is unknown.
function M.fight_seconds(group, parts, evo, strength, technique)
  local seconds, respawn, regrown = 0, 0, regrown_of(technique)
  for _, rec in ipairs(parts) do
    local own, why = structure_seconds(group, rec)
    if not own then
      return nil, why
    end
    seconds = seconds + own + (regrown[rec.unit] or 0)
    if rec.type == "unit-spawner" then
      local dearest = 0
      for _, unit in ipairs(units.spawned(rec.name, evo)) do
        local one, unknown = gun_seconds(group, unit, nil)
        if not one then
          return nil, unknown
        end
        dearest = math.max(dearest, one)
      end
      local proto = prototypes.entity[rec.name]
      seconds = seconds + dearest * units.owned_of(proto)
      local ticks = units.cooldown(proto, evo)
      respawn = respawn + (ticks and ticks > 0 and dearest * 60 / ticks or 0)
    end
  end
  -- (the seconds the respawns add each second of the fight: the fight's own length)
  if respawn >= 1 then
    return nil, "gun: the nest spawns faster than the group kills"
  end
  return strength * seconds / (1 - respawn)
end

-- The rounds of member `m` one magazine of a kit is worth to her.
local function rounds_each(m)
  return combat_arms.magazine_rounds(ArmsKept.AMMO, m.kit.ammo)
end

function M.held(m, item)
  if item == ArmsKept.AMMO then
    return m.kit and math.ceil(m.kit.rounds / rounds_each(m)) or 0
  elseif item == ArmsKept.TURRET then
    return backline_rule.free_turrets(m)
  end
  return ArmsKept.carried(m.e, item)
end

-- The rounds of member `m` as her magazines count (M.held).
local function rounds_of(m)
  return M.held(m, ArmsKept.AMMO) * rounds_each(m)
end

-- ... and those of the stronger magazines asked with her arms (nest_arms.short: `coming`).
local function rounds_to_be(m)
  return rounds_of(m) + (m.coming or 0)
end

-- The need of member `m` for `rounds`, but those coming, in the words of a refusal ("ammo: #cid needs N
-- magazines ...") and its record (step_cause.need).
local function ammo_need(m, rounds)
  local text = "ammo: #%d needs %d magazines (%d rounds), holds %d (%d rounds)"
  rounds = rounds - (m.coming or 0)
  local magazines, held = math.ceil(rounds / rounds_each(m)), M.held(m, ArmsKept.AMMO)
  return string.format(text, m.cid, magazines, rounds, held, m.kit.rounds),
    step_cause.need("ammo", m.cid, ArmsKept.AMMO, magazines, held)
end

-- The rounds a fight of `seconds` takes of member `m`: her gun's, and those she loads turrets with (`loads`).
function M.rounds_for(m, seconds, loads)
  return math.ceil(seconds * m.nums.rate) + (loads and loads[m.cid] or 0)
end

-- What the `fight` (ammo_short's) takes of each member's rounds, cid -> rounds, whether `group` holds it --
-- all of it together, and each her part of the bare fight -- and the rounds it has beyond it together.
local function rounds_held(group, fight)
  local needs, kit, together, each = {}, fight.kit or 1, 0, true
  for _, m in ipairs(group) do
    local loads = backline_rule.magazines(fight.backline, m.cid) * m.nums.magazine
    needs[m.cid] = M.rounds_for(m, kit * fight.seconds, fight.loads) + loads
    together = together + rounds_to_be(m) - needs[m.cid]
    local bare = M.rounds_for(m, fight.shared and 0 or fight.seconds, fight.loads) + loads
    each = each and rounds_to_be(m) >= bare
  end
  return needs, each and together >= 0, together
end

function M.holds_rounds(group, fight)
  local _, holds = rounds_held(group, fight)
  return holds
end

-- Why the group's rounds do not hold the `fight` (what it takes of each asked of her: arms_asks), or nil:
-- `seconds` of it, `kit` such fights carried (nil: 1), the magazines of her spots in `backline`, or the
-- rounds she loads turrets with (`loads`: cid -> rounds), on top; `shared`: whose guns fire another's rounds
-- too (reload_short). Second: the records of all who are short of their part (step_cause.need, also).
-- Third: the magazines each may spare (cid -> magazines), no more than the group has beyond its need.
function M.ammo_short(group, fight)
  local needs, holds, beyond = rounds_held(group, fight)
  local why, short, spare = nil, nil, {}
  for _, m in ipairs(group) do
    local need, magazine = needs[m.cid], m.nums.magazine
    spare[m.cid] = math.max(0, math.floor(math.min(rounds_to_be(m) - need, beyond) / magazine))
    beyond = beyond - spare[m.cid] * magazine
    Asks.want(m, ArmsKept.AMMO, math.ceil(need / rounds_each(m)), M.held(m, ArmsKept.AMMO))
    if not holds and rounds_to_be(m) < need then
      local words, record = ammo_need(m, need)
      why, short = why or words, step_cause.also(short, record)
    end
  end
  return why, short, spare
end

-- What a fight of `plain` seconds as reckoned teaches once the group's rounds run out in it: its guns have
-- what the members hold beyond the rounds they load turrets with (`loads`: cid -> rounds).
function M.dry_of(group, plain, loads)
  local brought, rate = 0, 0
  for _, m in ipairs(group) do
    brought, rate = brought + m.kit.rounds - loads[m.cid], rate + m.nums.rate
  end
  return strengths.dry_lesson(brought / rate / plain)
end

function M.dry(group, parts, evo, backline, technique)
  local plain, loads = M.fight_seconds(group, parts, evo, 1, technique), {}
  for _, m in ipairs(group) do
    loads[m.cid] = backline_rule.magazines(backline, m.cid) * m.nums.magazine
  end
  return plain and M.dry_of(group, plain, loads)
end

function M.reload_short(group, parts, evo, magazines, technique, shared)
  local strength = strengths.of(parts, evo)
  local seconds, unwon = M.fight_seconds(group, parts, evo, strength, technique)
  if not seconds then
    return true, unwon
  end
  local loads = {}
  for _, m in ipairs(group) do
    loads[m.cid] = (magazines[m.cid] or 0) * m.nums.magazine
  end
  local short, _, spare = M.ammo_short(group, { seconds = seconds, loads = loads, shared = shared })
  if short then -- (the next order starts with the whole kit: that is what they lack)
    return true, M.ammo_short(group, { seconds = seconds, loads = loads, kit = fight_kit.over(strength) })
  end
  return false, nil, nil, spare
end

-- The refusal `why` that no item changes: the fight asks for none any more (arms_asks.none) -- but one the
-- next order may lift, another gather point or the arc's search carried on (nest_approach).
local function no_item(group, why)
  if not (why:find("^home: ") or why:find("^lure: ") or why:find("carried on)", 1, true)) then
    Asks.none(group)
  end
  return why
end

-- Whether a part of the fight is a worm.
local function has_worm(parts)
  for _, rec in ipairs(parts) do
    if rec.type == "turret" then
      return true
    end
  end
  return false
end

-- A refusal for the group's guns (`why`), a lure a unit's range wins, or for a worm no technique covers, as
-- the arms with which the fight is won (nest_arms.short: `lost(group)`, the same fight judged for a group;
-- `nest`: whose answer is kept; made for them, clearing_kit); `why` with the research that wins it
-- (step_cause.research) where those arms are still locked; "unwinnable: ..." where none win -- but a lure,
-- won from another gather point too; else `why` (no_item). `rest(fighters)`: what the group with those arms
-- in hand still lacks for the fight: whether that fight came to an answer, and the need's record (or nil),
-- told and asked with them -- without an answer the arms alone are, for what it began to count is not told;
-- group.armed: that group, for whose arms the kit is counted (nest_order.book_kit).
function M.arms_short(group, why, lost, nest, rest)
  local lure = why:sub(1, 5) == "lure:"
  local by_arms = why:sub(1, 4) == "gun:" or why:sub(1, 5) == "worm:"
    or (why:sub(1, 9) == "backline:" and why:find("(gun:", 1, true) ~= nil)
    or (lure and why:find("(range ", 1, true) ~= nil) -- (a unit outranges her gun)
  if not by_arms or group.with_arms then -- (with them in hand already: no better ones win it)
    return no_item(group, why)
  end
  local words, short, research, fighters = nest_arms.short(group, why, lost, nest)
  if words then
    fighters.with_arms = true
    local answered, more = rest(fighters)
    if answered then
      group.armed = fighters
      Asks.join(group, fighters)
    end
    return words, step_cause.also(short, more)
  elseif research then
    return no_item(group, why), step_cause.research(research)
  end
  return no_item(group, lure and why or string.format("unwinnable: no arms win it (%s)", why))
end

-- Why the group cannot fight at all (no member, one unarmed), or nil.
function M.unarmed(group)
  if #group == 0 then
    return "no companion"
  end
  for _, m in ipairs(group) do
    if not m.kit then
      return "unarmed: #" .. m.cid
    end
  end
  return nil
end

-- The technique against the worms of `parts` (nest_technique.judge's answers) among the units `near`
-- (nest_crowd.near), or nil where it has none; `starts`: as judge's.
function M.technique_of(group, parts, evo, near, starts)
  if not has_worm(parts) then
    return nil
  end
  local strength = strengths.of_worms(parts, evo)
  return technique_rule.judge(group, parts, function(worm)
    return live_hp(worm, group)
  end, units.at_worms(group, parts, evo, near), strength, starts and fight_kit.over(strength) or 1)
end

-- Why the units of `parts` win against `group` beside as many turrets as it may have (nest_backline.sized),
-- or nil.
local function units_win(group, parts, evo, near)
  if not units.defenders_why(group, parts, evo, nil, near) then
    return nil
  end
  local turret = backline_rule.usable(group) and tools.turret(group[1].e.force, group[1].kit.ammo)
  if not turret then
    return M.NO_BACKLINE
  end
  local count, why = backline_rule.sized(group, parts, evo, turret, near)
  return not count and why or nil
end

-- The judge's fight as nest_arms asks it of a better armed group: why it is lost by the numbers alone, or
-- nil. No ground is searched for the backline (its search runs on over the orders: nest_arc_search); a fight
-- refused for the lure's run (`why`) is won by a gun that reaches farther.
local function lost_by(parts, evo, near, why, range)
  return function(group)
    if why:sub(1, 5) == "lure:" then
      return group[1].nums.range <= range and why or nil
    end
    local technique, uncovered, need = M.technique_of(group, parts, evo, near)
    if uncovered and not need then
      return uncovered
    end
    local _, unwon = M.fight_seconds(group, parts, evo, strengths.of(parts, evo), technique)
    return unwon or units_win(group, parts, evo, near)
  end
end

-- What wins the fight against the nest's worms and units, before any round is counted: the technique, the
-- backline, or why not with every need of it (step_cause.also) and the backline that lacks them.
local function plan_of(group, parts, evo, gather, near)
  local technique, why, need = M.technique_of(group, parts, evo, near, near.kit > 1)
  if why and not need then
    return nil, nil, why
  end
  local backline, unwon, short, lacking = units_judged(group, parts, evo, gather, near)
  if unwon and not short then
    return nil, nil, unwon -- (no kit wins it)
  end
  return technique, backline, why or unwon, step_cause.also(need, short), lacking
end

-- The units at the nest in `area` as the judge counts them (nest_crowd.near), at the strength they proved
-- there (`whole`: they won a fight), and how many such fights the kit is for (`starts`: as judge's).
local function met_of(group, parts, evo, area, starts)
  local surface = group[1].e.surface
  local near = crowds.near(surface, area, parts)
  near.strength, near.whole = strengths.of(parts, evo), strengths.won(evo, surface, area)
  near.kit = starts and fight_kit.over(near.strength) or 1
  return near
end

function M.research(group, parts, evo, area)
  if M.unarmed(group) then
    return nest_arms.research_kept(parts) -- (a gun empty for a moment says nothing of the nest)
  end
  local near, fighters = met_of(group, parts, evo, area), Asks.apart(group)
  local lost = lost_by(parts, evo, near, "", group[1].nums.range)
  local nest = { parts = parts, evo = evo, near = near }
  return lost(fighters) and nest_arms.research(fighters, lost, nest) or nil
end

-- The fight of `group` against `parts`, the units `near` it (met_of's): {seconds, technique, backline, spare}
-- (`spare`: ammo_short's), with `why` and `need` where the members lack something for it -- all of it --, or
-- {unwon = why no item they lack wins it}.
local function fight_of(group, parts, evo, gather, near)
  local technique, backline, why, need, lacking = plan_of(group, parts, evo, gather, near)
  local seconds, unwon
  if need or not why then
    seconds, unwon = M.fight_seconds(group, parts, evo, near.strength, technique)
  end
  if not seconds then
    return { unwon = unwon or why }
  end
  local no_rounds, rounds, spare = M.ammo_short(group,
    { seconds = seconds, backline = backline or lacking, kit = near.kit })
  return { seconds = seconds, technique = technique, backline = backline, spare = spare,
    why = why or no_rounds, need = step_cause.also(need, rounds) }
end

function M.judge(group, parts, evo, gather, area, starts)
  local cannot = M.unarmed(group)
  if cannot then
    return cannot
  end
  local aside = strengths.set_aside(group, parts)
  if aside then
    return no_item(group, aside)
  end
  local near = met_of(group, parts, evo, area, starts)
  local fight = fight_of(group, parts, evo, gather, near)
  local unwon = fight.unwon
  if unwon then
    -- (a lure is won by her gun's range alone: nothing worth keeping)
    local nest = unwon:sub(1, 5) ~= "lure:" and { parts = parts, evo = evo, near = near } or nil
    local lost = lost_by(parts, evo, near, unwon, group[1].nums.range)
    return M.arms_short(group, unwon, lost, nest, function(fighters)
      local armed = fight_of(fighters, parts, evo, gather, near)
      return not armed.unwon, armed.need
    end)
  end
  if fight.why then
    return fight.why, fight.need
  end
  if fight.backline then
    forward_rule.forward(group, parts, fight.backline, fight.spare)
  end
  return nil, fight.seconds, fight.technique, fight.backline
end

return M
