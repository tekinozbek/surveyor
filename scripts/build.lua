-- Turns an approved plan into real ghosts.

local survey = require("scripts.survey")
local wires = require("scripts.wires")

local build = {}

local BELT_TYPES = { ["tunnel-in"] = "input", ["tunnel-out"] = "output" }

local function footprint(entity)
  local half = entity.size / 2
  return entity.x - half, entity.y - half, entity.x + half, entity.y + half
end

-- True if every part of the plan can still be built. old_force: as for survey.blocked.
function build.is_clear(plan, surface, old_force)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  local names, listed = {}, {}
  for _, entity in ipairs(plan.entities) do
    if not prototypes.entity[entity.name] then return false end
    local left, top, right, bottom = footprint(entity)
    x0, y0, x1, y1 = math.min(x0, left), math.min(y0, top), math.max(x1, right), math.max(y1, bottom)
    if not listed[entity.name] then
      listed[entity.name] = true
      names[#names + 1] = entity.name
    end
  end
  local _, blocked = survey.blocked(surface, { { x0, y0 }, { x1, y1 } }, names, old_force)
  for _, entity in ipairs(plan.entities) do
    local left, top, right, bottom = footprint(entity)
    for x = left, right - 1 do
      for y = top, bottom - 1 do
        if blocked[x] and blocked[x][y] then return false end
      end
    end
  end
  return true
end

local MODULE_INVENTORIES = { drill = "mining_drill_modules", beacon = "beacon_modules" }

-- Asks for the modules, the way a blueprint does. modules: a list of { slot, name }.
local function module_requests(modules, kind)
  local inventory = defines.inventory[MODULE_INVENTORIES[kind]]
  local requests, by_name = {}, {}
  for _, module in ipairs(modules) do
    local name = module.name
    if not by_name[name] then
      by_name[name] = {}
      requests[#requests + 1] = { id = { name = name }, items = { in_inventory = by_name[name] } }
    end
    table.insert(by_name[name], { inventory = inventory, stack = module.slot - 1, count = 1 })
  end
  return requests
end

-- Places the ghosts, and marks trees and rocks in the way for removal. It is one undo step
-- when a player is given. old: buildings to take down as well, from replace.find. Returns how
-- many ghosts were placed, and how many things in the way could not be marked for removal.
function build.place(plan, surface, force, player, old)
  local undo_index = player and 0 or nil
  local placed, refused, poles = 0, {}, {}
  local function next_step()
    if player then undo_index = 1 end
  end
  local function remove(entity)
    -- A big rock can be in the way of several things. Ask only once, and count it once.
    for _, other in ipairs(refused) do if other == entity then return end end
    if entity.order_deconstruction(force, player, undo_index) then next_step() end
    -- A ghost is gone right away, and anything else waits for robots.
    if entity.valid and not entity.to_be_deconstructed() then refused[#refused + 1] = entity end
  end

  for _, entity in ipairs(old or {}) do
    if entity.valid then remove(entity) end
  end
  for _, entity in ipairs(plan.entities) do
    local left, top, right, bottom = footprint(entity)
    local in_the_way = surface.find_entities_filtered({
      area = { { left + 0.01, top + 0.01 }, { right - 0.01, bottom - 0.01 } }, type = survey.clearable,
    })
    for _, obstacle in ipairs(in_the_way) do
      if obstacle.valid and survey.is_clearable(obstacle) and not obstacle.to_be_deconstructed() then remove(obstacle) end
    end
    local ghost = surface.create_entity({
      name = "entity-ghost", inner_name = entity.name, position = { entity.x, entity.y },
      direction = entity.direction, mirror = entity.mirror, type = BELT_TYPES[entity.kind], force = force,
      player = player, undo_index = undo_index,
    })
    if ghost then
      if entity.modules and #entity.modules > 0 then
        ghost.insert_plan = module_requests(entity.modules, entity.kind)
      end
      if entity.kind == "pole" then poles[#poles + 1] = ghost end
      placed = placed + 1
      next_step()
      -- Other mods can build the ghost right away, and then it is gone. So it gets its modules first.
      script.raise_script_built({ entity = ghost })
    end
  end
  local left = {}
  for _, pole in ipairs(poles) do
    if pole.valid then left[#left + 1] = pole end
  end
  wires.join(left)
  return placed, #refused
end

return build
