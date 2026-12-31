-- Why a step failed, in fields beside its words (P28: one problem, one module).
--
-- Why: the words of a refusal are for the log and for people; whoever decides by it -- the upkeep
-- here, the build queue there -- reads these fields, so no change of a sentence changes a decision.
-- What: the constructors of the one record of a cause, and fight_held, merely_short and is_unreached, asked
-- of it; it is made where the words are made and carried with them by the task's status, its step_errors,
-- its end event and the pole route's status (its one reader: factorio-ai src/rl/step_cause.py). A cause is
-- one of
--   {kind = "fight"}                        fights held the step, in no danger that can be named
--   {kind = "danger", where, place, danger} a danger bars it: `danger` = {x, y, kind}, its centre
--     and what it is (NEST, CAMP, GROUP, WAVE); `place` = {x, y} the step's; `where` = IN_IT (that
--     place lies in it), IN_SIGHT (a camp sees her way or her work there, its hold spent; `way_only`:
--     her way alone, the place is out of its sight) or ON_WAY
--   {kind = "no_maker", item, count}        nothing standing makes the item
--   {kind = "short", item, count, waited, room} the item is missing (`count` of it); `waited`: a wait
--     for it ran out, or the step may not wait; `room`: she had no room to take it
--   {kind = "collision", item, place, body} the entity `item` does not fit at `place`; `body`: HERS or
--     OTHERS when a character's body alone stands there, nil for the ground's own fault
--   {kind = "carried_off", place}           she reached `place` and was moved out of its reach each time
--   {kind = "unreached", place, left, fault} she never got within reach of `place`: `left` tiles from it
--     (nil: not known); `fault`: what kept her off -- PLACE itself (no route, no stand within reach), a
--     WAYPOINT of her way round to it, the START where she stands shut in --, nil: her time ran out
--   {kind = "gone"}                         the building the step was for does not stand any more
--   {kind = "fuelled"}                      the burner the step was to fuel burns other fuel
--   {kind = "no_chest", item, count}        no chest of ours has room for what she took out of another
-- and `need`: what a member lacks for the fight a clearing's judge refused (`more`: the further needs of
-- the same fight, of every member and item: also), beside that refusal's words
-- in /fac_clear's reply and beside those of an order's end in its status (its reader:
-- src/rl/clear_refusal.py); or, in the same place, `research`: the recipes still locked with which the same
-- judge lets the group win, for a fight no arms at hand win (nest_arms.lua)
local M = {}

M.NEST, M.CAMP, M.GROUP, M.WAVE = "nest", "camp", "group", "wave"
M.IN_IT, M.IN_SIGHT, M.ON_WAY = "place", "sight", "way"
M.HERS, M.OTHERS = "hers", "other"
M.PLACE, M.WAYPOINT, M.START = "place", "waypoint", "start"

local function spot(p)
  return p and { x = p.x, y = p.y } or nil
end

function M.fight()
  return { kind = "fight" }
end

-- The danger `source` (its centre) of the kind `what`, as a cause names it.
function M.source(source, what)
  return { x = source.x, y = source.y, kind = what }
end

-- The step at `place` (nil: none) barred `where` by `danger` (M.source's); `way_only`: only her way there.
function M.danger(where, place, danger, way_only)
  return { kind = "danger", where = where, place = spot(place), danger = danger, way_only = way_only }
end

function M.no_maker(item, count)
  return { kind = "no_maker", item = item, count = count }
end

function M.short(item, count)
  return { kind = "short", item = item, count = count }
end

-- The shortage of a step whose wait for `item` ran out.
function M.waited(item, count)
  return { kind = "short", item = item, count = count, waited = true }
end

-- Whether the step failed for its missing item alone: no failure of hers, over once some of it is there.
function M.merely_short(cause)
  return cause ~= nil and cause.kind == "short" and not cause.room
end

-- The item she had no room to take (`waited`: the wait for room ran out).
function M.no_room(item, waited)
  return { kind = "short", item = item, room = true, waited = waited }
end

-- Member `member` lacks `item` for a clearing: her share `count`, of which she holds `holds`; `kind`:
-- the refusal's own (the head of its words).
function M.need(kind, member, item, count, holds)
  return { kind = kind, member = member, item = item, count = count, holds = holds }
end

-- `need` with `other`, a further need of the same fight, and those beside it (either may be nil).
function M.also(need, other)
  if not (need and other) then
    return need or other
  end
  need.more = need.more or {}
  need.more[#need.more + 1] = other
  for _, further in ipairs(other.more or {}) do
    need.more[#need.more + 1] = further
  end
  other.more = nil
  return need
end

function M.research(items)
  return { kind = "research", items = items }
end

function M.collision(item, place, body)
  return { kind = "collision", item = item, place = spot(place), body = body }
end

-- She came within reach of `place` and did not stay there: no fault of the place.
function M.carried_off(place)
  return { kind = "carried_off", place = spot(place) }
end

function M.unreached(place, left, fault)
  return { kind = "unreached", place = spot(place), left = left, fault = fault }
end

function M.is_unreached(cause)
  return cause ~= nil and cause.kind == "unreached"
end

function M.gone()
  return { kind = "gone" }
end

function M.no_chest(item, count)
  return { kind = "no_chest", item = item, count = count }
end

function M.fuelled()
  return { kind = "fuelled" }
end

-- Whether fights or a danger held the step that ended by `cause` (nil: none known).
function M.fight_held(cause)
  return cause ~= nil and (cause.kind == "fight" or cause.kind == "danger")
end

return M
