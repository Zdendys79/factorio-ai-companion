-- The one record of a companion's home call, for every caller (factorio-ai docs/combat.md 3.6;
-- P28: the helpers come home to guard the base; B2: every hold is bounded).
--
-- Why: a member called home -- by the mod's own recall (a step refused with no way round a seen
-- nest's keep-off, a clearing ended unfinished out there), by her guard's duty (a camp or a wave
-- at the base, her charting bound home) or by the controller -- walks home the same way
-- (commands/combat_defend.lua's home goal; with no safe way, the bounded stranding of
-- commands/combat_stranded.lua), her flights lead towards home (commands/combat_flight.lua's
-- homeward flight), and every such call has one bound: kept in separate records, each caller's
-- call began anew with every new text, a guard's and the controller's had none.
-- What:
-- - book(cid, why, kind, at): caller `kind` ("recall" -- the default --, "guard" or "controller")
--   calls `cid` home (`why` its cause; `at` where she stood, or nil): the one record made at the
--   first call ({why, kind, x, y, since} of that call), each caller noted in it once;
-- - stands(cid), kind(cid), why(cid), called_by(cid, kind): whether a call stands, the first
--   caller's kind and cause, whether `kind` calls her;
-- - since(cid): its first tick -- its one bound counts from it (combat_stranded.overdue), the time a
--   clearing owned her not counted (pause); a record of an older version gets it at its first read;
-- - pause(cid, on): her call's clock stopped while a clearing owns her (commands/combat_errand.lua)
--   and run on after it (since moved on by the time it stood);
-- - away(cid): whether she is called home and not there yet, or stranded (commands/combat_stranded.lua's
--   record): a step refused for its way is then passed over and kept, not failed, and she takes no
--   partner's task (task_pool_dispatch, team);
-- - clear(cid, kind): caller `kind` ends its own call (the controller's off, the guard's danger
--   gone, the mod's on a map with no fight) -- the record ends with its last caller; `kind` nil:
--   she is home -- every call ends but the controller's, kept until he ends it, answered (home:
--   she is not away; a new caller's call makes her away again) and its trip begun anew (since now).
-- Her walk home holds her pool steps as any walk does; while she has no walk (a stranding's hold)
-- steps with a clear way go on. A helper called home gets a new team task only with no other
-- helper standing, and an idle partner takes her tasks not started (commands/team.lua).
-- storage.home_recall[cid] = {kind, why, x, y, since, paused, home, callers = {[kind] = why}}; an
-- older save's storage.combat_home_call[cid] = true becomes the controller's caller at the first read.
local M = {}

local CONTROLLER_WHY = "the controller's call"

-- The calls by companion id (an older save's controller calls taken in).
local function records()
  storage.home_recall = storage.home_recall or {}
  local old = storage.combat_home_call
  if old then
    storage.combat_home_call = nil
    for cid in pairs(old) do
      M.book(cid, CONTROLLER_WHY, "controller")
    end
  end
  return storage.home_recall
end

function M.book(cid, why, kind, at)
  kind = kind or "recall"
  local rec = records()[cid]
  if not rec then
    rec = { kind = kind, why = why, x = at and at.x, y = at and at.y, since = game.tick, callers = {} }
    records()[cid] = rec
  end
  rec.callers = rec.callers or { [rec.kind or "recall"] = rec.why }
  rec.callers[kind] = rec.callers[kind] or why
  rec.home = nil
end

-- The record of `cid`, or nil.
local function record(cid)
  return records()[cid]
end

function M.stands(cid)
  return record(cid) ~= nil
end

function M.kind(cid)
  local rec = record(cid)
  return rec and (rec.kind or "recall") or nil
end

function M.why(cid)
  local rec = record(cid)
  return rec and rec.why or nil
end

function M.called_by(cid, kind)
  local rec = record(cid)
  return rec ~= nil and (rec.callers or { [rec.kind or "recall"] = true })[kind] ~= nil
end

function M.since(cid)
  local rec = record(cid)
  if rec and not rec.since then
    rec.since = game.tick
  end
  return rec and (rec.paused and rec.since + game.tick - rec.paused or rec.since) or nil
end

function M.pause(cid, on)
  local rec = record(cid)
  if not rec then
    return
  elseif on and not rec.paused then
    rec.paused = game.tick
  elseif not on and rec.paused then
    rec.since, rec.paused = (rec.since or game.tick) + game.tick - rec.paused, nil
  end
end

function M.away(cid)
  local rec, stranded = record(cid), storage.combat_stranded
  return (rec ~= nil and not rec.home) or (stranded ~= nil and stranded[cid] ~= nil)
end

function M.clear(cid, kind)
  local rec = record(cid)
  if not rec then
    return
  end
  local callers = rec.callers or { [rec.kind or "recall"] = rec.why }
  if kind then
    callers[kind] = nil
  else
    callers = { controller = callers.controller }
  end
  if next(callers) == nil then
    storage.home_recall[cid] = nil
  elseif kind == nil or rec.kind == kind then -- (the controller's call stays: its trip from here)
    local first = next(callers)
    rec.kind, rec.why, rec.callers = first, callers[first], callers
    rec.since, rec.paused, rec.home = game.tick, nil, kind == nil or nil
  else
    rec.callers = callers
  end
end

return M
