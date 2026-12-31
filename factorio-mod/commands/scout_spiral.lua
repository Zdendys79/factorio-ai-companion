-- The scout's spiral, walked by the mod itself (factorio-ai docs/second_helper.md, "The
-- scout"; Zdendys: "spirala je jasne definovany matematicky termin, to si muze resit mod sam.
-- Pathfinding ma sice obcas potize, ale to neznamena, ze nemuze pokracovat. Kdyz je na cilovem miste voda,
-- pak zkusi dalsi bod."; water and cliffs are gone round along the shore, on the side away from the base).
--
-- Why: a waypoint given by the controller came only at a look of its cycle, so the scout stood
-- at every reached waypoint. What: a companion with the role "scout", her spiral on and no task of the pool
-- open (commands/scout_builds.lua: which are hers), gets her next waypoint from this tick the moment her
-- walk ends -- an Archimedean spiral round the centre (r = START + GAP * turns, a waypoint every STEP tiles
-- of arc, never more than MAX_LEAD tiles ahead of her). A waypoint on seen water, a seen cliff's tile,
-- within a seen enemy structure's keep-off (the nest book, commands/nest_book.lua; combat_flight.in_danger:
-- the one keep-off of combat_threat.structure_reach; P28: the unseen map is never read) or whose straight
-- way from her crosses one, or from which no way home (straight or round one danger: nest_gather.way_back)
-- keeps off every known one, is moved OUTWARD (away from the centre) to the first free ground with a clear
-- way; with none the spiral's next point is taken (counted: water, nest, no_way_home). A fight holds the
-- spiral at its waypoint; after a flight that waypoint is skipped (counted: fled, logged) -- never the same
-- flight twice in a row from one waypoint. At the base she takes no new waypoint before her magazines are
-- full (arms_ready.waits: its top-up runs first).
-- A walk past its time goes on while she still covers ground. A walk given up (no path, stalled) or late and
-- standing is skipped, and the next waypoints are pushed outward by OUT_STEP more each time until one is
-- reached: she goes round the water or the cliffs on their outer side. She never waits for the controller.
--
-- The charting's bound (P28: the clearing is part of the charting, outward ring by ring; set by
-- the controller, src/rl/chart_bound.py): "none" -- the spiral goes on; "home" -- a nest within the
-- base's reach stands: no new waypoint, the spiral kept where it is until the bound lifts, and her
-- combat loop's defence calls her home to guard the base (commands/combat_defend.lua); "base" -- the base's
-- first building-up needs her hands: no new waypoint and no call home, she builds from where she stands
-- wherever a builder may (commands/scout_builds.lua). A camp sitting in
-- the base holds it the same whatever the bound (combat_defend.camp_in_base: the defence calls her
-- home for it, and a spiral walking her out again would turn that call on and off at every look).
-- While she stands in for the base's hand upkeep (commands/upkeep_stand_in.lua) and the restart of a
-- dead plate is open (commands/dead_restart.lua) she charts nothing: the base's work is hers meanwhile.
-- While it is held she builds for the base (P2; judge_part): called home first (home_recall's call
-- "charting", made with a way home off every danger, ended with none left: cut off she waits there) she
-- takes the team's tasks at home (team.lua) from her arrival until the hold ends, whichever it is, and
-- charts on once those she took are done; no new one while a clearing owns her. Past the due radius
-- (DUE_RADIUS) she builds from wherever she can walk home from, and charts between her tasks.
-- She stands while the chest for what she gathered is made (commands/scout_surplus.lua).
-- Held with nothing to do she waits under the base's turrets that face the threat (combat_defend.post;
-- P28), by a way clear of every danger and with a way home from there: a task or a fight ends that walk,
-- one given up is set again only once she was called away or another place is hers. After a look of the
-- controller's she goes home by herself (commands/scout_look.lua).
--
-- /fac_scout_spiral <cid> on [cx cy]  -> her spiral on (kept where it was; the centre once)
-- /fac_scout_spiral <cid> bound <none|home|base> -> the charting's bound set
-- /fac_scout_spiral <cid> off         -> off, her walk stopped (the controller's own errand)
-- /fac_scout_spiral <cid> look <first|next> -> off for a look of the controller's at a chunk; `first`: one an
--                                        attack of the whole group waits for, which no chore of the base
--                                        cuts into (scout_builds.undisturbed). With `arms`, the magazines she
--                                        lacks, while she waits at the base for them, as before a waypoint of
--                                        the spiral (arms_ready.waits), or `unfit`, why she goes home from
--                                        where she stands first (scout_look.sends_home): she does not
--                                        set out yet
-- /fac_scout_spiral <cid> status      -> {id, on, theta, radius, waypoints, skipped, no_path,
--                                         late, water, nest, no_way_home, fled, out, target, bound,
--                                         camp_since: a base camp holds it since then, asked at each read,
--                                         restart: a dead plate's restart keeps her at the base's work,
--                                         builds: she takes the team's tasks, or has one to finish,
--                                         at_work (scout_builds.at_work), wave (scout_wave.ground), looked:
--                                         where her last look ended (scout_look.lua), home: she is there,
--                                         stranded: with no safe way there (combat_stranded.stands),
--                                         fit: she may go on from one look to the next (scout_look.fit)}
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
local scout_builds = require("commands.scout_builds")
local scout_look = require("commands.scout_look")
local scout_wave = require("commands.scout_wave")
local nest_clear = require("commands.nest_clear")
local recall = require("commands.home_recall")
local stranded = require("commands.combat_stranded")

local CHARTING = "charting" -- the kind of her call home while her spiral is held (home_recall)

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
M.DUE_RADIUS = 2000 -- the radius charted before she builds with her spiral free (P28: "out to about 2000")
M.WAIT_LOOKS = 40 -- looks a waypoint waits for its ground to be generated, then it is skipped

local function state(cid)
  storage.scout_spiral = storage.scout_spiral or {}
  return storage.scout_spiral[cid]
end

-- The spiral's radius at the angle `theta`.
local function radius_at(theta)
  return M.START + M.GAP * theta / (2 * math.pi)
end

local function next_theta(theta)
  local r = radius_at(theta)
  return theta + M.STEP / math.max(r, M.START)
end

local function spiral_point(s, theta, out)
  local r = radius_at(theta) + (out or 0)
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
  walks.stop_of(cid, "charting", c.entity)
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

-- The task of `cid` whose last step waits for nothing but her own craft, or nil.
local function last_craft(cid)
  local active = (storage.active_step or {})[cid]
  local t = active and storage.tasks[active.task_id]
  local crafts = t and active.state == "ensuring" and active.ensuring_kind == "craft"
  return crafts and (t.cursor or 1) >= #t.steps and active.task_id or nil
end

-- Her spiral free: her walk judged, else the next waypoint once her magazines are full.
local function step(cid, c, s)
  local e = c.entity
  if storage.active_step and storage.active_step[cid] and not last_craft(cid) then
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
  if arms_ready.waits(cid, c, "charting") then
    return wait_at_post(cid, e, s) -- (her magazines topped up at the base first: arms_ready)
  end
  if not s.hold then
    s.theta = next_theta(s.theta)
  end
  next_waypoint(cid, e, s)
end

-- Whether companion `cid` has a task of the pool open that needs her body (her spiral yields to it): one
-- whose last step only crafts (last_craft) goes on in her crafting queue while she walks.
local function has_task(cid)
  local crafts = last_craft(cid)
  for task_id in task_book.open_of(cid) do
    if task_id ~= crafts then
      return true
    end
  end
  return false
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

-- What holds her spiral (module header), or nil: a camp in the base (asked at every look: camp_since),
-- the charting's bound, a dead plate's restart.
local function held_by(cid, c, s)
  if camp_hold(c, s) then
    return "a camp in the base"
  elseif s.bound then
    return "the charting's bound " .. s.bound
  end
  return restart_hold(cid) and "a dead plate's restart" or nil
end

-- Her part as a builder ended (`s.builds`: scout_builds.takes), and the call home for it.
local function end_part(cid, s)
  recall.clear(cid, CHARTING)
  if s.builds then
    s.builds = nil
    local left = scout_builds.works(cid) and "those she took are finished first" or "none of hers is open"
    log(string.format("[ai-companion] scout: #%d takes no more builds, %s", cid, left))
  end
end

-- Whether companion `cid` (record `c`) may begin to build where her body stands: with her spiral held
-- (`held`) at home, with it free, or held for the base's first building-up, anywhere she can walk home
-- from. (A peaceful map has no danger between her and home, and answers no call.)
local function may_begin(cid, c, held)
  local e = c.entity
  if e.surface.peaceful_mode then
    return true
  elseif held and not scout_builds.anywhere(cid, c) then
    return defend.is_home(cid, e)
  end
  return home_from(cid, e, e.position)
end

-- Her body `e` called home to build there, with a safe way home. One lost on the walk (she is stranded: the
-- way she set out on is hers till then) ends the call: its bound would walk her through the danger
-- (combat_stranded), which no build is worth.
local function call_to_build(cid, e)
  if home_from(cid, e, e.position) then
    if not recall.stands(cid) then
      recall.book(cid, "her charting held, she builds", CHARTING, e.position)
    end
  elseif stranded.stands(cid) then
    recall.clear(cid, CHARTING)
  end
end

-- Her part at this look, `held` by what (held_by) or nil: a builder or not (module header). One part
-- lasts as long as the holds do, one after the other, so no change between them turns her round.
local function judge_part(cid, c, s, held)
  local covered = radius_at(s.theta) >= M.DUE_RADIUS
  if nest_clear.owns(cid) or not (held or covered) then
    return end_part(cid, s)
  elseif s.builds then
    return
  elseif may_begin(cid, c, held) then
    s.builds = true
    recall.clear(cid, CHARTING)
    log(string.format("[ai-companion] scout: #%d builds now -- %s", cid, held or "her due radius is charted"))
  elseif held then
    call_to_build(cid, c.entity)
  end
end

-- One look at the spiral `s` of the scout `cid` (module header).
local function look(cid, c, s)
  local held = held_by(cid, c, s)
  judge_part(cid, c, s, held)
  if combat_loop.busy(cid) then
    -- (a fight: the spiral held, its waypoint kept for when she is idle again)
    yield_walk(cid, c, s)
    s.hold = true
    s.fled_here = s.fled_here or combat_loop.state(cid) == "flee"
  elseif has_task(cid) then
    yield_walk(cid, c, s)
  elseif held then
    if s.target then
      yield_walk(cid, c, s)
    end
    wait_at_post(cid, c.entity, s)
  elseif ScoutSurplus.holds(cid) then
    yield_walk(cid, c, s) -- (she stands where her chest is made)
  else
    step(cid, c, s)
  end
end

function M.tick()
  if game.tick % M.EVERY ~= 0 or not storage.scout_spiral then
    return
  end
  for cid, s in pairs(storage.scout_spiral) do
    local c = storage.companions and storage.companions[cid]
    local walker = c and combat_loop.guards(c)
    if s.on and walker and u.body(cid) then
      look(cid, c, s)
    elseif walker and u.body(cid) then
      scout_look.tick(cid, s)
    elseif s.queue and u.body(cid) and not walker then
      yield_walk(cid, c, s) -- (a scout no more: her spiral's walk ends with her part)
    end
  end
end

-- The counters of a spiral, as status tells them.
local COUNTS = { "no_path", "late", "detours", "water", "nest", "no_way_home", "fled", "ungenerated", "out" }

local function status(cid, s)
  local body = u.body(cid)
  local out = {
    id = cid,
    on = s.on,
    theta = s.theta,
    radius = radius_at(s.theta),
    waypoints = s.waypoints,
    skipped = s.skipped,
    target = s.target,
    bound = s.bound or "none",
    camp_since = s.camp_since,
    restart = restart_hold(cid),
    builds = scout_builds.works(cid),
    at_work = scout_builds.at_work(cid),
    wave = body and scout_wave.ground(body.surface),
    looked = s.looked,
    home = body ~= nil and defend.is_home(cid, body),
    stranded = stranded.stands(cid),
    fit = body ~= nil and scout_look.fit(cid, u.get_companion(cid)),
  }
  for _, name in ipairs(COUNTS) do
    out[name] = s[name] or 0
  end
  return out
end

-- /fac_scout_spiral <cid> on [cx cy]: her spiral on (made with its centre the first time).
local function spiral_on(id, c, s, w)
  if not combat_loop.guards(c) then
    u.error_response("not a scout", "fac_scout_spiral")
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
  s.on, s.hold, s.looks = true, true, nil
  scout_look.ends(id, s, c)
  -- (a walk of the spiral's own still running, from a saved game, goes on as hers)
  if not walks.is_mine(id, s.queue) then
    s.target, s.queue = nil, nil
  end
  u.json_response(status(id, s))
end

M.BOUNDS = { none = true, home = true, base = true }

-- /fac_scout_spiral <cid> bound <mode>: the charting's bound set (module header); a spiral walk
-- under way is stopped once it is bound.
local function spiral_bound(id, c, s, mode)
  if not M.BOUNDS[mode or ""] then
    u.error_response("usage: /fac_scout_spiral <cid> bound <none|home|base>")
    return
  end
  s.bound = mode ~= "none" and mode or nil
  if s.bound and walks.is_mine(id, s.queue) then
    yield_walk(id, c, s)
  end
  u.json_response(status(id, s))
end

-- Her spiral off, its own walk stopped; `looks`: for a look an attack waits for.
local function turn_off(id, c, s, looks)
  s.on, s.looks = false, looks or nil
  end_part(id, s) -- (no new task: those she has are finished before her errand)
  -- (her spiral's own walk stopped; any other owner's walk is not hers to stop)
  yield_walk(id, c, s)
end

-- /fac_scout_spiral <cid> off (module header).
local function spiral_off(id, c, s)
  turn_off(id, c, s)
  u.json_response(status(id, s))
end

-- /fac_scout_spiral <cid> look <first|next> (module header).
local function spiral_look(id, c, s, which)
  if which ~= "first" and which ~= "next" then
    u.error_response("usage: /fac_scout_spiral <cid> look <first|next>")
    return
  end
  turn_off(id, c, s, which == "first")
  local short = arms_ready.waits(id, c, "a look") and arms_ready.short(c) or nil
  local unfit = not short and scout_look.sends_home(id, c) or nil
  if not (short or unfit) then -- (else she sets out later: her way home goes on)
    scout_look.begins(id, s)
  end
  local reply = status(id, s)
  reply.arms, reply.unfit = short, unfit
  u.json_response(reply)
end

local WORDS = { on = true, off = true, look = true, status = true, bound = true }

commands.add_command("fac_scout_spiral", nil, function(cmd)
  u.safe_command(function()
    local id, c, w = command_args.companion_args(cmd, "^(%S+)%s*(%S*)%s*(%S*)%s*(%S*)$")
    if not id then
      return
    end
    if not WORDS[w[2]] then
      u.error_response("usage: /fac_scout_spiral <cid> <on|off|look|status|bound> [cx cy|which|mode]")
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
      if u.body(id) then
        camp_hold(c, s)
      end
      u.json_response(status(id, s))
    elseif w[2] == "bound" then
      spiral_bound(id, c, s, w[3])
    elseif w[2] == "look" then
      spiral_look(id, c, s, w[3])
    else
      spiral_off(id, c, s)
    end
  end)
end)

return M
