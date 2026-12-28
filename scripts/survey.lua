-- Reads ore and obstacles from the game world into plain tables for the planner.

local layout = require("planner.layout")
local wells = require("planner.wells")

local survey = {}

-- These move away or get picked up, so they never block a plan.
local MOBILE = {
  ["character"] = true, ["unit"] = true, ["car"] = true, ["spider-vehicle"] = true, ["spider-unit"] = true,
  ["spider-leg"] = true, ["segmented-unit"] = true, ["segment"] = true, ["item-entity"] = true,
}

-- How far apart two wells of one oil field can be, from centre to centre.
local MISSED_DISTANCE = 28

-- The planner looks at every tile of the rectangle around the ore, also at the empty ones. So
-- patches that are far apart would take very long together. This many tiles are enough for the
-- largest patches.
local MAX_ORE_AREA = 40000

-- How long to use the same ore again, in ticks: one minute.
local ORE_TICKS = 3600

-- Robots clear these out of the way.
survey.clearable = { "tree", "simple-entity" }

local function gives_only(prototype, kind)
  local products = prototype.mineable_properties.products
  if not products then return false end
  for _, product in ipairs(products) do
    if product.type ~= kind then return false end
  end
  return #products > 0
end

local function is_solid(prototype) return gives_only(prototype, "item") end

-- Is this a well, such as crude oil?
function survey.is_well(name)
  return gives_only(prototypes.entity[name], "fluid")
end

-- The fluid a drill needs to mine this ore, or nil.
function survey.required_fluid(name)
  return prototypes.entity[name].mineable_properties.required_fluid
end

-- Returns a function that says if the force has explored the map at a position. What is
-- elsewhere must stay a secret. Without a force, everything counts as explored.
local function new_chart(surface, force)
  local known = {}
  return function(position)
    if not force then return true end
    local x, y = math.floor(position.x / 32), math.floor(position.y / 32)
    local id = x * 131072 + y -- the map is at most 62,500 chunks wide
    if known[id] == nil then known[id] = force.is_chunk_charted(surface, { x = x, y = y }) end
    return known[id]
  end
end

-- Lists the ores and wells in an area that the force has explored, most common first, and
-- counts them.
function survey.ores(surface, area, force)
  local counts, names, is_charted = {}, {}, new_chart(surface, force)
  for _, entity in ipairs(surface.find_entities_filtered({ area = area, type = "resource" })) do
    local name = entity.name
    if not is_charted(entity.position) then
      -- Skip it.
    elseif counts[name] then
      counts[name] = counts[name] + 1
    elseif is_solid(entity.prototype) or survey.is_well(name) then
      counts[name] = 1
      names[#names + 1] = name
    end
  end
  table.sort(names, function(a, b)
    if counts[a] ~= counts[b] then return counts[a] > counts[b] end
    return a < b
  end)
  return names, counts
end

function survey.overlaps(layers, other)
  for layer in pairs(other) do
    if layers[layer] then return true end
  end
  return false
end

function survey.is_clearable(entity)
  if entity.type == "tree" then return true end
  return entity.type == "simple-entity" and entity.minable
end

-- Calls visit(x, y) for each tile that a collision box touches.
local function each_tile_of(box, visit)
  local left, top, right, bottom = box.left_top.x, box.left_top.y, box.right_bottom.x, box.right_bottom.y
  if box.orientation and box.orientation ~= 0 then
    -- Turned boxes, such as cliffs: use the upright box around them.
    local angle = box.orientation * 2 * math.pi
    local cos, sin = math.abs(math.cos(angle)), math.abs(math.sin(angle))
    local cx, cy = (left + right) / 2, (top + bottom) / 2
    local half_x, half_y = (right - left) / 2, (bottom - top) / 2
    local wide, tall = half_x * cos + half_y * sin, half_x * sin + half_y * cos
    left, top, right, bottom = cx - wide, cy - tall, cx + wide, cy + tall
  end
  for y = math.floor(top + 0.01), math.ceil(bottom - 0.01) - 1 do
    for x = math.floor(left + 0.01), math.ceil(right - 0.01) - 1 do visit(x, y) end
  end
end

-- The same for an entity. A curved rail has two boxes, and a tile that both touch comes twice.
function survey.each_tile(entity, visit)
  each_tile_of(entity.bounding_box, visit)
  if entity.secondary_bounding_box then each_tile_of(entity.secondary_bounding_box, visit) end
end

-- What an old outpost is made of. Other buildings always stay, such as chests and walls.
local OUTPOST = {
  ["mining-drill"] = true, ["transport-belt"] = true, ["underground-belt"] = true, ["splitter"] = true,
  ["lane-splitter"] = true, ["loader"] = true, ["loader-1x1"] = true, ["inserter"] = true, ["pipe"] = true,
  ["pipe-to-ground"] = true, ["electric-pole"] = true, ["beacon"] = true,
}

-- May this be taken down to build over it? force: whose buildings may go, or nil for none.
function survey.is_old(entity, force)
  if not force then return false end
  local is_ghost = entity.type == "entity-ghost"
  return OUTPOST[is_ghost and entity.ghost_type or entity.type] == true and entity.force.name == force.name
    and (is_ghost or entity.minable)
end

-- All tiles in the area where the named entities can't be built. old_force: plan as if the old
-- outposts of this force weren't there, or nil.
function survey.blocked(surface, area, entity_names, old_force)
  local layers = {}
  for _, name in ipairs(entity_names) do
    for layer in pairs(prototypes.entity[name].collision_mask.layers) do layers[layer] = true end
  end

  local seen, blocked = {}, {}
  local function block(x, y)
    local column = seen[x]
    if not column then
      column = {}
      seen[x] = column
    end
    if not column[y] then
      column[y] = true
      blocked[#blocked + 1] = { x = x, y = y }
    end
  end

  for _, tile in ipairs(surface.find_tiles_filtered({ area = area, collision_mask = layers })) do
    local position = tile.position
    block(position.x, position.y)
  end
  -- Leaving out the ore here saves asking for the type of each tile of it.
  for _, entity in ipairs(surface.find_entities_filtered({ area = area, type = "resource", invert = true })) do
    local kind = entity.type
    if kind ~= "tile-ghost" and not MOBILE[kind] then
      local prototype = kind == "entity-ghost" and entity.ghost_prototype or entity.prototype
      if survey.overlaps(layers, prototype.collision_mask.layers)
        and not survey.is_clearable(entity) and not entity.to_be_deconstructed()
        and not survey.is_old(entity, old_force) then
        survey.each_tile(entity, block)
      end
    end
  end
  return blocked, seen
end

local STEPS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }

local BELT_TYPES = {
  ["transport-belt"] = true, ["underground-belt"] = true, ["splitter"] = true, ["lane-splitter"] = true,
  ["loader"] = true, ["loader-1x1"] = true, ["linked-belt"] = true,
}

local function each_fluid_box(prototype, visit)
  for _, box in ipairs(prototype.fluidbox_prototypes) do visit(box) end
  local source = prototype.fluid_energy_source_prototype
  if source then
    visit(source.fluid_box)
    if source.output_fluid_box then visit(source.output_fluid_box) end
  end
end

-- Adds the tiles where a pipe would connect to this entity, and the ends of underground pipes.
local function add_connections(list, entity, prototype, distance)
  local facing, position = entity.direction, entity.position
  if facing % 4 ~= 0 then return end
  each_fluid_box(prototype, function(box)
    for _, connection in ipairs(box.pipe_connections) do
      local offset, direction = connection.positions[facing / 4 + 1], connection.direction
      local dx, dy = offset.x, offset.y
      if entity.mirroring then
        -- Mirrored left to right before it is turned.
        direction = (16 - direction) % 16
        if facing % 8 == 0 then dx = -dx else dy = -dy end
      end
      direction = (direction + facing) % 16
      local x, y, step = math.floor(position.x + dx), math.floor(position.y + dy), STEPS[direction]
      if connection.connection_type == "normal" and step then
        list.openings[#list.openings + 1] = { x = x + step[1], y = y + step[2], direction = (direction + 8) % 16 }
      elseif connection.connection_type == "underground" and step then
        list.tunnels[#list.tunnels + 1] = {
          x = x, y = y, direction = direction, is_pipe = true,
          distance = math.max(distance, connection.max_underground_distance or 0),
        }
      end
    end
  end)
end

-- Adds the tiles of a belt, and where it leads. underground: the name of the underground belt
-- in the plan, which only connects to its own kind.
local function add_belt(list, entity, prototype, kind, underground)
  local direction, own = entity.direction, {}
  local is_entrance = kind == "underground-belt" and entity.belt_to_ground_type == "input"
  survey.each_tile(entity, function(x, y)
    own[x .. "," .. y] = true
    list.belts[#list.belts + 1] = { x = x, y = y }
  end)
  local step = STEPS[direction]
  if not step then return end
  survey.each_tile(entity, function(x, y)
    if prototype.name == underground then
      list.tunnels[#list.tunnels + 1] = {
        x = x, y = y, direction = is_entrance and direction or (direction + 8) % 16,
        distance = prototype.max_underground_distance,
      }
    end
    x, y = x + step[1], y + step[2]
    if not is_entrance and not own[x .. "," .. y] then list.drops[#list.drops + 1] = { x = x, y = y } end
  end)
end

function survey.new_list() return { openings = {}, belts = {}, drops = {}, tunnels = {} } end

-- Adds what new belts and pipes could connect to on this entity.
function survey.add_existing(list, entity, belt, pipe)
  local kind, prototype = entity.type, entity.prototype
  if kind == "entity-ghost" then kind, prototype = entity.ghost_type, entity.ghost_prototype end
  if pipe then add_connections(list, entity, prototype, pipe.underground_distance or 0) end
  if belt and BELT_TYPES[kind] then
    add_belt(list, entity, prototype, kind, belt.underground)
  elseif belt and (kind == "mining-drill" or kind == "inserter") and entity.type ~= "entity-ghost" then
    local drop = entity.drop_position
    list.drops[#list.drops + 1] = { x = math.floor(drop.x), y = math.floor(drop.y) }
  end
end

-- What stands in an area, and so close to it that an underground belt or pipe can reach in.
function survey.near(surface, area, belt, pipe)
  local more = math.max(1, belt and belt.underground_distance or 0, pipe and pipe.underground_distance or 0)
  local wide = { { area[1][1] - more, area[1][2] - more }, { area[2][1] + more, area[2][2] + more } }
  return surface.find_entities_filtered({ area = wide, type = { "resource", "tree" }, invert = true })
end

-- Lists what new belts and pipes in an area could connect to, see planner/existing.lua.
-- belt, pipe: what the plan uses, or nil. old_force: as for survey.blocked.
function survey.existing(surface, area, belt, pipe, old_force)
  local list = survey.new_list()
  for _, entity in ipairs(survey.near(surface, area, belt, pipe)) do
    local kind = entity.type == "entity-ghost" and entity.ghost_type or entity.type
    if not MOBILE[kind] and kind ~= "tile-ghost" and not entity.to_be_deconstructed()
      and not survey.is_old(entity, old_force) then survey.add_existing(list, entity, belt, pipe) end
  end
  return list
end

-- An area in the form that this file uses, with numbers only.
local function corners(area)
  local a, b = area.left_top or area[1], area.right_bottom or area[2]
  return { { a.x or a[1], a.y or a[2] }, { b.x or b[1], b.y or b[2] } }
end

local function add_pipes(names, pipe)
  if not pipe then return end
  names[#names + 1] = pipe.name
  if pipe.underground then names[#names + 1] = pipe.underground end
end

local function add_poles(names, poles)
  for _, pole in ipairs(poles) do names[#names + 1] = pole.name end
end

-- Text that differs whenever something was built or removed that new belts or pipes could
-- connect to. found: from survey.existing.
function survey.signature(found)
  local parts = {}
  for _, name in ipairs({ "openings", "belts", "drops", "tunnels" }) do
    local tiles = {}
    for i, tile in ipairs(found[name]) do tiles[i] = tile.x .. "," .. tile.y .. "," .. (tile.direction or "") end
    table.sort(tiles)
    parts[#parts + 1] = table.concat(tiles, " ")
  end
  return table.concat(parts, "/")
end

-- Reads the ore for a request. margin: how far around the ore to look for other ores.
-- Returns nil and an error code if there is nothing to plan.
local function read_ore(surface, area, target, mixed, drill, margin, force)
  local categories = prototypes.entity[drill.name].resource_categories
  local resources, mining_time = {}, {}
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  local mined, is_listed, fluid_ores, is_charted = {}, {}, {}, new_chart(surface, force)
  local is_wanted = { [target] = true }
  for _, name in ipairs(mixed or {}) do is_wanted[name] = true end

  -- There can be thousands of these, so ask the game only once for each kind.
  local can_mine, solid = {}, {}
  local function learn(name)
    local prototype = prototypes.entity[name]
    can_mine[name] = categories[prototype.resource_category] == true
    solid[name] = is_solid(prototype)
    mining_time[name] = prototype.mineable_properties.mining_time
  end

  local function add(entity, name)
    local position = entity.position
    local x, y = math.floor(position.x), math.floor(position.y)
    resources[#resources + 1] = { x = x, y = y, name = name, amount = entity.amount }
    return x, y
  end

  for _, entity in ipairs(surface.find_entities_filtered({ area = area, type = "resource" })) do
    local name = entity.name
    if can_mine[name] == nil then learn(name) end
    if is_wanted[name] and solid[name] and can_mine[name] and is_charted(entity.position) then
      if not is_listed[name] then
        is_listed[name] = true
        mined[#mined + 1] = name
        fluid_ores[name] = survey.required_fluid(name) ~= nil or nil
      end
      local x, y = add(entity, name)
      x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x), math.max(y1, y)
    end
  end
  if #resources == 0 then return nil, "no-resources" end
  if (x1 - x0 + 1) * (y1 - y0 + 1) > MAX_ORE_AREA then return nil, "too-far-apart" end

  local around = { { x0 - margin, y0 - margin }, { x1 + margin + 1, y1 + margin + 1 } }

  -- Other ores nearby, which drills must not reach. A mix has only the ores that the player selected.
  for _, entity in ipairs(surface.find_entities_filtered({ area = around, type = "resource" })) do
    local name = entity.name
    if can_mine[name] == nil then learn(name) end
    if not is_listed[name] and can_mine[name] then
      add(entity, name)
      resources[#resources].is_foreign = true
    end
  end

  return {
    resources = resources, mined = mined, mining_time = mining_time, fluid_ores = fluid_ores, around = around,
    target = target, is_mixed = mixed ~= nil, drill = drill.name, margin = margin, tick = game.tick,
    count = surface.count_entities_filtered({ area = around, type = "resource" }),
  }
end

-- Can the ore from before be used again? Not if a tile is gone. That drills have taken some ore from
-- the others since then makes next to no difference to a plan.
local function is_still_there(surface, ore, target, mixed, drill, margin)
  return ore.target == target and ore.is_mixed == (mixed ~= nil) and ore.drill == drill.name and ore.margin == margin
    and game.tick - ore.tick < ORE_TICKS
    and surface.count_entities_filtered({ area = ore.around, type = "resource" }) == ore.count
end

-- Builds the planner's request, apart from the player's layout choices. Also returns its
-- scope, which says what it looked at, or an error code if there is no request.
-- area: what the player selected. target: the ore to mine. mixed: the names of all ores to mine
-- together, or nil for only the target. pipe: only if it needs a fluid.
-- poles: the pole to use, or several for the planner to choose from. Empty if none is needed.
-- old_force: as for survey.blocked. force: only plan ore that this force has explored.
-- before: the scope of the last request for this selection, or nil. Reading thousands of tiles of
-- ore takes a while, so that ore is used again if it is still there.
function survey.request(surface, area, target, mixed, drill, belt, poles, pipe, old_force, force, before)
  local margin = layout.margin(drill)
  for _, pole in ipairs(poles) do margin = math.max(margin, layout.margin(drill, pole)) end
  local ore = before and before.ore
  if not (ore and is_still_there(surface, ore, target, mixed, drill, margin)) then
    local problem
    ore, problem = read_ore(surface, area, target, mixed, drill, margin, force)
    if not ore then return nil, problem end
  end
  local around = ore.around

  local names = { drill.name, belt.name }
  if belt.underground then names[#names + 1] = belt.underground end
  add_poles(names, poles)
  add_pipes(names, pipe)
  return {
    resources = ore.resources, blocked = survey.blocked(surface, around, names, old_force),
    existing = survey.existing(surface, around, belt, pipe, old_force),
    target = target, allow_mixed = mixed ~= nil, mining_time = ore.mining_time,
    drill = drill, belt = belt, pole = #poles == 1 and poles[1] or nil, poles = #poles > 1 and poles or nil,
    pipe = pipe, fluid_ores = pipe and ore.fluid_ores,
  }, { area = around, selected = corners(area), ores = ore.mined, belt = belt, pipe = pipe,
    resources = ore.resources, drill = drill, ore = ore }
end

-- Can one drill mine all of these ores, with one fluid at most?
function survey.can_mix(names)
  local category, fluid
  for _, name in ipairs(names) do
    local own = prototypes.entity[name].resource_category
    local needed = survey.required_fluid(name)
    if category and own ~= category or fluid and needed and needed ~= fluid then return false end
    category, fluid = own, fluid or needed
  end
  return #names > 1
end

local function around_point(x, y, distance)
  return { { x - distance, y - distance }, { x + distance, y + distance } }
end

-- The wells of one kind in an area, and the `added` ones outside of it.
local function find_wells(surface, area, target, added, force)
  local list, seen = {}, {}
  local is_charted = new_chart(surface, force)
  local function look(where)
    for _, entity in ipairs(surface.find_entities_filtered({ area = where, type = "resource" })) do
      local id = entity.position.x .. "," .. entity.position.y
      if entity.name == target and not seen[id] and is_charted(entity.position) then
        seen[id] = true
        list[#list + 1] = entity
      end
    end
  end
  look(area)
  for _, well in ipairs(added or {}) do look(around_point(well.x, well.y, 0.1)) end
  return list, seen
end

-- Is there a pumpjack on this well already, apart from one that is going to be replaced?
local function is_in_use(surface, position, old_force)
  local found = surface.find_entities_filtered({
    area = around_point(position.x, position.y, 0.1), type = { "mining-drill", "entity-ghost" },
  })
  for _, entity in ipairs(found) do
    local kind = entity.type == "entity-ghost" and entity.ghost_type or entity.type
    if kind == "mining-drill" and not survey.is_old(entity, old_force) then return true end
  end
  return false
end

-- Lists wells that the player may have missed: of the same kind, near a selected one or near
-- another missed one, and not in use. Only looks where the force has charted the map. most: how
-- many to list, the ones closest to the selected wells first.
function survey.missed_wells(surface, force, area, target, added, most, old_force)
  local queue, seen = find_wells(surface, area, target, added, force)
  local missed, head, is_charted = {}, 1, new_chart(surface, force)
  for i, entity in ipairs(queue) do queue[i] = entity.position end
  while queue[head] and #missed < most do
    local from = queue[head]
    head = head + 1
    local near = surface.find_entities_filtered({ area = around_point(from.x, from.y, MISSED_DISTANCE), type = "resource" })
    for _, entity in ipairs(near) do
      local position = entity.position
      local id, dx, dy = position.x .. "," .. position.y, position.x - from.x, position.y - from.y
      if entity.name == target and not seen[id] and dx * dx + dy * dy <= MISSED_DISTANCE * MISSED_DISTANCE then
        seen[id] = true
        if #missed < most and is_charted(position) and not is_in_use(surface, position, old_force) then
          missed[#missed + 1] = { x = position.x, y = position.y }
          queue[#queue + 1] = position
        end
      end
    end
  end
  return missed
end

-- Builds the request for planner/wells.lua, and its scope like above. added: positions of
-- wells outside the area to use as well. poles: like above. force: only plan wells that this force has explored.
function survey.wells_request(surface, area, target, jack, poles, pipe, beacon, old_force, added, force)
  local list = {}
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, entity in ipairs((find_wells(surface, area, target, added, force))) do
    local prototype, position, amount = entity.prototype, entity.position, 0
    local mining = prototype.mineable_properties
    for _, product in ipairs(mining.products) do
      amount = amount + (product.amount or ((product.amount_min or 0) + (product.amount_max or 0)) / 2)
    end
    local yield = prototype.infinite_resource and entity.amount / prototype.normal_resource_amount or 1
    list[#list + 1] = {
      x = position.x, y = position.y,
      rate = amount * yield / mining.mining_time,
    }
    x0, y0 = math.min(x0, position.x), math.min(y0, position.y)
    x1, y1 = math.max(x1, position.x), math.max(y1, position.y)
  end
  if #list == 0 then return nil, "no-resources" end
  local names = { jack.name }
  add_poles(names, poles)
  if beacon then names[#names + 1] = beacon.name end
  add_pipes(names, pipe)
  local request = {
    wells = list, jack = jack, pole = #poles == 1 and poles[1] or nil, poles = #poles > 1 and poles or nil,
    pipe = pipe, beacon = beacon,
  }
  local margin = jack.size + 2 + wells.margin(request)
  local around = {
    { math.floor(x0) - margin, math.floor(y0) - margin }, { math.ceil(x1) + margin, math.ceil(y1) + margin },
  }
  request.blocked = survey.blocked(surface, around, names, old_force)
  request.existing = survey.existing(surface, around, nil, pipe, old_force)
  return request, { area = around, selected = corners(area), added = added, ores = { target }, pipe = pipe }
end

return survey
