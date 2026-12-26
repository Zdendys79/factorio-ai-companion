-- A splitter's filter and the side its item leaves on, set as it is placed (factorio-ai game
-- principle P20: a splitter only splits or merges, no priority of any kind is part of a design; the
-- filter splitter stays, parting one item from a mixed belt). A plan piece carries them
-- (build_plan.lua: "splitter"); nothing sets a splitter that stands.

local faults = require("commands.faults")
local give_back = require("commands.give_back")

local M = {}

local SIDES = { left = true, none = true, right = true }

-- The problem of the filter `item`, `sided` whether an output side is set for it, or nil.
local function filter_problem(item, sided)
  if type(item) ~= "string" or not prototypes.item[item] then
    return "splitter filter must be a known item"
  end
  if not sided then
    return "a splitter filter needs an output side (its item goes there)"
  end
  return nil
end

-- The problem of a piece's splitter settings `s` ({output=, filter=}), or nil: the only output
-- side is a filter's, an input side is none of a design's.
function M.problem(entity_name, s)
  if type(s) ~= "table" then
    return "splitter must be a table"
  end
  local proto = prototypes.entity[entity_name]
  if not proto or proto.type ~= "splitter" then
    return entity_name .. " is no splitter"
  end
  if s.input ~= nil and s.input ~= "none" then
    return "a splitter takes no input priority (P20)"
  end
  if s.output ~= nil and not SIDES[s.output] then
    return "splitter output must be left, none or right"
  end
  local sided = s.output ~= nil and s.output ~= "none"
  if s.filter == nil then
    return sided and "a splitter takes no output priority without a filter (P20)" or nil
  end
  return filter_problem(s.filter, sided)
end

-- The name of the splitter's filter item, or nil.
local function filter_name(splitter)
  local f = splitter.splitter_filter
  local n = f and f.name
  return (type(n) == "string" and n) or (n and n.name) or nil
end

-- Set `s` on the splitter and read it back. nil when it holds, else the error (the splitter left
-- as the game took it).
local function set(splitter, s)
  local ok, err = faults.try("splitter_settings", "settings of " .. splitter.name, function()
    if s.filter then
      splitter.splitter_filter = { name = s.filter }
    end
    if s.output then
      splitter.splitter_output_priority = s.output
    end
    local n = filter_name(splitter)
    if (s.output and splitter.splitter_output_priority ~= s.output) or (s.filter and n ~= s.filter) then
      error(
        "read back output=" .. tostring(splitter.splitter_output_priority) .. " filter=" .. tostring(n)
      )
    end
  end)
  return not ok and err or nil
end

-- Set `s` on the placed splitter and read it back. nil when it holds; else the splitter is
-- taken back to `char` (give_back.take_back) and the reason returned, prefixed "splitter not set: ".
function M.apply(placed, s, char)
  local err = set(placed, s)
  if err == nil then
    return nil
  end
  give_back.take_back(placed, char, "splitter settings on " .. placed.name .. " not set")
  return "splitter not set: " .. err
end

return M
