-- A splitter's priorities and filter set as it is placed (factorio-ai game rule 96: a
-- production's next machine first with the overflow onto the main belt, a sorter line's
-- filter splitter, a surplus chest's belt drained first). Used by queues_build.lua right
-- after create_entity; a plan piece carries them (build_plan.lua: "splitter").

local u = require("commands.init")

local M = {}

local SIDES = { left = true, none = true, right = true }

-- The problem of a piece's splitter settings `s` ({input=, output=, filter=}), or nil.
function M.problem(entity_name, s)
  if type(s) ~= "table" then
    return "splitter must be a table"
  end
  local proto = prototypes.entity[entity_name]
  if not proto or proto.type ~= "splitter" then
    return entity_name .. " is no splitter"
  end
  if s.input ~= nil and not SIDES[s.input] then
    return "splitter input must be left, none or right"
  end
  if s.output ~= nil and not SIDES[s.output] then
    return "splitter output must be left, none or right"
  end
  if s.filter ~= nil and (type(s.filter) ~= "string" or not prototypes.item[s.filter]) then
    return "splitter filter must be a known item"
  end
  if s.filter ~= nil and (s.output == nil or s.output == "none") then
    return "a splitter filter needs an output side (its item goes there)"
  end
  return nil
end

-- The name of the splitter's filter item, or nil.
function M.filter_name(splitter)
  local f = splitter.splitter_filter
  local n = f and f.name
  return (type(n) == "string" and n) or (n and n.name) or nil
end

-- Set `s` on the splitter and read it back (s.filter false clears the filter). nil when it
-- holds, else the error (the splitter left as the game took it).
function M.set(splitter, s)
  local ok, err = pcall(function()
    if s.filter == false then
      splitter.splitter_filter = nil
    elseif s.filter then
      splitter.splitter_filter = { name = s.filter }
    end
    if s.input then
      splitter.splitter_input_priority = s.input
    end
    if s.output then
      splitter.splitter_output_priority = s.output
    end
    local n = M.filter_name(splitter)
    if
      (s.input and splitter.splitter_input_priority ~= s.input)
      or (s.output and splitter.splitter_output_priority ~= s.output)
      or (s.filter and n ~= s.filter)
      or (s.filter == false and n ~= nil)
    then
      error(
        "read back input="
          .. tostring(splitter.splitter_input_priority)
          .. " output="
          .. tostring(splitter.splitter_output_priority)
          .. " filter="
          .. tostring(n)
      )
    end
  end)
  if ok then
    return nil
  end
  return tostring(err)
end

-- The splitters whose settings a build set on purpose (a sorter's filter, a priority), by unit
-- number (storage.splitters_on_purpose; made on first use, so an older save has none): no later
-- command changes them (commands/splitter_set.lua).
local function on_purpose()
  storage.splitters_on_purpose = storage.splitters_on_purpose or {}
  return storage.splitters_on_purpose
end

-- Note `splitter` as set on purpose when `s` sets a filter or a priority (a gone splitter's
-- record stays: unit numbers are never used again).
function M.note_on_purpose(splitter, s)
  local set = s.filter or (s.input and s.input ~= "none") or (s.output and s.output ~= "none")
  if set and splitter.unit_number then
    on_purpose()[splitter.unit_number] = true
  end
end

-- Whether a build set `splitter`'s settings on purpose.
function M.set_on_purpose(splitter)
  return splitter.unit_number ~= nil and on_purpose()[splitter.unit_number] == true
end

-- Set `s` on the placed splitter and read it back. nil when it holds; else the splitter is
-- taken back -- its item returned to `char` (spilled beside it when her inventory is full,
-- never lost), logged -- and the reason returned, prefixed "splitter not set: ".
function M.apply(placed, s, char)
  local err = M.set(placed, s)
  if err == nil then
    M.note_on_purpose(placed, s)
    return nil
  end
  local name, surf = placed.name, placed.surface
  local at = { x = placed.position.x, y = placed.position.y }
  placed.destroy()
  local back = char.insert { name = name, count = 1 }
  if back < 1 then
    surf.spill_item_stack {
      position = at,
      stack = { name = name, count = 1 },
      allow_belts = false,
      use_start_position_on_failure = true,
    }
  end
  u.log_error(
    "build queue: splitter settings on "
      .. name
      .. " failed: "
      .. tostring(err)
      .. " -- taken back (item returned: "
      .. back
      .. ")",
    "build_queue"
  )
  return "splitter not set: " .. tostring(err)
end

return M
