-- Her body replaced for the engine's selection fault (the gather's mine state,
-- queues_gather_mine.lua) -- the one thing it is replaced for.
--
-- Why: now and then a character's selection takes no entity any more: every tile in reach refuses
-- it, at every try, while the same tile is taken at once by a new character under the same companion
-- id. No handler of the mod causes it; the cause inside the engine is not known. A gather then stands
-- at good ore for ever.
-- What: a new character on the very spot of the old one, with its health, all she carries, her name
-- and colour: nothing a player could gain by it. A walk that stalls, a tile no route reaches and
-- mining that brings nothing are no such fault: their tile is given up instead.
local u = require("commands.init")
local carry = require("commands.inventory_carry")

local M = {}

-- The new character `e` made hers: its colour, health and everything held aside from the old body.
local function take_over(cid, c, e, health, held)
  e.color = c.color
  carry.release(held, e, cid)
  e.health = health
  c.entity = e
  c.label = u.render_label(e, c.name, c.color)
end

-- Her character destroyed and a new one made in its place; `why` for the log.
-- @return boolean false when no new character came (she then reads as dead, what she carried spilled)
function M.respawn(cid, c, why)
  local old = c.entity
  local pos, surf, force, health = old.position, old.surface, old.force, old.health
  -- (everything she carries is held aside: the old body's inventories end with it)
  local held = carry.hold(old, cid)
  if c.label and c.label.valid then
    c.label.destroy()
  end
  old.destroy()
  local e = surf.create_entity { name = "character", position = pos, force = force }
  if not e then
    local spilled = carry.spill_hold(held, surf, pos)
    u.log_error(
      string.format(
        "respawn: no new character for companion %d at (%.1f,%.1f) (%s) -- she is WITHOUT AN ENTITY "
          .. "and reads as dead; her %d carried stack(s) were spilled there",
        cid,
        pos.x,
        pos.y,
        why,
        spilled
      ),
      "gather_queue"
    )
    return false
  end
  take_over(cid, c, e, health, held)
  u.log_error(
    string.format(
      "respawn: companion %d's character replaced at (%.1f,%.1f), health %.0f kept: %s",
      cid,
      pos.x,
      pos.y,
      health,
      why
    ),
    "gather_queue"
  )
  game.print(
    "[" .. (c.name or ("#" .. cid)) .. "'s character replaced: " .. why .. "]",
    u.print_color(u.COLORS.system)
  )
  return true
end

-- A tile in her reach, nothing standing on it, refused the selection for a gather's whole retry
-- budget: her body replaced. The fault is there for every tile or for none, so the first refusal
-- counts; a body made for it that has selected nothing yet is not replaced in its turn -- a new one
-- is no cure then, and the tile is given up --, in this gather and in the ones after it.
-- @return boolean true when it was replaced: the tile is judged again by the new body
function M.selection_failed(cid, c)
  if c.unproven_body == c.entity then
    return false
  end
  if not M.respawn(cid, c, "its selection takes no entity") then
    return false
  end
  c.unproven_body = c.entity
  return true
end

-- A selection of companion `c` took: her body is sound.
function M.selection_took(c)
  c.unproven_body = nil
end

return M
