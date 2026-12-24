-- Why a step failed, in fields beside its words (P28: one problem, one module).
--
-- Why: the words of a refusal are for the log and for people; whoever decides by it -- the upkeep
-- here, the build queue there -- reads these fields, so no change of a sentence changes a decision.
-- What: the constructors of the one record of a cause, and fight_held, asked of it; it is made where the
-- words are made and carried with them by the task's status, its step_errors, its end event and the pole
-- route's status (its one reader: factorio-ai src/rl/step_cause.py). A cause is one of
--   {kind = "fight"}                        fights held the step, in no danger that can be named
--   {kind = "danger", where, place, danger} a danger bars it: `danger` = {x, y, kind}, its centre
--     and what it is (NEST, CAMP, GROUP, WAVE); `place` = {x, y} the step's; `where` = IN_IT (that
--     place lies in it), IN_SIGHT (a camp sees her way or her work there, its hold spent) or ON_WAY
--   {kind = "no_maker", item, count}        nothing standing makes the item
--   {kind = "short", item, count, waited, room} the item is missing (`count` of it); `waited`: a wait
--     for it ran out, or the step may not wait; `room`: she had no room to take it
--   {kind = "collision", item, place, body} the entity `item` does not fit at `place`; `body`: HERS or
--     OTHERS when a character's body alone stands there, nil for the ground's own fault
-- and `need`: what a member lacks for the fight a clearing's judge refused, beside that refusal's words
-- in /fac_clear's reply and beside those of an order's end in its status (its reader:
-- src/rl/clear_refusal.py)
local M = {}

M.NEST, M.CAMP, M.GROUP, M.WAVE = "nest", "camp", "group", "wave"
M.IN_IT, M.IN_SIGHT, M.ON_WAY = "place", "sight", "way"
M.HERS, M.OTHERS = "hers", "other"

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

-- The step at `place` (nil: none) barred `where` by `danger` (M.source's).
function M.danger(where, place, danger)
  return { kind = "danger", where = where, place = spot(place), danger = danger }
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

-- The item she had no room to take (`waited`: the wait for room ran out).
function M.no_room(item, waited)
  return { kind = "short", item = item, room = true, waited = waited }
end

-- Member `member` lacks `item` for a clearing: her share `count`, of which she holds `holds`; `kind`:
-- the refusal's own (the head of its words).
function M.need(kind, member, item, count, holds)
  return { kind = kind, member = member, item = item, count = count, holds = holds }
end

function M.collision(item, place, body)
  return { kind = "collision", item = item, place = spot(place), body = body }
end

-- Whether fights or a danger held the step that ended by `cause` (nil: none known).
function M.fight_held(cause)
  return cause ~= nil and (cause.kind == "fight" or cause.kind == "danger")
end

return M
