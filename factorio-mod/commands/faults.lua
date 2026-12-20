-- The mod's errors and faults (factorio-ai README "Running": a run with any fault fails):
--   log_error(msg, ctx)   -- an error kept in the ring (storage.errors), counted by context
--   traced(err)           -- an error with its stack (a guard's xpcall message handler)
--   guarded(ctx, fn, ...) -- fn run under a guard: its error a fault of `ctx`
--   fault(msg, ctx)       -- a code fault caught: counted, kept, a [FAULT] line in the game's log
--   rare_symptom_save(code) -- the game saved when a rare symptom is recognised
-- Re-exported by commands/init.lua (u.log_error, u.fault, ...).
local M = {}

-- Contexts that report what the mod does as usual, not a fault: they are only counted
-- (storage.info_counts), never put in the error ring or the error counts.
M.INFO_CONTEXTS = {
  walk_target_retargeted = true,
  walk_start_shifted = true,
  walk_inventory_full = true,
  task_moved = true, -- (an idle helper took a task not started: task_pool_ledger.move_task)
}

function M.log_error(msg, ctx)
  local key = ctx or "internal"
  if M.INFO_CONTEXTS[key] then
    storage.info_counts = storage.info_counts or {}
    storage.info_counts[key] = (storage.info_counts[key] or 0) + 1
    return
  end
  storage.errors = storage.errors or {}
  storage.error_counts = storage.error_counts or {}
  storage.error_counts[key] = (storage.error_counts[key] or 0) + 1 -- (all of them: the ring keeps 50)
  -- (the last 3 messages of each context: the ring is crowded out by a frequent one)
  storage.error_samples = storage.error_samples or {}
  local samples = storage.error_samples[key] or {}
  samples[#samples + 1] = { tick = game.tick, error = tostring(msg) }
  if #samples > 3 then
    table.remove(samples, 1)
  end
  storage.error_samples[key] = samples
  table.insert(storage.errors, { context = key, error = tostring(msg), tick = game.tick })
  if #storage.errors > 50 then
    table.remove(storage.errors, 1)
  end
end

M.FAULT_EVERY = 3600 -- ticks between two [FAULT] lines of one context (a minute)
M.TRACE_FRAMES = 6 -- stack frames a fault's first line carries

-- The error `err` with the stack where it was raised (file:line), its first TRACE_FRAMES frames:
-- the message handler of a guard's xpcall.
function M.traced(err)
  local lines, kept = {}, 0
  for line in debug.traceback(tostring(err), 2):gmatch("[^\n]+") do
    local frame = line:match("^%s+(.+)")
    if frame and frame ~= "[C]: in function 'xpcall'" then
      kept = kept + 1
      if kept <= M.TRACE_FRAMES then
        lines[#lines + 1] = frame
      end
    elseif not frame and line ~= "stack traceback:" then
      lines[#lines + 1] = line
    end
  end
  return table.concat(lines, " | ")
end

-- `fn(...)` run guarded: an error of it is a fault of `ctx` with its stack (traced). Answers
-- ok and fn's first two results.
function M.guarded(ctx, fn, ...)
  local ok, first, second = xpcall(fn, M.traced, ...)
  if not ok then
    M.fault(first, ctx)
  end
  return ok, first, second
end

-- A code fault caught so the rest of the mod runs on (a tick handler's error): kept as an
-- error of `ctx` (default "internal") and counted in storage.fault_counts (/fac_get_errors
-- "faults": the whole count, also of the faults after the last line), and written to the
-- game's log as a [FAULT] line -- the first at once, then one a minute with the count since
-- the last line -- so the run log shows it, never only the error ring.
function M.fault(msg, ctx)
  ctx = ctx or "internal"
  M.log_error(msg, ctx)
  storage.fault_counts = storage.fault_counts or {}
  storage.fault_counts[ctx] = (storage.fault_counts[ctx] or 0) + 1
  storage.fault_lines = storage.fault_lines or {}
  local line = storage.fault_lines[ctx] or { held = 0 }
  storage.fault_lines[ctx] = line
  line.held = line.held + 1
  if line.tick and game.tick - line.tick < M.FAULT_EVERY then
    return
  end
  log(string.format("[ai-companion] [FAULT] %s tick=%d count=%d (%d since the last line): %s",
    ctx, game.tick, storage.fault_counts[ctx], line.held, tostring(msg)))
  line.tick, line.held = game.tick, 0
end

-- RARE-SYMPTOM SAVE-FOR-LATER-REVIEW (2026-07-19/20, Zdendys's own decision --
-- see STATUS.md's "Rare/hard-to-reproduce symptoms" section for the full code
-- table): for a small set of low-frequency, hard-to-repro bugs, don't chase them
-- live -- instead, save the game the MOMENT detection code recognizes one
-- happening, named after the symptom's code, so Zdendys can load that exact
-- state later and inspect it visually at his own pace. `game.server_save(name)`
-- (confirmed live, 2026-07-19/20: works under this headless/RCON-driven setup,
-- completes effectively synchronously for a normal-sized save, and a slash in
-- the name genuinely creates a real subdirectory under ~/.factorio/saves/ --
-- not silently flattened/sanitized as originally suspected).
--
-- DEBOUNCED per code (not per call): a genuinely rare symptom firing twice in
-- quick succession (e.g. the SAME stall being logged on consecutive ticks by
-- more than one check) must not spam a save every single time -- one save per
-- code per RARE_SYMPTOM_SAVE_COOLDOWN_TICKS is enough to capture the state for
-- review; repeats within the cooldown window are silently skipped (returns
-- false so a caller COULD log that distinctly if it ever mattered, though no
-- current caller does).
local RARE_SYMPTOM_SAVE_COOLDOWN_TICKS = 3600 -- ~60s at 60 UPS, regardless of game.speed
-- At most this many saves per code per game: each save pauses the server, and the file of a
-- code is one (the next save replaces it), so more would only cost pauses.
local RARE_SYMPTOM_MAX_SAVES = 3
function M.rare_symptom_save(code)
  storage.rare_symptom_last_save = storage.rare_symptom_last_save or {}
  storage.rare_symptom_save_count = storage.rare_symptom_save_count or {}
  local count = storage.rare_symptom_save_count[code] or 0
  if count >= RARE_SYMPTOM_MAX_SAVES then
    return false
  end
  local last = storage.rare_symptom_last_save[code]
  if last and (game.tick - last) < RARE_SYMPTOM_SAVE_COOLDOWN_TICKS then
    return false
  end
  storage.rare_symptom_last_save[code] = game.tick
  storage.rare_symptom_save_count[code] = count + 1
  game.server_save("rare_symptoms/" .. code) -- (one file per code: the next save replaces it)
  return true
end

return M
