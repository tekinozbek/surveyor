-- A small stand-in for the parts of Factorio's API the mod uses, so the scripts
-- can run under plain Lua. Reading anything it doesn't know is an error, which
-- catches typing mistakes and missing checks. It is not a substitute for
-- playing: it knows nothing about drawing, robots or real maps.

local fake = {}

local MISSING = {} -- marks fields that exist in the game but are nil here

local function strict(kind, fields)
  return setmetatable({}, {
    __index = function(_, key)
      local value = fields[key]
      if value == nil then error(kind .. " has no field '" .. tostring(key) .. "'", 2) end
      if value == MISSING then return nil end
      return value
    end,
    __newindex = function(_, key, value)
      if value == nil then value = MISSING end
      fields[key] = value
    end,
    __pairs = function() return next, fields end,
  })
end

local BUILDING = { layers = { object = true, player = true, water_tile = true } }

local function entity_prototype(name, kind, fields)
  local base = {
    name = name, localised_name = { "entity-name." .. name }, type = kind, hidden = false, tile_width = 1, tile_height = 1, collision_mask = BUILDING,
    items_to_place_this = { { name = name, count = 1 } }, electric_energy_source_prototype = MISSING,
    effect_receiver = MISSING, drops_full_belt_stacks = MISSING, related_underground_belt = MISSING,
    vector_to_place_result = MISSING, resource_category = MISSING, allowed_effects = MISSING,
    allowed_module_categories = MISSING, module_inventory_size = MISSING, fluidbox_prototypes = {},
    fluid_energy_source_prototype = MISSING, surface_conditions = MISSING,
  }
  for key, value in pairs(fields) do base[key] = value end
  return strict(name, base)
end

-- One fluid box, from the places and directions of its connections when facing north.
local function fluid_box(flow, connections)
  local list = {}
  for i, connection in ipairs(connections) do
    local x, y = connection[1], connection[2]
    list[i] = {
      direction = connection[3], connection_type = "normal", flow_direction = flow,
      positions = { { x = x, y = y }, { x = -y, y = x }, { x = -x, y = -y }, { x = y, y = -x } },
    }
  end
  return { pipe_connections = list }
end

local function pipe_box()
  return fluid_box("input-output", { { 0, 0, 0 }, { 0, 0, 4 }, { 0, 0, 8 }, { 0, 0, 12 } })
end

local function pipe_to_ground_box(distance)
  local box = fluid_box("input-output", { { 0, 0, 0 }, { 0, 0, 8 } })
  box.pipe_connections[2].connection_type, box.pipe_connections[2].max_underground_distance = "underground", distance
  return box
end

local function drill(name, size, radius, speed, electric, vector, boxes)
  return entity_prototype(name, "mining-drill", {
    tile_width = size, tile_height = size, mining_speed = speed, vector_to_place_result = vector,
    resource_categories = { ["basic-solid"] = true }, get_mining_drill_radius = function() return radius end,
    electric_energy_source_prototype = electric and {} or MISSING, fluidbox_prototypes = boxes or {},
    uses_force_mining_productivity_bonus = true,
  })
end

local function pole(name, size, supply, wire)
  return entity_prototype(name, "electric-pole", {
    tile_width = size, tile_height = size,
    get_supply_area_distance = function() return supply end, get_max_wire_distance = function() return wire end,
  })
end

local function resource(name, category, product, fluid)
  return entity_prototype(name, "resource", {
    resource_category = category, items_to_place_this = MISSING, collision_mask = { layers = { resource = true } },
    mineable_properties = { mining_time = 1, required_fluid = fluid, products = { { type = product, name = name, amount = 10 } } },
    infinite_resource = product == "fluid", normal_resource_amount = 1000,
  })
end

local function each_filtered(entities, wanted)
  local found = {}
  for name, prototype in pairs(entities) do
    if prototype.type == wanted then found[name] = prototype end
  end
  return found
end

-- Resets the whole pretend game and returns handles for the test to use.
function fake.new()
  local underground = entity_prototype("underground-belt", "underground-belt", { max_underground_distance = 5 })
  local entities = {
    ["burner-mining-drill"] = drill("burner-mining-drill", 2, 0.99, 0.25, false, { -0.35, -1.3 }),
    ["electric-mining-drill"] = drill("electric-mining-drill", 3, 2.49, 0.5, true, { 0, -1.85 },
      { fluid_box("input-output", { { -1, 0, 12 }, { 1, 0, 4 }, { 0, 1, 8 } }) }),
    ["big-mining-drill"] = drill("big-mining-drill", 5, 6.49, 2.5, true, { 0, -2.85 },
      { fluid_box("input-output", { { -2, -1, 12 }, { 2, -1, 4 }, { 1, 2, 8 }, { -1, 2, 8 } }) }),
    ["pumpjack"] = drill("pumpjack", 3, 0.49, 1, true, { 0, 0 }, { fluid_box("output", { { 1, -1, 0 } }) }),
    ["pipe"] = entity_prototype("pipe", "pipe", { fluidbox_prototypes = { pipe_box() } }),
    ["pipe-to-ground"] = entity_prototype("pipe-to-ground", "pipe-to-ground",
      { max_underground_distance = 10, fluidbox_prototypes = { pipe_to_ground_box(10) } }),
    ["transport-belt"] = entity_prototype("transport-belt", "transport-belt",
      { belt_speed = 0.03125, related_underground_belt = underground }),
    ["underground-belt"] = underground,
    ["small-electric-pole"] = pole("small-electric-pole", 1, 2.5, 7.5),
    ["medium-electric-pole"] = pole("medium-electric-pole", 1, 3.5, 9),
    ["big-electric-pole"] = pole("big-electric-pole", 2, 2, 32),
    ["substation"] = pole("substation", 2, 9, 18),
    ["beacon"] = entity_prototype("beacon", "beacon", {
      tile_width = 3, tile_height = 3, electric_energy_source_prototype = {}, distribution_effectivity = 1.5,
      profile = { 1, 0.7, 0.55 }, module_inventory_size = 2, allowed_effects = { speed = true, consumption = true },
      get_supply_area_distance = function() return 3 end,
    }),
    ["iron-ore"] = resource("iron-ore", "basic-solid", "item"),
    ["copper-ore"] = resource("copper-ore", "basic-solid", "item"),
    ["uranium-ore"] = resource("uranium-ore", "basic-solid", "item", "sulfuric-acid"),
    ["crude-oil"] = resource("crude-oil", "basic-fluid", "fluid"),
    ["tree"] = entity_prototype("tree", "tree", {}),
    ["inserter"] = entity_prototype("inserter", "inserter", {}),
    ["stone-wall"] = entity_prototype("stone-wall", "wall", {}),
  }
  entities["big-mining-drill"].drops_full_belt_stacks = true
  entities["pumpjack"].resource_categories = { ["basic-fluid"] = true }
  for _, name in ipairs({ "burner-mining-drill", "electric-mining-drill", "big-mining-drill", "pumpjack" }) do entities[name].use_mirroring = true end
  for name, slots in pairs({ ["electric-mining-drill"] = 3, ["big-mining-drill"] = 4, ["pumpjack"] = 2 }) do
    entities[name].module_inventory_size = slots
    entities[name].allowed_effects = { speed = true, productivity = true, consumption = true, quality = true }
    entities[name].effect_receiver = {
      base_effect = {}, uses_module_effects = true, uses_beacon_effects = true,
      consumption_limits = { low = -0.8, high = 1000 }, speed_limits = { low = -0.8, high = 1000 },
    }
  end

  local items = {}
  for name, effects in pairs({
    ["speed-module"] = { speed = 0.2, consumption = 0.5 }, ["speed-module-2"] = { speed = 0.3, consumption = 0.6 },
    ["efficiency-module"] = { consumption = -0.3 }, ["productivity-module"] = { productivity = 0.04, consumption = 0.4, speed = -0.05 },
  }) do
    items[name] = strict(name, { name = name, type = "module", hidden = false, category = "any", module_effects = effects })
  end

  local world = { properties = { pressure = 1000 }, entities = {}, water = {}, drawn = {}, texts = {}, locked = {}, uncharted = {}, draw_limit = math.huge }

  local recipes = setmetatable({}, { __index = function(_, name)
    if not entities[name] and not items[name] then return nil end
    return { enabled = not world.locked[name], hidden = false }
  end })
  local force = strict("force", {
    name = "player", recipes = recipes, mining_drill_productivity_bonus = 0.1, belt_stack_size_bonus = 0,
    beacon_distribution_modifier = 0,
    mining_with_fluid = true,
    is_chunk_charted = function(_, chunk) return not world.uncharted[chunk.x .. "," .. chunk.y] end,
  })

  -- fields: only what is different, such as a direction.
  function world.add(name, x, y, amount, changes)
    local prototype = entities[name]
    local fields = {
      name = name, type = prototype.type, force = force, prototype = prototype, position = { x = x + 0.5, y = y + 0.5 },
      amount = amount or 500, minable = true, valid = true, marked = false, direction = 0, mirroring = false,
      belt_to_ground_type = MISSING, secondary_bounding_box = MISSING, drop_position = { x = x + 0.5, y = y - 0.5 },
      bounding_box = { left_top = { x = x + 0.1, y = y + 0.1 }, right_bottom = { x = x + 0.9, y = y + 0.9 } },
    }
    for key, value in pairs(changes or {}) do fields[key] = value end
    fields.to_be_deconstructed = function() return fields.marked end
    fields.order_deconstruction = function() fields.marked = true return true end
    world.entities[#world.entities + 1] = strict(name, fields)
    return world.entities[#world.entities]
  end

  local function corners(area)
    local a, b = area.left_top or area[1], area.right_bottom or area[2]
    return a.x or a[1], a.y or a[2], b.x or b[1], b.y or b[2]
  end

  local surface = strict("surface", {
    index = 1, valid = true, get_property = function(name) return world.properties[name] end,
    find_entities_filtered = function(filter)
      local x0, y0, x1, y1 = corners(filter.area)
      local kinds = type(filter.type) == "string" and { filter.type } or filter.type
      local found = {}
      for _, entity in ipairs(world.entities) do
        local box = entity.bounding_box
        local wanted = not kinds
        for _, kind in ipairs(kinds or {}) do wanted = wanted or kind == entity.type end
        if filter.invert then wanted = not wanted end
        if wanted and box.right_bottom.x > x0 and box.left_top.x < x1
          and box.right_bottom.y > y0 and box.left_top.y < y1 then found[#found + 1] = entity end
      end
      return found
    end,
    count_entities_filtered = function(filter)
      local found = 0
      for _, entity in ipairs(world.surface.find_entities_filtered(filter)) do
        if not filter.name then found = found + 1 end
        for _, name in ipairs(filter.name or {}) do if entity.name == name then found = found + 1 end end
      end
      return found
    end,
    find_tiles_filtered = function(filter)
      local x0, y0, x1, y1 = corners(filter.area)
      local found = {}
      for _, tile in ipairs(world.water) do
        if filter.collision_mask.water_tile and tile.x >= x0 and tile.x < x1 and tile.y >= y0 and tile.y < y1 then
          found[#found + 1] = { position = tile }
        end
      end
      return found
    end,
    create_entity = function(options)
      assert(options.name == "entity-ghost" and entities[options.inner_name], "not a known ghost")
      local x, y = options.position[1], options.position[2]
      local half = entities[options.inner_name].tile_width / 2 - 0.1
      local ghost
      local connector = { connections = {}, can_wire_reach = function() return true end }
      connector.connect_to = function(target)
        table.insert(connector.connections, { target = target })
        table.insert(target.connections, { target = connector })
        return true
      end
      ghost = strict("ghost", {
        name = "entity-ghost", type = "entity-ghost", ghost_prototype = entities[options.inner_name], minable = true,
        ghost_type = entities[options.inner_name].type, prototype = MISSING, direction = options.direction or 0,
        mirroring = options.mirror or false, belt_to_ground_type = options.type, insert_plan = MISSING,
        force = options.force, options = options, position = { x = x, y = y }, to_be_deconstructed = function() return false end,
        bounding_box = { left_top = { x = x - half, y = y - half }, right_bottom = { x = x + half, y = y + half } },
        secondary_bounding_box = MISSING, unit_number = #world.entities + 1, get_wire_connector = function() return connector end,
      })
      connector.owner = ghost
      -- A ghost is gone as soon as it is marked.
      ghost.valid = true
      ghost.order_deconstruction = function()
        for i, entity in ipairs(world.entities) do
          if entity == ghost then table.remove(world.entities, i) end
        end
        ghost.valid = false
        return true
      end
      world.entities[#world.entities + 1] = ghost
      return world.entities[#world.entities]
    end,
  })

  -- GUI elements: children can be reached by name, like in the game.
  local function element(fields, parent)
    local children = {}
    local own = {
      valid = true, tags = {}, style = {}, state = false, selected_index = 0, enabled = true, name = "",
      location = MISSING, item = MISSING, elem_value = MISSING, caption = "", drag_target = MISSING, children = children,
    }
    for key, value in pairs(fields) do own[key] = value end
    own.style = {}
    own.add = function(child) return element(child, children) end
    local function invalidate(list)
      for i = #list, 1, -1 do
        invalidate(list[i].children)
        list[i].valid = false
        list[i] = nil
      end
    end
    own.force_auto_center, own.focus, own.select_all = function() end, function() end, function() end
    own.clear = function() invalidate(children) end
    own.destroy = function()
      invalidate(children)
      own.valid = false
      for i, sibling in ipairs(parent or {}) do
        if sibling.valid == false then table.remove(parent, i) break end
      end
    end
    local made = setmetatable({}, {
      __index = function(_, key)
        if own.valid == false and key ~= "valid" then error("used a GUI element that is gone", 2) end
        if own[key] == MISSING then return nil end
        for _, child in ipairs(children) do
          if child.name == key then return child end
        end
        if own[key] ~= nil then return own[key] end
        return nil
      end,
      -- Setting a style by name leaves a style object behind, as in the game.
      __newindex = function(_, key, value) if key == "style" then own.style = {} else own[key] = value end end,
    })
    if parent then parent[#parent + 1] = made end
    return made
  end

  local screen = element({ type = "screen" })
  local player = strict("player", {
    index = 1, valid = true, force = force, display_scale = 1, display_resolution = { width = 1920, height = 1080 }, gui = { screen = screen },
    clear_cursor = function() return true end,
    print = function(text) world.texts[#world.texts + 1] = text[1] end,
    create_local_flying_text = function(options) world.texts[#world.texts + 1] = options.text[1] end,
  })

  local handlers = {}
  storage = {}
  defines = {
    events = setmetatable({}, { __index = function(_, name) return name end }), inventory = { beacon_modules = 1, mining_drill_modules = 2 },
    wire_connector_id = { pole_copper = 5 },
  }
  log = function(text) world.logged = text end
  prototypes = {
    entity = entities, item = items,
    get_item_filtered = function(filters) return each_filtered(items, filters[1].type) end,
    get_entity_filtered = function(filters) return each_filtered(entities, filters[1].type) end,
    get_recipe_filtered = function(filters)
      local item = filters[1].elem_filters[1].name
      return { [item] = {} }
    end,
  }
  helpers = {
    is_valid_sprite_path = function(path) return not path:find("substation") end,
    table_to_json = function(value) world.exported = value return "json" end,
    encode_string = function(text) return "encoded " .. text end,
  }
  commands = { add_command = function(name, _, run) handlers[name] = run end }
  local function draw(options)
    assert(options.players[1] == player and options.surface == surface)
    if #world.drawn >= world.draw_limit then error("drawing failed on purpose") end
    local object = { valid = true, options = options }
    object.destroy = function() object.valid = false end
    world.drawn[#world.drawn + 1] = object
    return object
  end
  rendering = { draw_sprite = draw, draw_circle = draw }
  game = { tick = 0, surfaces = { surface }, get_player = function(index) return index == 1 and world.player or nil end }
  script = {
    active_mods = { surveyor = "1.0.0" },
    raise_script_built = function(event) if world.on_built then world.on_built(event.entity) end end,
    on_init = function(handler) handlers.init = handler end,
    on_configuration_changed = function(handler) handlers.changed = handler end,
    on_event = function(event, handler) handlers[event] = handler end,
  }

  world.surface, world.player, world.force, world.screen, world.handlers = surface, player, force, screen, handlers
  world.prototypes, world.make = entities, strict

  function world.fire(name, event)
    event = event or {}
    event.name, event.player_index = name, event.player_index or 1
    handlers[name](event)
  end

  function world.select(x0, y0, x1, y1)
    world.fire("on_player_selected_area", {
      item = "surveyor-tool", surface = surface,
      area = { left_top = { x = x0, y = y0 }, right_bottom = { x = x1, y = y1 } },
    })
  end

  function world.run(limit)
    for tick = 1, limit or 5000 do
      world.fire("on_tick")
      if not (storage.sessions[1] and storage.sessions[1].job) then return tick end
    end
    error("still planning after " .. (limit or 5000) .. " ticks")
  end

  -- Finds a control by its tag, and its value for icon buttons.
  function world.find(option, value, slot)
    local function search(parent)
      for _, child in ipairs(parent.children) do
        if child.tags.surveyor == option and (value == nil or child.tags.value == value)
          and (slot == nil or child.tags.slot == slot) then return child end
        local found = search(child)
        if found then return found end
      end
    end
    return search(screen)
  end

  function world.click(option, value, slot)
    world.fire("on_gui_click", { element = assert(world.find(option, value, slot), "no button " .. option) })
  end

  -- Picks a module for a slot in the game's list, or empties the slot if value is "none".
  function world.pick(option, value, slot)
    local button = assert(world.find(option, nil, slot), "no slot " .. slot .. " for " .. option)
    assert(value == "none" or world.offers(option, value), value .. " is not in the list")
    button.elem_value = value ~= "none" and value or MISSING
    world.fire("on_gui_click", { element = button })
    world.fire("on_gui_elem_changed", { element = button })
  end

  -- Can the player pick this module?
  function world.offers(option, value)
    for _, name in ipairs(assert(world.find(option), "no slots for " .. option).elem_filters[1].name) do
      if name == value then return true end
    end
    return false
  end

  function world.choose(option, index)
    local control = assert(world.find(option), "no drop-down " .. option)
    control.selected_index = index
    world.fire("on_gui_selection_state_changed", { element = control })
  end

  function world.check(option, state)
    local control = assert(world.find(option), "no checkbox " .. option)
    control.state = state
    world.fire("on_gui_checked_state_changed", { element = control })
  end

  local function is_shade(object) return object.options.sprite == "surveyor-tile" end

  -- How many pictures are on screen, apart from the shade over missed ore.
  function world.visible()
    local count = 0
    for _, object in ipairs(world.drawn) do if object.valid and not is_shade(object) then count = count + 1 end end
    return count
  end

  -- How many tiles are shaded as missed ore.
  function world.shaded()
    local count = 0
    for _, object in ipairs(world.drawn) do
      if object.valid and is_shade(object) then count = count + object.options.x_scale * object.options.y_scale end
    end
    return count
  end

  function world.ghosts()
    local list = {}
    for _, entity in ipairs(world.entities) do
      if entity.type == "entity-ghost" then list[#list + 1] = entity end
    end
    return list
  end

  for name in pairs(package.loaded) do
    if name:find("^scripts%.") or name == "shared" or name == "control" then package.loaded[name] = nil end
  end
  require("control")
  handlers.init()
  return world
end

return fake
