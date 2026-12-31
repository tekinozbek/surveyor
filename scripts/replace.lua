-- Finds the player's old buildings that have to go when a plan is built over them. Only used
-- if the player asks for it. Nothing here removes anything, see scripts/build.lua for that.

local survey = require("scripts.survey")

local replace = {}

local STEPS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }
local BELTS = { belt = true, ["tunnel-in"] = true, ["tunnel-out"] = true }

local function id(x, y) return x .. "," .. y end

-- What a plan has on each tile, where its belts lead, and which way its underground belts and
-- pipes go from there.
local function map_plan(plan)
  local map = { at = {}, drops = {}, ways = {} }
  for _, entity in ipairs(plan.entities) do
    local half = entity.size / 2
    for y = math.floor(entity.y - half + 0.01), math.ceil(entity.y + half - 0.01) - 1 do
      for x = math.floor(entity.x - half + 0.01), math.ceil(entity.x + half - 0.01) - 1 do map.at[id(x, y)] = entity end
    end
    local x, y, step = math.floor(entity.x), math.floor(entity.y), STEPS[entity.direction or 0]
    if entity.kind == "belt" or entity.kind == "tunnel-out" then map.drops[id(x + step[1], y + step[2])] = true end
    if entity.kind == "tunnel-in" then
      map.ways[id(x, y)] = entity.direction
    elseif entity.kind == "tunnel-out" or entity.kind == "pipe-tunnel" then
      map.ways[id(x, y)] = (entity.direction + 8) % 16
    end
  end
  return map
end

local function is_in_the_way(map, entity)
  local found = false
  survey.each_tile(entity, function(x, y) found = found or map.at[id(x, y)] ~= nil end)
  return found
end

-- Would the end of an underground belt or pipe pair up with one in the plan?
local function pairs_up(map, tunnel)
  local step = STEPS[tunnel.direction]
  for distance = 1, tunnel.distance do
    local place = id(tunnel.x + step[1] * distance, tunnel.y + step[2] * distance)
    local entity = map.at[place]
    if entity and (entity.kind == "pipe-tunnel") == (tunnel.is_pipe or false)
      and map.ways[place] == (tunnel.direction + 8) % 16 then return true end
  end
  return false
end

-- Would something that stays connect to the belts or pipes of the plan?
local function connects(map, entity, scope)
  local list = survey.new_list()
  survey.add_existing(list, entity, scope.belt, scope.pipe)
  for _, tile in ipairs(list.drops) do
    local there = map.at[id(tile.x, tile.y)]
    if there and BELTS[there.kind] then return true end
  end
  for _, tile in ipairs(list.belts) do
    if map.drops[id(tile.x, tile.y)] then return true end
  end
  for _, tile in ipairs(list.openings) do
    local there = map.at[id(tile.x, tile.y)]
    if there and (there.kind == "pipe" or there.kind == "drill"
      or there.kind == "pipe-tunnel" and there.direction == tile.direction) then return true end
  end
  for _, tunnel in ipairs(list.tunnels) do
    if pairs_up(map, tunnel) then return true end
  end
  return false
end

-- Can this drill mine any of these ores? One for ore can't use an oil well, for example.
local function can_mine(prototype, ores)
  for _, name in ipairs(ores) do
    if prototype.resource_categories[prototypes.entity[name].resource_category] then return true end
  end
  return false
end

-- Is this a drill, or the ghost of one, that mines the same ore or wells as the plan?
local function mines_same_ore(entity, surface, scope)
  local prototype = entity.type == "entity-ghost" and entity.ghost_prototype or entity.prototype
  if prototype.type ~= "mining-drill" or not can_mine(prototype, scope.ores) then return false end
  local radius, position, selected = prototype.get_mining_drill_radius(), entity.position, scope.selected
  for _, well in ipairs(scope.added or {}) do
    if math.abs(well.x - position.x) <= radius and math.abs(well.y - position.y) <= radius then return true end
  end
  local left, top = math.max(position.x - radius, selected[1][1]), math.max(position.y - radius, selected[1][2])
  local right, bottom = math.min(position.x + radius, selected[2][1]), math.min(position.y + radius, selected[2][2])
  if left >= right or top >= bottom then return false end
  return surface.count_entities_filtered({
    area = { { left, top }, { right, bottom } }, type = "resource", name = scope.ores, limit = 1,
  }) > 0
end

-- Lists the buildings of this force to take down for a plan: what is in its way, what would
-- connect to its belts or pipes, and the drills on the same ore. scope: from survey.request.
function replace.find(plan, surface, force, scope)
  local map, list = map_plan(plan), {}
  for _, entity in ipairs(survey.near(surface, scope.area, scope.belt, scope.pipe)) do
    if survey.is_old(entity, force) and not entity.to_be_deconstructed()
      and (is_in_the_way(map, entity) or mines_same_ore(entity, surface, scope) or connects(map, entity, scope)) then
      list[#list + 1] = entity
    end
  end
  return list
end

-- Text that differs whenever other buildings have to go.
function replace.signature(list)
  local parts = {}
  for i, entity in ipairs(list) do
    local position = entity.position
    local name = entity.type == "entity-ghost" and "ghost of " .. entity.ghost_prototype.name or entity.name
    parts[i] = name .. " " .. position.x .. "," .. position.y .. " " .. entity.direction
  end
  table.sort(parts)
  return table.concat(parts, "/")
end

return replace
