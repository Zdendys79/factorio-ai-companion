-- The book of a base started again by hand (factorio-ai P4; upkeep_dark_plant.lua decides it).
--
-- Why: the dark plant's judgement and the parts that must hold back meanwhile (the fuel keep: no
-- fuel of hers put away) read one record, without the judgement's own dependencies.
-- What: of(kind, si) -- the record of surface `si` ("dark": its boilers, "coal_gone": its burner
-- coal drills), made when missing: {since = the first tick of the bound, on, began, hand_failed = fuel
-- could not be got by hand since}; clear(kind, si) -- that record gone; restarting(si) -- whether either is
-- on; note_hand_failed(si), hand_failed(si) -- that mark on the records that are on, and whether one has it.
local M = {}

local KINDS = { "dark", "coal_gone" }

-- The record of `kind` of surface `si`, made when missing.
function M.of(kind, si)
  storage.upkeep[kind] = storage.upkeep[kind] or {}
  storage.upkeep[kind][si] = storage.upkeep[kind][si] or {}
  return storage.upkeep[kind][si]
end

-- The record of `kind` of surface `si` gone (its state ended).
function M.clear(kind, si)
  (storage.upkeep[kind] or {})[si] = nil
end

-- (read only: no record made)
local function on(kind, si)
  local record = ((storage.upkeep or {})[kind] or {})[si]
  return record ~= nil and record.on == true and record or nil
end

-- Whether surface `si`'s base is started again by hand: dark, or its coal gone.
function M.restarting(si)
  return (on("dark", si) or on("coal_gone", si)) ~= nil
end

function M.note_hand_failed(si)
  for _, kind in ipairs(KINDS) do
    local record = on(kind, si)
    if record then
      record.hand_failed = true
    end
  end
end

function M.hand_failed(si)
  for _, kind in ipairs(KINDS) do
    local record = on(kind, si)
    if record and record.hand_failed then
      return true
    end
  end
  return false
end

return M
