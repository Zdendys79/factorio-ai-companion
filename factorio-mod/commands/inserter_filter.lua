-- An inserter's item filter set as it is placed -- one item or several, "a|b|..."
-- (factorio-ai line mining: a line's fuel inserter takes only fuel -- unfiltered, an empty
-- furnace takes iron plates for steel; game rule 110: every fuel). Used by queues_build.lua
-- right after create_entity, before the inserter's first swing (a later tick).

local u = require("commands.init")

local M = {}

-- The items of a filter given as "a|b|..." (one item, or several: a fuel inserter takes
-- coal and wood -- factorio-ai game rule 110), in order.
function M.items(filter)
  local out = {}
  for name in string.gmatch(filter or "", "[^|]+") do
    out[#out + 1] = name
  end
  return out
end

-- Set the filters of `placed` to the items of `item` ("coal" or "coal|wood", M.items -- 2.1:
-- a filter acts only with use_filters) and read them back. nil when it holds; else the
-- inserter is taken back -- its item returned
-- to `char` (spilled beside it when her inventory is full, never lost), logged -- and
-- the reason is returned, prefixed "filter <item> not set: " (factorio-ai
-- build_plan.failed_at_spot blames no site for it).
function M.apply(placed, item, char)
  local ok, err = pcall(function()
    local items = M.items(item)
    -- (no item named: an empty whitelist would move nothing -- a failure)
    if #items == 0 then
      error("no item in the filter '" .. tostring(item) .. "'")
    end
    placed.use_filters = true
    for i, name in ipairs(items) do
      placed.set_filter(i, name)
    end
    -- a filter the game ignored is a failure too
    for i, name in ipairs(items) do
      local f = placed.get_filter(i)
      local n = f and f.name
      n = (type(n) == "string" and n) or (n and n.name)
      if not placed.use_filters or n ~= name then
        error(
          "read back use_filters=" .. tostring(placed.use_filters) .. " filter " .. i .. "=" .. tostring(n)
        )
      end
    end
  end)
  if ok then
    return nil
  end
  -- an unfiltered inserter must not stay: it would feed plates into an empty furnace
  local name, surf = placed.name, placed.surface
  local at = { x = placed.position.x, y = placed.position.y }
  placed.destroy()
  local back = char.insert({ name = name, count = 1 })
  if back < 1 then
    surf.spill_item_stack({
      position = at,
      stack = { name = name, count = 1 },
      allow_belts = false,
      use_start_position_on_failure = true,
    })
  end
  u.log_error(
    "build queue: filter "
      .. item
      .. " on "
      .. name
      .. " failed: "
      .. tostring(err)
      .. " -- taken back (item returned: "
      .. back
      .. ")",
    "build_queue"
  )
  return "filter " .. item .. " not set: " .. tostring(err)
end

return M
