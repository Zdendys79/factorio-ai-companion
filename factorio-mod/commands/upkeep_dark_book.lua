-- The book of a base started again by hand (factorio-ai P4; upkeep_dark_plant.lua decides it).
--
-- Why: the dark plant's judgement and the parts that must hold back meanwhile (the fuel keep: no
-- fuel of hers put away) read one record, without the judgement's own dependencies.
-- What: of(kind, si) -- the record of surface `si` ("dark": its boilers, "coal_gone": its burner
-- coal drills), made when missing: {since = the first tick of the bound, on, began};
-- clear(kind, si) -- that record gone; restarting(si) -- whether either is on.
local M = {}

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
  return record ~= nil and record.on == true
end

-- Whether surface `si`'s base is started again by hand: dark, or its coal gone.
function M.restarting(si)
  return on("dark", si) or on("coal_gone", si)
end

return M
