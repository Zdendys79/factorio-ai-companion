-- Her hand crafting as the hand-craft rule rules it (factorio-ai P3; docs/
-- production_for_every_item.md, "Hand-craft policy").
--
-- Why: a product is crafted by hand only while no production of it can stand; once one can,
-- it is built first, and once it stands its hand crafting ends (Zdendys, P3). Python computes
-- the rule's verdicts (factorio-ai src/rl/hand_craft_rule.py: it knows which productions stand
-- and which the plan can build) and tells them here; the mod reads them and keeps no copy of
-- the rule. Python must KNOW where a production falls short (Zdendys: "mod mu rekne, kdyz si
-- musel stavet neco v ruce, protoze je vyroba slaba").
--
-- What:
-- - reason(force, item): why a hand craft of `item` is no shortfall -- "free" (no production
--   of it can stand yet, or one of P3's exceptions: not in Python's verdicts), "build_first"
--   (its production can stand and is built first: from the stores first, crafted only for a
--   need due now, never for stock; Python gives its production priority), "waits" (combat
--   ammo made of a plate with no living maker: taken from the stores only, never crafted but as
--   her gun's magazines and the first load of an empty turret -- factorio-ai
--   src/rl/ammo_wait.py) -- or nil: its production stands, the craft
--   makes up its shortfall;
-- - kept(item): how many of the plate `item` with no living maker the restart of one takes (0: none) --
--   what is there beyond them is her gun's and the empty turrets' (arms_at_hand);
-- - note(item, pieces, why): a hand craft booked -- a shortfall (why nil, logged
--   [HAND_SHORT], at most once per LOG_TICKS per item) or a far one ("far": the store
--   holding it lay beyond FAR_DIST and she needed at most FAR_MAX pieces -- the walk
--   costs more than the craft); kept per item as the pieces so far and the tick of the
--   last (and of the last log line), for /fac_upkeep's status (status());
-- - is_far(deficit, dist): whether a shortfall that small is crafted rather than
--   fetched from a place that far;
-- - refusal(item): the error of a manual tick-based craft (/fac_item_craft_start: it takes
--   nothing from the stores) of a product the rule does not leave free;
-- - /fac_craft_rule <json>: Python's verdicts {[item] = "build_first" | "stands" | "waits", or the count
--   kept of a plate (kept)}, each item a prototype of the game.
local u = require("commands.init")

local M = {}

M.FAR_MAX = 5 -- pieces: a shortfall this small ...
M.FAR_DIST = 50 -- tiles: ... whose nearest store lies farther is crafted on the spot
M.LOG_TICKS = 3600 -- a shortfall of an item logged at most this often
-- the verdicts Python tells (src/rl/hand_craft_rule.py's BUILD_FIRST, STANDS)
local VERDICTS = { build_first = true, stands = true, waits = true }

-- storage.hand_policy = {rule = {[item] = verdict}, kept = {[item] = count}, short = {[item] = {pieces, tick,
--   logged_tick, logged_pieces}}, far = {[item] = {pieces, tick}}}; created on first use
--   (an entry without the logged fields logs at its next craft)
local function book()
  storage.hand_policy = storage.hand_policy or {}
  local b = storage.hand_policy
  b.rule = b.rule or {}
  b.kept = b.kept or {}
  b.short = b.short or {}
  b.far = b.far or {}
  return b
end

-- Why a hand craft of `item` is no shortfall, or nil (module header).
function M.reason(item)
  local verdict = book().rule[item]
  if verdict == nil then
    return "free"
  end
  if verdict == "build_first" or verdict == "waits" then
    return verdict
  end
  return nil
end

function M.kept(item)
  return book().kept[item] or 0
end

-- The refusal of a hand craft of `item` the rule does not leave free (module header).
function M.refusal(item)
  local verdict = book().rule[item]
  if verdict == "waits" then
    return "hand-craft rule (P3): " .. item .. " waits -- its last plates restart their dead maker first"
  end
  return "hand-craft rule (P3): the production of "
    .. item
    .. (verdict == "stands" and " stands -- take it from its stores" or " is built first")
end

-- Whether a shortfall of `deficit` pieces is crafted rather than fetched from a place
-- `dist` tiles away (module header).
function M.is_far(deficit, dist)
  return deficit <= M.FAR_MAX and dist > M.FAR_DIST
end

-- Log a shortfall craft: one line per item per LOG_TICKS with the pieces since the last
-- (each craft its own line flooded the log).
-- @param item string the item
-- @param e table its book entry (mutated: logged_tick, logged_pieces)
local function log_short(item, e)
  local last = e.logged_tick
  if last == nil or game.tick - last >= M.LOG_TICKS then
    log(
      "[ai-companion] [HAND_SHORT] "
        .. (e.pieces - (e.logged_pieces or 0))
        .. " "
        .. item
        .. " made by hand: no store held it -- its production is short or "
        .. "missing ("
        .. e.pieces
        .. " so far)"
    )
    e.logged_tick, e.logged_pieces = game.tick, e.pieces
  end
end

-- A hand craft of `pieces` of `item` booked (module header): why nil -- a shortfall,
-- "far" -- a far one; any other why ("far-part": its ingredients; "free", "build_first",
-- ...) books nothing.
function M.note(item, pieces, why)
  if not item or (pieces or 0) < 1 or (why ~= nil and why ~= "far") then
    return
  end
  local b = book()
  local shelf = (why == "far" and b.far) or b.short
  local e = shelf[item] or { pieces = 0 }
  local again = math.min(pieces, e.cancelled or 0)
  e.cancelled = (e.cancelled or 0) - again
  e.pieces = e.pieces + pieces - again
  e.tick = game.tick
  shelf[item] = e
  if why == nil then
    log_short(item, e)
  end
end

-- `pieces` of a craft of `item` noted with `why` cancelled before they were made: the next craft of it notes
-- that many less (the count never falls: Python reads its rise).
function M.unnote(item, pieces, why)
  local e = (why == nil and book().short or why == "far" and book().far or {})[item]
  if e then
    e.cancelled = (e.cancelled or 0) + pieces
  end
end

-- The policy for the /fac_upkeep status: {rule, short, far} (the verdicts held and the
-- books as in book(): the pieces so far per item and the tick of the last).
function M.status()
  local b = book()
  return { rule = b.rule, short = b.short, far = b.far }
end

-- Whether `value` is a count of a plate kept for its restart (kept).
local function is_count(value)
  return type(value) == "number" and value >= 0
end

-- /fac_craft_rule <json>: Python's verdicts (module header), the whole table each time; an
-- unknown verdict is refused. Replies {rule = count held}.
commands.add_command("fac_craft_rule", nil, function(cmd)
  u.safe_command(function()
    local table_in = u.json_param(cmd.parameter, "fac_craft_rule")
    if not table_in then
      return
    end
    local rule, kept, count = {}, {}, 0
    for item, verdict in pairs(table_in) do
      local is_known = VERDICTS[verdict] or is_count(verdict)
      if type(item) ~= "string" or not prototypes.item[item] or not is_known then
        u.error_response("no item or bad verdict: " .. tostring(item), "fac_craft_rule")
        return
      end
      local shelf = is_count(verdict) and kept or rule
      shelf[item] = verdict
      count = count + 1
    end
    local b = book()
    b.rule, b.kept = rule, kept
    u.json_response({ rule = count })
  end)
end)

return M
