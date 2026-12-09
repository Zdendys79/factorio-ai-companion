-- /fac_inserter_wire <cid> <ix> <iy> <tx> <ty> <signal> <comparator> <constant> -- joins the inserter at
-- (ix, iy) to the entity at (tx, ty) by a GREEN circuit wire and makes the inserter work only while
-- `signal` <comparator> <constant> holds on what that entity's circuit connector reads (a chest: its
-- contents). `signal`: "everything", "anything", "each" (the game's three wildcards) or an item name;
-- comparator: one of < > = <= >= != (ASCII; the game reads <= >= != back as one character).
-- Why (factorio-ai docs/power_plant_blueprint.md, docs/sushi_mall.md): a boiler's belt inserter works only
-- while the plant's fuel chest is empty (his blueprint), a mall inserter only while the belt holds fewer than
-- N of an item. Measured live (factorio-ai scripts/probe_inserter_circuit_gate_2026_12_05.py, 2.1.26): a
-- burner inserter takes the wire and the condition; "everything < 1" enables it while the chest is empty and
-- disables it with one item in; "anything < 1" stays DISABLED on an empty chest (no signal at all).
-- A transport belt as the target is set to read the contents of its whole belt (hold), so the condition
-- counts an item on the entire belt line (the sushi belt's limit).
-- Reply {id, wired, entity, target, target_position, condition} or {error}. Her inserter's earlier green
-- wires are taken off first. The nearest inserter and target are taken (not
-- the first of a radius query); both must stand within her reach.
local u = require("commands.init")

local WILD = { everything = "signal-everything", anything = "signal-anything", each = "signal-each" }
-- the ASCII spelling asked for -> what the game reads back (it stores <=, >=, != as one character)
local COMPARATORS = {
  ["<"] = "<",
  [">"] = ">",
  ["="] = "=",
  ["<="] = "\226\137\164",
  [">="] = "\226\137\165",
  ["!="] = "\226\137\160",
}

-- Entity types that are never a wire's target (ore under a chest, her body, items on the ground).
local NOT_TARGET = {
  resource = true,
  character = true,
  ["item-entity"] = true,
  ["entity-ghost"] = true,
  corpse = true,
  ["tile-ghost"] = true,
}

-- Targets that take a wire but send no contents.
local NO_CONTENTS = { splitter = true, loader = true, ["loader-1x1"] = true }

local function nearest(surface, x, y, filter, skip)
  filter.position = { x = x, y = y }
  filter.radius = 1
  local best, bd = nil, 1e18
  for _, e in ipairs(surface.find_entities_filtered(filter)) do
    if e.valid and e ~= skip and not NOT_TARGET[e.type] then
      local d = (e.position.x - x) ^ 2 + (e.position.y - y) ^ 2
      if d < bd then
        bd, best = d, e
      end
    end
  end
  return best
end

-- The signal id of `name`: a wildcard (virtual), else an item.
local function signal_id(name)
  if WILD[name] then
    return { type = "virtual", name = WILD[name] }
  end
  if prototypes.item[name] then
    return { type = "item", name = name }
  end
  return nil
end

-- The signal id of `signal`, after `comparator` and `signal` are checked; nil (the error
-- replied) when either is unknown.
local function checked_signal(signal, comparator)
  if not COMPARATORS[comparator] then
    u.error_response("Unknown comparator " .. comparator)
    return nil
  end
  local sid = signal_id(signal)
  if not sid then
    u.error_response("Unknown signal " .. signal)
    return nil
  end
  return sid
end

-- Whether the inserter or the target stands beyond her reach.
local function out_of_reach(body, ins, target)
  local reach = body.reach_distance or 10
  return u.distance(body.position, ins.position) > reach or u.distance(body.position, target.position) > reach
end

-- Joins `ins` to `target` by a green wire and sets the inserter's enable condition `condition`
-- (raises an error when the wire does not connect; run under pcall).
local function wire_gate(ins, target, belt, condition)
  -- (a belt as the target reads the contents of its WHOLE belt and holds them: the count of
  -- an item on the sushi belt, factorio-ai docs/sushi_mall.md)
  if belt then
    local tb = target.get_or_create_control_behavior()
    tb.read_contents = true
    tb.read_contents_mode = defines.control_behavior.transport_belt.content_read_mode.entire_belt_hold
  end
  local a = ins.get_wire_connector(defines.wire_connector_id.circuit_green, true)
  local b = target.get_wire_connector(defines.wire_connector_id.circuit_green, true)
  if not (a and b) then
    error("the wire did not connect")
  end
  -- (her earlier wire goes: two belts of one line on the same wire would count it twice)
  a.disconnect_all()
  if not a.connect_to(b, false, defines.wire_origin.player) then
    error("the wire did not connect")
  end
  local cb = ins.get_or_create_control_behavior()
  cb.circuit_enable_disable = true
  cb.circuit_condition = condition
end

-- Read back: whether the condition stuck on the inserter, and a belt target reads its whole line.
local function gate_stuck(ins, target, belt, comparator, constant)
  local cb = ins.get_control_behavior()
  local cond = cb and cb.circuit_condition
  local stuck = cb ~= nil
    and cb.circuit_enable_disable == true
    and cond ~= nil
    and (cond.comparator == comparator or cond.comparator == COMPARATORS[comparator])
    and cond.constant == constant
  if stuck and belt then
    local tb = target.get_control_behavior()
    stuck = tb ~= nil
      and tb.read_contents == true
      and tb.read_contents_mode
        == defines.control_behavior.transport_belt.content_read_mode.entire_belt_hold
  end
  return stuck
end

commands.add_command("fac_inserter_wire", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args(
      "^(%S+)%s+([%d.-]+)%s+([%d.-]+)%s+([%d.-]+)%s+([%d.-]+)%s+(%S+)%s+(%S+)%s+([%d-]+)$",
      cmd.parameter
    )
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local ix, iy, tx, ty = tonumber(args[2]), tonumber(args[3]), tonumber(args[4]), tonumber(args[5])
    local signal, comparator, constant = args[6], args[7], tonumber(args[8])
    if not (ix and iy and tx and ty and constant) then
      u.error_response("Invalid arguments")
      return
    end
    local sid = checked_signal(signal, comparator)
    if not sid then
      return
    end
    local surface = c.entity.surface
    local ins = nearest(surface, ix, iy, { type = "inserter" })
    if not ins then
      u.json_response({ id = id, error = "No inserter" })
      return
    end
    local target = nearest(surface, tx, ty, {}, ins)
    if not target then
      u.json_response({ id = id, error = "No target" })
      return
    end
    if out_of_reach(c.entity, ins, target) then
      u.json_response({ id = id, error = "Too far" })
      return
    end
    -- (a splitter or a loader takes a wire but sends no contents: an item count on it would always
    -- read 0 and the limit would never hold)
    if NO_CONTENTS[target.type] and sid.type == "item" then
      u.json_response({ id = id, error = "Target " .. target.name .. " reads no contents" })
      return
    end
    local belt = target.type == "transport-belt"
    local ok, err = pcall(
      wire_gate,
      ins,
      target,
      belt,
      { first_signal = sid, comparator = comparator, constant = constant }
    )
    if not ok then
      u.json_response({ id = id, error = "wire failed: " .. tostring(err) })
      return
    end
    local stuck = gate_stuck(ins, target, belt, comparator, constant)
    u.json_response({
      id = id,
      wired = stuck,
      entity = ins.name,
      target = target.name,
      target_position = { x = target.position.x, y = target.position.y },
      condition = signal .. " " .. comparator .. " " .. constant,
    })
  end)
end)
