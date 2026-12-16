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
-- M.chain (the task pool's "wire_chain" step): the sushi mall's circuit chain, his design -- one
-- belt of the loop read (whole belt, held) and wired to the first inserter, the green wire on from
-- inserter to inserter, only the limited ones with a condition (factorio-ai docs/sushi_mall.md).
-- Every failure of either answers its own reason.
local u = require("commands.init")

local M = {}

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

-- The signal id of `signal`, after `comparator` and `signal` are checked; nil and the error
-- when either is unknown.
local function checked_signal(signal, comparator)
  if not COMPARATORS[comparator] then
    return nil, "Unknown comparator " .. tostring(comparator)
  end
  local sid = signal_id(signal)
  if not sid then
    return nil, "Unknown signal " .. tostring(signal)
  end
  return sid, nil
end

-- "(x,y)" of a position, for the replies.
local function at(pos)
  return string.format("(%.1f,%.1f)", pos.x, pos.y)
end

-- Why the inserter or the target stands beyond her reach, nil when both are within it.
local function out_of_reach(body, ins, target)
  local reach = body.reach_distance or 10
  for _, e in ipairs({ ins, target }) do
    local d = u.distance(body.position, e.position)
    if d > reach then
      return string.format(
        "the %s at %s is %.1f tiles from her at %s, beyond her reach %.1f",
        e.name,
        at(e.position),
        d,
        at(body.position),
        reach
      )
    end
  end
  return nil
end

-- A belt read for a wire: the contents of its WHOLE belt, held (the count of an item on the
-- sushi belt, factorio-ai docs/sushi_mall.md).
local function read_whole_belt(belt)
  local tb = belt.get_or_create_control_behavior()
  tb.read_contents = true
  tb.read_contents_mode = defines.control_behavior.transport_belt.content_read_mode.entire_belt_hold
end

local GREEN = defines.wire_connector_id.circuit_green

-- The green circuit connector of `e`, or nil and why it has none.
local function green_of(e)
  local k = e.get_wire_connector(GREEN, true)
  if not k then
    return nil, "the " .. e.name .. " at " .. at(e.position) .. " has no green circuit connector"
  end
  return k
end

-- Why the game refused a green wire from `a` to `b` (both named, their distance).
local function refused(a, b)
  return string.format(
    "the game refused the wire from the %s at %s to the %s at %s (%.1f tiles apart)",
    a.name,
    at(a.position),
    b.name,
    at(b.position),
    u.distance(a.position, b.position)
  )
end

-- Joins `ins` to `target` by a green wire and sets the inserter's enable condition `condition`;
-- nil, or why it did not connect (each cause its own reason). Run under pcall: a raise is an
-- unexpected Lua error, logged by the caller.
local function wire_gate(ins, target, belt, condition)
  if belt then
    read_whole_belt(target)
  end
  local a, a_why = green_of(ins)
  if not a then
    return a_why
  end
  local b, b_why = green_of(target)
  if not b then
    return b_why
  end
  -- (her earlier wire goes: two belts of one line on the same wire would count it twice)
  a.disconnect_all()
  if not a.connect_to(b, false, defines.wire_origin.player) then
    return refused(ins, target)
  end
  local cb = ins.get_or_create_control_behavior()
  cb.circuit_enable_disable = true
  cb.circuit_condition = condition
  return nil
end

-- Read back a belt's read: nil when it reads its whole belt, held; else what did not stick.
local function belt_unread(belt)
  local tb = belt.get_control_behavior()
  if not (tb and tb.read_contents == true) then
    return "the belt's read of its contents did not stick"
  end
  local whole = defines.control_behavior.transport_belt.content_read_mode.entire_belt_hold
  if tb.read_contents_mode ~= whole then
    return "the belt's read of its whole line did not stick"
  end
  return nil
end

-- Read back: nil when the condition stuck on the inserter (and a belt target reads its whole
-- line), else what did not stick.
local function gate_unstuck(ins, target, belt, comparator, constant)
  local cb = ins.get_control_behavior()
  if not cb then
    return "the inserter has no control behavior after the wire"
  end
  if cb.circuit_enable_disable ~= true then
    return "the inserter's enable/disable by circuit did not stick"
  end
  local cond = cb.circuit_condition
  if not cond or not (cond.comparator == comparator or cond.comparator == COMPARATORS[comparator]) then
    return "the inserter's comparator did not stick (" .. tostring(cond and cond.comparator) .. ")"
  end
  if cond.constant ~= constant then
    return "the inserter's constant did not stick (" .. tostring(cond.constant) .. ")"
  end
  return belt and belt_unread(target) or nil
end

-- The wire of companion `c`'s inserter nearest (ix, iy) to the entity nearest (tx, ty), enabled
-- while `signal` <comparator> <constant> holds (the module header): the reply's fields
-- {wired, entity, target, target_position, condition} or {error} with its own reason (`unstuck`:
-- what the read-back found not set). `target_type`: the type the target must be (nil: any).
-- Shared by the command and the task pool's "wire" step (task_pool_reach_steps.lua).
function M.wire(c, ix, iy, tx, ty, signal, comparator, constant, target_type)
  local sid, bad = checked_signal(signal, comparator)
  if not sid then
    return { error = bad }
  end
  local surface = c.entity.surface
  local ins = nearest(surface, ix, iy, { type = "inserter" })
  if not ins then
    return { error = string.format("no inserter stands within 1 tile of (%.1f,%.1f)", ix, iy) }
  end
  local target = nearest(surface, tx, ty, {}, ins)
  if not target then
    return { error = string.format("no wire target stands within 1 tile of (%.1f,%.1f)", tx, ty) }
  end
  if target_type and target.type ~= target_type then
    return {
      error = "the target at " .. at(target.position) .. " is a " .. target.name .. ", not a " .. target_type,
    }
  end
  local far = out_of_reach(c.entity, ins, target)
  if far then
    return { error = far }
  end
  -- (a splitter or a loader takes a wire but sends no contents: an item count on it would always
  -- read 0 and the limit would never hold)
  if NO_CONTENTS[target.type] and sid.type == "item" then
    return { error = "Target " .. target.name .. " reads no contents" }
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
    u.log_error("inserter wire on " .. ins.name .. " raised: " .. tostring(err), "inserter_circuit")
    return { error = "the wire raised: " .. tostring(err) }
  end
  if err then
    return { error = err }
  end
  local unstuck = gate_unstuck(ins, target, belt, comparator, constant)
  return {
    wired = unstuck == nil,
    unstuck = unstuck,
    entity = ins.name,
    target = target.name,
    target_position = { x = target.position.x, y = target.position.y },
    condition = signal .. " " .. comparator .. " " .. constant,
  }
end


-- Whether the connector `a` is wired to the entity `owner`.
local function wired_to(a, owner)
  for _, k in pairs(a.connections) do
    if k.target.owner == owner then
      return true
    end
  end
  return false
end

-- The two pieces of chain link `i` ({fx, fy, from_belt, x, y}): the belt or inserter at its
-- start and the inserter it joins; or nil, nil and why one is missing.
local function link_ends(surface, i, link)
  local kind = link.from_belt and "transport-belt" or "inserter"
  local from = nearest(surface, link.fx, link.fy, { type = kind })
  if not from then
    return nil, nil, string.format("link %d: no %s within 1 tile of (%.1f,%.1f)", i, kind, link.fx, link.fy)
  end
  local ins = nearest(surface, link.x, link.y, { type = "inserter" }, from)
  if not ins then
    return nil, nil, string.format("link %d: no inserter within 1 tile of (%.1f,%.1f)", i, link.x, link.y)
  end
  return from, ins, nil
end

-- Every belt on the inserter's green wire but `keep` taken off (two belts on the network would
-- count the loop twice; an older wiring tied each limited inserter to the belt beside it).
local function drop_other_belts(ins, keep)
  local a = ins.get_wire_connector(GREEN, false)
  if not a then
    return
  end
  local off = {}
  for _, k in pairs(a.connections) do
    local owner = k.target.owner
    if owner.type == "transport-belt" and owner ~= keep then
      off[#off + 1] = k
    end
  end
  for _, k in ipairs(off) do
    a.disconnect_from(k.target, k.origin)
  end
end

-- The green wire from `from` to `ins` (none laid when it is there already); nil or why not.
local function join(from, ins)
  local a, a_why = green_of(from)
  if not a then
    return a_why
  end
  local b, b_why = green_of(ins)
  if not b then
    return b_why
  end
  if wired_to(a, ins) or a.connect_to(b, false, defines.wire_origin.player) then
    return nil
  end
  return refused(from, ins)
end

-- The inserter's part of the chain: a limited one enabled while its condition holds, any other
-- only passing the signal on (no condition, no hand read: it adds nothing to the signal); nil,
-- or why not.
local function set_link(ins, link)
  local cb = ins.get_or_create_control_behavior()
  cb.circuit_read_hand_contents = false
  if not link.signal then
    cb.circuit_enable_disable = false
    return nil
  end
  local sid, bad = checked_signal(link.signal, link.comparator)
  if not sid then
    return bad
  end
  cb.circuit_enable_disable = true
  cb.circuit_condition =
    { first_signal = sid, comparator = link.comparator, constant = tonumber(link.constant) }
  return nil
end

-- Read back one link: nil when it holds, else what did not stick.
local function link_unstuck(from, ins, link)
  if not wired_to(ins.get_wire_connector(GREEN, true), from) then
    return "the wire to the " .. from.name .. " at " .. at(from.position) .. " is not there"
  end
  if link.signal then
    return gate_unstuck(ins, from, link.from_belt, link.comparator, tonumber(link.constant))
  end
  local cb = ins.get_control_behavior()
  if not cb or cb.circuit_enable_disable ~= false or cb.circuit_read_hand_contents ~= false then
    return "the pass-on inserter's enable/disable or hand read did not stay off"
  end
  return link.from_belt and belt_unread(from) or nil
end

-- One link of the chain laid and read back: nil, or its own reason.
local function lay_link(c, i, link)
  local from, ins, missing = link_ends(c.entity.surface, i, link)
  if not from then
    return missing
  end
  local far = out_of_reach(c.entity, from, ins)
  if far then
    return "link " .. i .. ": " .. far
  end
  if link.from_belt then
    read_whole_belt(from)
  end
  drop_other_belts(ins, link.from_belt and from or nil)
  local why = join(from, ins) or set_link(ins, link) or link_unstuck(from, ins, link)
  return why and ("link " .. i .. ": " .. why) or nil
end

-- A part of the mall's circuit chain (factorio-ai docs/sushi_mall.md, "The limit: one chain"):
-- `links` [{fx, fy, from_belt, x, y, signal, comparator, constant}] in order, each joining the
-- inserter at (x, y) by green wire to the piece at (fx, fy) -- the chain's one belt (from_belt:
-- set to read its whole belt) or an inserter already on it --, a limited inserter (signal) enabled
-- while signal <comparator> constant holds, any other only passing the signal on. Both ends of
-- every link must stand within her reach. {wired = n} or {error} with the first failed link's
-- own reason (each link read back after it is laid).
function M.chain(c, links)
  for i, link in ipairs(links) do
    local ok, why = pcall(lay_link, c, i, link)
    if not ok then
      u.log_error("inserter chain link " .. i .. " raised: " .. tostring(why), "inserter_circuit")
      return { error = "link " .. i .. ": raised: " .. tostring(why) }
    end
    if why then
      return { error = why }
    end
  end
  return { wired = #links }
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
    local constant = tonumber(args[8])
    if not (ix and iy and tx and ty and constant) then
      u.error_response("Invalid arguments")
      return
    end
    local reply = M.wire(c, ix, iy, tx, ty, args[6], args[7], constant)
    reply.id = id
    u.json_response(reply)
  end)
end)

return M
