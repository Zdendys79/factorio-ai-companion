-- The scout's spiral, walked by the mod itself (factorio-ai docs/second_helper_serine.md, "The
-- scout"; Zdendys: "spirala je jasne definovany matematicky termin, to si muze resit mod sam.
-- Pathfinding ma sice obcas potize, ale to neznamena, ze nemuze pokracovat. Kdyz je na cilovem
-- miste voda, pak zkusi dalsi bod. Vodu i utesy Serine obchazi po brehu z vnejsi strany (dal od
-- zakladny).").
--
-- Why: a waypoint given by the controller came only at a look of its cycle, so the scout stood
-- at every reached waypoint. What: a companion with the role "scout" or "rover" with no task of
-- the pool open (commands/scout.lua: a scout's are only those named to her -- a need of her own
-- carry) and her spiral on gets her
-- next waypoint from this tick the moment her walk ends -- an Archimedean spiral round the centre
-- (r = START + GAP * turns, a waypoint every STEP tiles of arc, never more than MAX_LEAD tiles
-- ahead of her). A waypoint on seen water, a seen cliff's tile, within a seen enemy structure's
-- keep-off (the nest book, commands/nest_book.lua; combat_flight.in_danger: the one keep-off of
-- combat_threat.structure_reach; P28: the unseen map is never read)
-- or whose straight way from her crosses one, or from which no way home (straight or round one
-- danger: nest_gather.way_back) keeps off every known one, is moved OUTWARD (away from the centre) to the
-- first free ground with a clear way; with none the spiral's next point is taken (counted:
-- water, nest, no_way_home). A fight holds the spiral at its waypoint; after a
-- flight that waypoint is skipped (counted: fled, logged) -- never the same flight twice in a
-- row from one waypoint. At the base she takes no new waypoint before her magazines are full
-- (arms_ready.waits: its top-up runs first).
-- A walk past its time goes on while she still covers ground. A walk given up (no path, stalled)
-- or late and standing is skipped, and the next waypoints are
-- pushed outward by OUT_STEP more each time until one is reached: she goes round the water or
-- the cliffs on their outer side. She never waits for the controller.
--
-- The charting's bound (P28: the clearing is part of the charting, outward ring by ring; set by
-- the controller, src/rl/chart_bound.py): "none" -- the spiral goes on; "hold" -- a seen nest
-- inside the ring waits to be cleared: no new waypoint, the spiral kept where it is until the
-- bound lifts; "home" -- a nest within the base's reach stands: held the same, and her combat
-- loop's defence calls her home to guard the base (commands/combat_defend.lua). A camp sitting in
-- the base holds it the same whatever the bound (combat_defend.camp_in_base: the defence calls her
-- home for it, and a spiral walking her out again would turn that call on and off at every look).
-- While she stands in for the base's hand upkeep (commands/upkeep_stand_in.lua) and the restart of a
-- dead plate is open (commands/dead_restart.lua) she charts nothing: the base's work is hers meanwhile.
-- (Standing in for helpers away or fighting she charts between the chores.)
-- It is held the same while the chest for what she gathered is made (commands/scout_surplus.lua).
-- Held with nothing to do she waits under the base's turrets that face the threat (combat_defend.post;
-- P28), by a way clear of every danger and with a way home from there: a task or a fight ends that walk,
-- one given up is set again only once she was called away or another place is hers.
--
-- /fac_scout_spiral <cid> on [cx cy]  -> her spiral on (kept where it was; the centre once)
-- /fac_scout_spiral <cid> bound <none|hold|home> -> the charting's bound set
-- /fac_scout_spiral <cid> off         -> off, her walk stopped (the controller's own errand)
-- /fac_scout_spiral <cid> status      -> {id, on, theta, radius, waypoints, skipped, no_path,
--                                         late, water, nest, no_way_home, fled, out, target, bound,
--                                         camp_since: a base camp holds it since that tick,
--                                         asked at this read, her spiral on or off}
local u = require("commands.init")
local command_args = require("commands.command_args")
local seen_map = require("commands.seen_map")
local combat_loop = require("commands.combat_loop")
local defend = require("commands.combat_defend")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")
local wave_guard = require("commands.wave_guard")
local arms_ready = require("commands.arms_ready")
local walks = require("commands.walk")
local task_book = require("commands.task_book")
local StandIn = require("commands.upkeep_stand_in")
local dead_restart = require("commands.dead_restart")
local ScoutSurplus = require("commands.scout_surplus")

local M = {}
M.START = 48 -- tiles from the centre of the first turn
M.GAP = 128 -- tiles between two turns (twice the 64 tiles she surely sees aside)
M.STEP = 80 -- tiles of arc between two waypoints
M.MAX_LEAD = 120 -- a waypoint at most this far from her (the ground is generated 160 round her)
M.SPEED = 0.15 -- tiles a tick she runs
M.SLACK = 3 -- a waypoint's walk may take this many times the straight run ...
M.MIN_TICKS = 3600 -- ... and at least this
M.PROGRESS = 10 -- tiles she must have walked since the last check for a late walk to go on ...
M.MAX_TICKS = 36000 -- ... up to this long for one waypoint
M.OUT_STEP = 16 -- tiles a waypoint is tried farther out, a step at a time
M.OUT_TRIES = 6 -- such steps for one waypoint
M.OUT_MAX = 96 -- the lasting outward push after walks given up
M.ARRIVED = 6 -- tiles from a waypoint that count as there
M.EVERY = 15 -- ticks between two looks
M.WAIT_LOOKS = 40 -- looks a waypoint waits for its ground to be generated, then it is skipped

local function state(cid)
  storage.scout_spiral = storage.scout_spiral or {}
  return storage.scout_spiral[cid]
end

local function next_theta(theta)
  local r = M.START + M.GAP * theta / (2 * math.pi)
  return theta + M.STEP / math.max(r, M.START)
end

local function spiral_point(s, theta, out)
  local r = M.START + M.GAP * theta / (2 * math.pi) + (out or 0)
  return { x = s.cx + r * math.cos(theta), y = s.cy + r * math.sin(theta) }
end

-- Whether `p` lies within a seen enemy structure's keep-off for her body `e`, or a wave's area.
local function nest_at(e, p)
  return flight_way.in_danger(e, p) ~= nil
end

-- "free", "blocked" (water, a cliff), "nest" (a seen enemy base near or its danger) or "unknown"
-- (ground not generated).
-- Only the seen map is read (P28): ground not seen yet is "free" -- she walks towards it as a
-- player would, and a walk that finds water or cliffs there is given up and pushed outward.
local function ground(e, p)
  local surface = e.surface
  if not surface.is_chunk_generated({ math.floor(p.x / 32), math.floor(p.y / 32) }) then
    return "unknown"
  end
  if not seen_map.is_seen(surface.index, p.x, p.y) then
    return "free"
  end
  local tile = surface.get_tile(math.floor(p.x), math.floor(p.y))
  if not tile.valid or tile.collides_with("water_tile") then
    return "blocked"
  end
  if surface.count_entities_filtered { type = "cliff", position = p, radius = 1.5 } > 0 then
    return "blocked"
  end
  if nest_at(e, p) then
    return "nest"
  end
  return "free"
end

-- Whether her straight way from `from` to `p` crosses a seen enemy base's danger -- by the leg test
-- her look flees by (combat_flight.nest_on_leg), so a leg she starts never makes her flee --, or a
-- wave; from within a danger (she is leaving it): no.
local function crosses_nest(e, from, p)
  if wave_guard.on_way(e, p) then
    return true -- (a wave at the base, or its units, on her way: wave_guard)
  end
  if nest_at(e, from) then
    return false
  end
  return flight_way.nest_on_leg(e, from, p) ~= nil
end

local function start_walk(cid, s, e, p, clipped)
  -- (her queue kept: only a walk of the spiral's own is judged, timed or stopped by it)
  s.queue = walks.set(cid, { target = { x = p.x, y = p.y }, giveup_enabled = true }, "scout spiral")
  s.target, s.post = { x = p.x, y = p.y }, nil
  s.deadline = game.tick + math.max(M.MIN_TICKS, M.SLACK * u.distance(e.position, p) / M.SPEED)
  s.started = game.tick
  s.clipped = clipped
  s.check_pos = { x = e.position.x, y = e.position.y }
  s.waypoints = s.waypoints + 1
  s.wait = 0
end

local function skip(s, why)
  s.skipped = s.skipped + 1
  s[why] = (s[why] or 0) + 1
  s.target, s.hold, s.wait = nil, false, 0
end

-- The next waypoints are pushed OUT_STEP farther out (up to OUT_MAX).
local function push_out(s)
  s.out = math.min(M.OUT_MAX, (s.out or 0) + M.OUT_STEP)
end

-- Her walk `q` still runs: one of the spiral's own past its deadline gets more time while she
-- covers ground, else it is stopped and skipped as late.
local function judge_walk(cid, e, s, q)
  if q ~= s.queue then
    return
  end -- (a walk of another owner's: left alone)
  if s.target and s.deadline and game.tick > s.deadline then
    -- (still walking on -- a far way round cliffs or through a forest she fells: more time)
    if
      u.distance(e.position, s.check_pos or e.position) >= M.PROGRESS
      and game.tick - (s.started or game.tick) < M.MAX_TICKS
    then
      s.deadline = game.tick + M.MIN_TICKS
      s.check_pos = { x = e.position.x, y = e.position.y }
      s.detours = (s.detours or 0) + 1
      return
    end
    walks.stop(cid, e)
    skip(s, "late")
    push_out(s)
  end
end

-- Her walk ended: there, or given up -- read from where she stands.
local function walk_ended(e, s)
  if s.target then
    if u.distance(e.position, s.target) > M.ARRIVED then
      skip(s, "no_path")
      push_out(s)
    elseif not s.clipped then
      s.out = 0 -- (the spiral's own point reached: back onto it)
    end
    s.target, s.queue = nil, nil
  end
end

-- The spiral's point `k` OUT_STEPs out, held to MAX_LEAD from her.
-- @return table the point, boolean whether it was held back
local function lead_point(e, s, k)
  local p = spiral_point(s, s.theta, (s.out or 0) + k * M.OUT_STEP)
  local d = u.distance(e.position, p)
  local hold = d > M.MAX_LEAD
  if hold then
    -- (the point runs ahead of her: a point on her way to it, on ground made)
    p = {
      x = e.position.x + (p.x - e.position.x) * M.MAX_LEAD / d,
      y = e.position.y + (p.y - e.position.y) * M.MAX_LEAD / d,
    }
  end
  return p, hold
end

-- Whether she can walk home from `p` (her base, the force's spawn): a way off every seen
-- structure's and camp's keep-off, as they are known now (nest_gather.way_back) -- the charting
-- never walks her where she cannot come back from.
local function home_from(cid, e, p)
  return gathering.way_back(cid, e, p, e.force.get_spawn_position(e.surface))
end

-- Her next waypoint: the spiral's point, moved outward to the first free ground.
local function next_waypoint(cid, e, s)
  local surface = e.surface
  local why = nil -- (the first seen danger a point was dropped for: its count)
  for k = 0, M.OUT_TRIES do
    local p, hold = lead_point(e, s, k)
    local g = ground(e, p)
    if g == "free" and crosses_nest(e, e.position, p) then
      g = "nest" -- (her way there crosses one, or a wave at the base: the point farther out, else the next)
    elseif g == "free" and not home_from(cid, e, p) then
      g = "no_way_home" -- (no way back home from it: the same)
    end
    if g == "free" then
      s.hold = hold
      start_walk(cid, s, e, p, hold)
      return
    end
    if g == "unknown" then
      -- (not generated yet: asked for, looked at again -- never for good)
      surface.request_to_generate_chunks(p, 1)
      s.hold = true
      s.wait = (s.wait or 0) + 1
      if s.wait > M.WAIT_LOOKS then
        skip(s, "ungenerated")
      end
      return
    end
    why = (g == "nest" or g == "no_way_home") and (why or g) or why
  end
  skip(s, why or "water")
end

-- After a flight: the waypoint she fled at skipped, the spiral on to its next point.
local function past_flight(cid, s)
  s.fled_here = nil
  skip(s, "fled")
  log(string.format("[ai-companion] [combat] #%d spiral: the waypoint she fled at skipped", cid))
end

-- A walker with a task: her spiral's own walk stopped, so the pool's dispatch starts the task.
local function yield_walk(cid, c, s)
  walks.drop(cid, s.queue, c.entity)
  s.target, s.queue, s.post = nil, nil, nil
end

-- Her spiral held where it is, she waits at her post (module header; s.post: the place her last walk
-- there was set to) -- there once the post's turret is her refuge (combat_aside: from there she
-- steps aside only from a group she and the turrets there do not beat), not merely near the place behind it.
local function wait_at_post(cid, e, s)
  s.hold = true
  local post = not walks.get(cid) and defend.post(e)
  if not post or u.distance(e.position, post.refuge) <= flight_way.STAND then
    return
  end
  local tried = s.post and u.distance(s.post, post) < u.ARRIVE
  if tried or crosses_nest(e, e.position, post) or not home_from(cid, e, post) then
    return
  end
  s.post = post
  s.queue = walks.set(cid, { target = { x = post.x, y = post.y }, giveup_enabled = true }, "guard post")
end

local function step(cid, c, s)
  local e = c.entity
  if storage.active_step and storage.active_step[cid] then
    return
  end -- (a task of hers runs)
  local q = walks.get(cid)
  if q then
    judge_walk(cid, e, s, q)
    return
  end
  walk_ended(e, s)
  if s.fled_here then
    past_flight(cid, s)
  end
  if s.bound == "hold" or s.bound == "home" then
    return wait_at_post(cid, e, s) -- (the ring holds: no new waypoint until the bound lifts)
  end
  if arms_ready.waits(cid, c, "charting") then
    return wait_at_post(cid, e, s) -- (her magazines topped up at the base first: arms_ready)
  end
  if not s.hold then
    s.theta = next_theta(s.theta)
  end
  next_waypoint(cid, e, s)
end

-- Whether companion `cid` has a task of the pool still open (her spiral yields to it).
local function has_task(cid)
  return task_book.open_of(cid)() ~= nil
end

-- Whether a camp in the base holds her spiral (module header); the tick it began held in
-- s.camp_since while it lasts (her status: the controller's bounded hold of it), read by the
-- spiral's tick while it is on and by every status read.
local function camp_hold(c, s)
  if not defend.camp_in_base(c.entity) then
    s.camp_since = nil
    return false
  end
  s.camp_since = s.camp_since or game.tick
  return true
end

-- Whether the restart of a dead plate keeps her at the base's work (module header).
local function restart_hold(cid)
  return StandIn.on(cid) and #dead_restart.items() > 0
end

-- Whether her spiral stands though she has no task: a camp in the base, a dead plate's restart, or
-- her own chest being made (module header).
local function is_held(cid, c, s)
  return camp_hold(c, s) or restart_hold(cid) or ScoutSurplus.holds(cid)
end

function M.tick()
  if game.tick % M.EVERY ~= 0 or not storage.scout_spiral then
    return
  end
  for cid, s in pairs(storage.scout_spiral) do
    local c = storage.companions and storage.companions[cid]
    if s.on and c and combat_loop.guards(c) and c.entity and c.entity.valid then
      if combat_loop.busy(cid) then
        -- (a fight: the spiral held, its waypoint kept for when she is idle again)
        yield_walk(cid, c, s)
        s.hold = true
        s.fled_here = s.fled_here or combat_loop.state(cid) == "flee"
      elseif has_task(cid) then
        yield_walk(cid, c, s)
      elseif is_held(cid, c, s) then
        if s.target then
          yield_walk(cid, c, s) -- (held as by the bound "home": module header)
        end
        wait_at_post(cid, c.entity, s)
      else
        step(cid, c, s)
      end
    end
  end
end

local function status(cid, s)
  return {
    id = cid,
    on = s.on,
    theta = s.theta,
    radius = M.START + M.GAP * s.theta / (2 * math.pi),
    waypoints = s.waypoints,
    skipped = s.skipped,
    no_path = s.no_path or 0,
    late = s.late or 0,
    detours = s.detours or 0,
    water = s.water or 0,
    nest = s.nest or 0,
    no_way_home = s.no_way_home or 0,
    fled = s.fled or 0,
    ungenerated = s.ungenerated or 0,
    out = s.out or 0,
    target = s.target,
    bound = s.bound or "none",
    camp_since = s.camp_since,
  }
end

-- /fac_scout_spiral <cid> on [cx cy]: her spiral on (made with its centre the first time).
local function spiral_on(id, c, s, w)
  if not combat_loop.guards(c) then
    u.json_response({ error = "not a scout" })
    return
  end
  if not s then
    s = {
      cx = tonumber(w[3]) or 0,
      cy = tonumber(w[4]) or 0,
      theta = 0,
      waypoints = 0,
      skipped = 0,
      out = 0,
    }
    storage.scout_spiral[id] = s
  end
  s.on, s.hold = true, true
  -- (a walk of the spiral's own still running, from a saved game, goes on as hers)
  if not walks.is_mine(id, s.queue) then
    s.target, s.queue = nil, nil
  end
  u.json_response(status(id, s))
end

M.BOUNDS = { none = true, hold = true, home = true }

-- /fac_scout_spiral <cid> bound <mode>: the charting's bound set (module header); a spiral walk
-- under way is stopped once the ring holds.
local function spiral_bound(id, c, s, mode)
  if not M.BOUNDS[mode or ""] then
    u.json_response({ error = "usage: /fac_scout_spiral <cid> bound <none|hold|home>" })
    return
  end
  s.bound = mode ~= "none" and mode or nil
  if s.bound and walks.is_mine(id, s.queue) then
    yield_walk(id, c, s)
  end
  u.json_response(status(id, s))
end

-- /fac_scout_spiral <cid> off: her spiral off, its own walk stopped.
local function spiral_off(id, c, s)
  s.on = false
  -- (her spiral's own walk stopped; any other owner's walk is not hers to stop)
  yield_walk(id, c, s)
  u.json_response(status(id, s))
end

commands.add_command("fac_scout_spiral", nil, function(cmd)
  u.safe_command(function()
    local id, c, w = command_args.companion_args(cmd, "^(%S+)%s*(%S*)%s*(%S*)%s*(%S*)$")
    if not id then
      return
    end
    if w[2] ~= "on" and w[2] ~= "off" and w[2] ~= "status" and w[2] ~= "bound" then
      u.json_response({ error = "usage: /fac_scout_spiral <cid> <on|off|status|bound> [cx cy|mode]" })
      return
    end
    local s = state(id)
    if w[2] == "on" then
      spiral_on(id, c, s, w)
    elseif not s then
      u.json_response({ error = "no spiral for this companion" })
    elseif w[2] == "status" then
      -- (asked at every read, her spiral on or off: a look of the controller's turns it off,
      -- and a camp that came meanwhile must still hold her)
      if c and c.entity and c.entity.valid then
        camp_hold(c, s)
      end
      u.json_response(status(id, s))
    elseif w[2] == "bound" then
      spiral_bound(id, c, s, w[3])
    else
      spiral_off(id, c, s)
    end
  end)
end)

return M
