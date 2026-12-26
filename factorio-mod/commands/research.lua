-- AI Companion v0.7.0 - Research commands
local u = require("commands.init")
local enemies = require("commands.enemies")

commands.add_command("fac_research_get", nil, function(cmd)
  u.safe_command(function()
    local id, c = u.find_companion(cmd.parameter)
    if not id then
      u.not_found()
      return
    end
    local force = c.entity.force
    local current = force.current_research
        and { name = force.current_research.name, progress = force.research_progress }
      or nil
    local available = {}
    for name, tech in pairs(force.technologies) do
      if not tech.researched and tech.enabled then
        local can = true
        for _, p in pairs(tech.prerequisites) do
          if not p.researched then
            can = false
            break
          end
        end
        if can then
          local ings = {}
          for _, ing in pairs(tech.research_unit_ingredients) do
            ings[#ings + 1] = ing.name
          end
          available[#available + 1] = { name = name, units = tech.research_unit_count, ingredients = ings }
        end
      end
    end
    table.sort(available, function(a, b)
      return a.units < b.units
    end)
    if #available > 30 then
      local t = {}
      for i = 1, 30 do
        t[i] = available[i]
      end
      available = t
    end
    u.json_response({ id = id, current = current, available = available, count = #available })
  end)
end)

commands.add_command("fac_research_progress", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s*(%S*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local force = c.entity.force
    local tech_name = args[2] ~= "" and args[2] or (force.current_research and force.current_research.name)
    if not tech_name then
      u.json_response({ id = id, researching = nil })
      return
    end
    local tech = force.technologies[tech_name]
    if not tech then
      u.json_response({ id = id, error = "Not found" })
      return
    end
    if tech.researched then
      u.json_response({ id = id, tech = tech_name, done = true })
      return
    end
    local is_cur = force.current_research and force.current_research.name == tech_name
    local prog = is_cur and force.research_progress or 0
    u.json_response({
      id = id,
      tech = tech_name,
      progress = prog,
      remaining = math.ceil(tech.research_unit_count * (1 - prog)),
    })
  end)
end)

-- Why the technology `name` cannot stand in a research queue that holds the technologies `ahead`
-- (name -> true) before it, or nil: it can.
local function unqueueable(force, name, ahead)
  local tech = force.technologies[name]
  if not tech then
    return "Not found"
  end
  if tech.researched then
    return "Already done"
  end
  for _, p in pairs(tech.prerequisites) do
    if not (p.researched or ahead[p.name]) then
      return "Missing: " .. p.name
    end
  end
  return nil
end

-- Why: research never stands still (factorio-ai P23), so the labs must have their next technology the tick
-- one ends, not only once the controller's next cycle has set it. What: /fac_research_set <id> <technology>
-- [<technology> ...] -- the first made the current research, the others the rest of the force's research
-- queue in their order; nothing else stays in it (a technology left off keeps its progress).
-- -> {researching, left = {name = why it is not in the queue}} or {error}: the first one cannot be
-- researched.
commands.add_command("fac_research_set", nil, function(cmd)
  u.safe_command(function()
    enemies.note_decision()
    local words = u.words(cmd.parameter)
    local id, c = u.find_companion(words[1] or "")
    if not id then
      u.not_found()
      return
    end
    local force, first = c.entity.force, words[2] or ""
    local refused = unqueueable(force, first, {})
    if refused then
      u.json_response({ id = id, error = refused })
      return
    end
    local queue, ahead, left = { first }, { [first] = true }, {}
    for i = 3, #words do
      local name = words[i]
      left[name] = unqueueable(force, name, ahead)
      if not (left[name] or ahead[name]) then
        queue[#queue + 1], ahead[name] = name, true
      end
    end
    force.research_queue = queue
    local cur = force.current_research
    if cur and cur.name == first then
      u.json_response({ id = id, researching = first, left = left })
    else
      u.json_response({ id = id, error = "Failed: current " .. (cur and cur.name or "none") })
    end
  end)
end)

-- an item's produced and consumed totals over every quality a game can have: a lab burns packs
-- of any quality, and the statistics count each quality apart (LuaFlowStatistics,
-- ItemWithQualityID); a hidden quality (the engine's "quality-unknown") holds no items
local function quality_totals(stats, item)
  local produced, consumed = 0, 0
  for name, quality in pairs(prototypes.quality) do
    if not quality.hidden then
      local id = { name = item, quality = name }
      produced = produced + stats.get_input_count(id)
      consumed = consumed + stats.get_output_count(id)
    end
  end
  return { produced = produced, consumed = consumed }
end

-- Why: P23 measures each pack kind's flow from the packs the labs burnt; the game keeps that count
-- itself in the force's item production statistics. What: /fac_research_packs_used <id>
-- <item> ... -- read-only, for each named item its totals on the companion's surface:
-- "produced" (the statistics' input side) and "consumed" (the output side: "the item production
-- GUI shows consumption on the right, thus output describes the item consumption numbers"),
-- every quality summed.
commands.add_command("fac_research_packs_used", nil, function(cmd)
  u.safe_command(function()
    local words = u.words(cmd.parameter)
    local id, c = u.find_companion(words[1] or "")
    if not id then
      u.not_found()
      return
    end
    local stats = c.entity.force.get_item_production_statistics(c.entity.surface)
    local packs = {}
    for i = 2, #words do
      local item = words[i]
      if not prototypes.item[item] then
        u.error_response("Unknown item: " .. item, "research")
        return
      end
      packs[item] = quality_totals(stats, item)
    end
    u.json_response({ id = id, tick = game.tick, packs = packs })
  end)
end)
