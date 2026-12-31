-- Finds out which drills, belts and poles a force can use, and what they do.
-- Everything is read from the game, so equipment from other mods works as well.

local equipment = {}

local ITEMS_PER_BELT_TILE = 8
local TICKS_PER_SECOND = 60

local function has_item_recipe(force, item)
  local recipes = prototypes.get_recipe_filtered({
    { filter = "has-product-item", elem_filters = { { filter = "name", name = item } } },
  })
  for name in pairs(recipes) do
    local recipe = force.recipes[name]
    -- Recycling recipes are hidden, and don't mean the force can make the item.
    if recipe and recipe.enabled and not recipe.hidden then return true end
  end
  return false
end

local function item_for(prototype)
  local items = prototype.items_to_place_this
  return items and items[1] and items[1].name
end

local function can_craft(force, prototype)
  local item = item_for(prototype)
  return item ~= nil and has_item_recipe(force, item)
end

-- Some entities can only be built on some planets. surface: nil for anywhere.
local function can_be_built_on(prototype, surface)
  for _, condition in ipairs(surface and prototype.surface_conditions or {}) do
    local value = surface.get_property(condition.property)
    if value < condition.min or value > condition.max then return false end
  end
  return true
end

-- Names of the usable entities of a type for this surface, weakest first. If the force can't craft
-- any of them yet, returns all of them, so the menu is never empty, unless `only_craftable`.
local function list(force, surface, entity_type, usable, strength, only_craftable)
  local known, craftable = {}, {}
  for name, prototype in pairs(prototypes.get_entity_filtered({ { filter = "type", type = entity_type } })) do
    if not prototype.hidden and item_for(prototype) and usable(prototype) and can_be_built_on(prototype, surface) then
      known[#known + 1] = name
      if can_craft(force, prototype) then craftable[#craftable + 1] = name end
    end
  end
  local names = (#craftable > 0 or only_craftable) and craftable or known
  table.sort(names, function(a, b)
    local first, second = strength(prototypes.entity[a]), strength(prototypes.entity[b])
    if first ~= second then return first < second end
    return a < b
  end)
  return names
end

local function is_square(prototype)
  return prototype.tile_width == prototype.tile_height
end

local function is_positive(value) return value ~= nil and value > 0 and value < math.huge end

-- Can the planner use this drill? It has to mine at all, and to drop what it mines right in
-- front of its north side.
local function is_plannable_drill(prototype)
  if not is_square(prototype) or not is_positive(prototype.mining_speed)
    or not is_positive(prototype.get_mining_drill_radius()) then return false end
  local vector, half = prototype.vector_to_place_result, prototype.tile_width / 2
  if not vector then return false end
  local x, y = vector[1] or vector.x, vector[2] or vector.y
  -- Right between two tiles, it depends on the way the drill faces which of them gets the ore.
  local from_edge = (half + x) % 1
  local is_between = from_edge < 0.01 or from_edge > 0.99
  return math.abs(x) < half and not is_between and y < -half and y > -half - 1
end

-- Where pipes connect to a machine, for the fluid that flows "input" or "output".
local function fluid_ports(prototype, flow)
  local other = flow == "input" and "output" or "input"
  for _, box in ipairs(prototype.fluidbox_prototypes) do
    local ports = {}
    for _, connection in ipairs(box.pipe_connections) do
      if connection.connection_type == "normal" and connection.flow_direction ~= other then
        local positions = {}
        for i, position in ipairs(connection.positions) do positions[i] = { x = position.x, y = position.y } end
        ports[#ports + 1] = { direction = connection.direction, positions = positions }
      end
    end
    if #ports > 0 then return ports end
  end
end

-- needs_fluid: the ore can only be mined with a fluid.
function equipment.drills(force, resource_category, needs_fluid, surface)
  return list(force, surface, "mining-drill", function(prototype)
    return is_plannable_drill(prototype) and prototype.resource_categories[resource_category]
      and (not needs_fluid or fluid_ports(prototype, "input") ~= nil)
  end, function(prototype) return prototype.mining_speed end)
end

-- Pumpjacks, or anything else that works a well. Empty if the force can't make any yet.
function equipment.jacks(force, resource_category, surface)
  return list(force, surface, "mining-drill", function(prototype)
    return is_square(prototype) and is_positive(prototype.mining_speed)
      and prototype.resource_categories[resource_category] and fluid_ports(prototype, "output") ~= nil
  end, function(prototype) return prototype.mining_speed end, true)
end

function equipment.belts(force, surface)
  return list(force, surface, "transport-belt", function(prototype) return is_positive(prototype.belt_speed) end, function(prototype) return prototype.belt_speed end)
end

-- Sorted by size, then by reach: small, medium, big, substation.
function equipment.poles(force, surface)
  return list(force, surface, "electric-pole", function(prototype)
    return is_square(prototype) and is_positive(prototype.get_supply_area_distance())
      and is_positive(prototype.get_max_wire_distance())
  end, function(prototype) return prototype.tile_width * 1000 + prototype.get_supply_area_distance() end)
end

local function contains(names, wanted)
  for _, name in ipairs(names) do
    if name == wanted then return true end
  end
  return false
end

equipment.contains = contains

-- What to select the first time a player opens the menu.
function equipment.default_pole(names)
  local best = names[1]
  for _, name in ipairs(names) do
    if prototypes.entity[name].tile_width == 1 then best = name end
  end
  return best
end

function equipment.needs_power(drill_name)
  return prototypes.entity[drill_name].electric_energy_source_prototype ~= nil
end

-- What a slot holds that is left empty.
equipment.no_module = "none"

-- The modules to ask for. modules: the name of the module in each slot, or no_module.
local function fill_slots(modules)
  local filled = {}
  for slot, name in ipairs(modules or {}) do
    if name ~= equipment.no_module then filled[#filled + 1] = { slot = slot, name = name } end
  end
  return filled
end

local function limited(value, limits)
  if not limits then return value end
  return math.max(limits.low or -math.huge, math.min(limits.high or math.huge, value))
end

-- What a machine's own modules add up to for one effect, such as "speed", together with what
-- it has by itself.
local function own_effect(prototype, filled, effect)
  local receiver = prototype.effect_receiver or {}
  local total = (receiver.base_effect or {})[effect] or 0
  for _, module in ipairs(filled) do total = total + (prototypes.item[module.name].module_effects[effect] or 0) end
  return total, receiver[effect .. "_limits"]
end

-- The speed, productivity and modules of a drill or pumpjack.
local function add_performance(machine, force, prototype, modules)
  local filled = fill_slots(modules)
  machine.modules = filled
  machine.speed = prototype.mining_speed * (1 + limited(own_effect(prototype, filled, "speed")))
  local research = prototype.uses_force_mining_productivity_bonus ~= false and force.mining_drill_productivity_bonus or 0
  machine.productivity = research + limited(own_effect(prototype, filled, "productivity"))
  return machine
end

-- modules: what is in each slot, or nil for none.
function equipment.drill(force, name, modules)
  local prototype = prototypes.entity[name]
  local vector = prototype.vector_to_place_result
  return add_performance({
    name = name, size = prototype.tile_width, radius = prototype.get_mining_drill_radius(),
    electric = equipment.needs_power(name), output_x = vector[1] or vector.x,
    fluid_ports = fluid_ports(prototype, "input"), can_mirror = prototype.use_mirroring,
  }, force, prototype, modules)
end

function equipment.jack(force, name, modules)
  local prototype = prototypes.entity[name]
  local jack = add_performance({
    name = name, size = prototype.tile_width, electric = equipment.needs_power(name),
    fluid_ports = fluid_ports(prototype, "output"), can_mirror = prototype.use_mirroring,
  }, force, prototype, modules)
  jack.strength = jack.speed * (1 + jack.productivity)
  return jack
end

-- What a module has to be allowed to do for it to fit in a machine. More pollution or energy
-- use is always allowed.
local function needed_effects(effects)
  local needed = {}
  for _, name in ipairs({ "speed", "productivity", "quality" }) do
    if (effects[name] or 0) > 0 then needed[#needed + 1] = name end
  end
  for _, name in ipairs({ "consumption", "pollution" }) do
    if (effects[name] or 0) < 0 then needed[#needed + 1] = name end
  end
  return needed
end

local function speed_of(module_name) return prototypes.item[module_name].module_effects.speed or 0 end
local function consumption_of(module_name) return prototypes.item[module_name].module_effects.consumption or 0 end

-- What a module is mostly for, in the order of the menu.
local KINDS = { "speed", "productivity", "quality", "consumption" }

local function kind_of(module_name)
  local effects = prototypes.item[module_name].module_effects
  for i, effect in ipairs(KINDS) do
    local value = effects[effect] or 0
    if effect == "consumption" and value < 0 or effect ~= "consumption" and value > 0 then
      return i, math.abs(value)
    end
  end
end

-- Modules that the force can make and that work in all of these entities, the weakest of
-- each kind first. For a beacon, give it and the machine it is for. The output only counts
-- the speed that beacons add, so they get no other kinds but efficiency.
function equipment.modules(force, ...)
  local names, entities = {}, {}
  local is_for_beacon = false
  for i, name in ipairs({ ... }) do
    entities[i] = prototypes.entity[name]
    is_for_beacon = is_for_beacon or entities[i].type == "beacon"
  end
  for name, module in pairs(prototypes.get_item_filtered({ { filter = "type", type = "module" } })) do
    local effects = module.module_effects or {}
    local kind = module.module_effects and KINDS[kind_of(name)]
    local fits = not module.hidden and kind ~= nil
      and (not is_for_beacon or kind == "speed" or kind == "consumption")
    for _, prototype in ipairs(entities) do
      local allowed, categories = prototype.allowed_effects or {}, prototype.allowed_module_categories
      fits = fits and (not categories or categories[module.category] == true)
      for _, effect in ipairs(needed_effects(effects)) do fits = fits and allowed[effect] == true end
    end
    if fits and has_item_recipe(force, name) then names[#names + 1] = name end
  end
  table.sort(names, function(a, b)
    local kind_a, strength_a = kind_of(a)
    local kind_b, strength_b = kind_of(b)
    if kind_a ~= kind_b then return kind_a < kind_b end
    if strength_a ~= strength_b then return strength_a < strength_b end
    return a < b
  end)
  return names
end

-- The modules to choose from for a drill or pumpjack. None if it has no slots.
function equipment.machine_modules(force, name)
  local receiver = prototypes.entity[name].effect_receiver
  if equipment.module_slots(name) == 0 or receiver and receiver.uses_module_effects == false then return {} end
  return equipment.modules(force, name)
end

-- What to put in a slot of a beacon first: the best speed module, or else the best efficiency module.
function equipment.default_module(names)
  local best = names[#names]
  for _, name in ipairs(names) do
    if speed_of(name) > 0 then best = name end
  end
  return best
end

-- Beacons that the force can make and has modules for, for this machine, weakest first.
function equipment.beacons(force, machine_name, surface)
  local receiver = prototypes.entity[machine_name].effect_receiver
  if not (receiver and receiver.uses_beacon_effects) then return {} end
  return list(force, surface, "beacon", function(prototype)
    return is_square(prototype) and can_craft(force, prototype) and equipment.module_slots(prototype.name) > 0
      and #equipment.modules(force, prototype.name, machine_name) > 0
  end, function(prototype) return prototype.distribution_effectivity end)
end

function equipment.module_slots(name)
  return prototypes.entity[name].module_inventory_size or 0
end

-- modules: what is in each slot. machine_name, machine_modules: what the beacon is for, and
-- what is in the slots of that.
function equipment.beacon(force, name, modules, machine_name, machine_modules)
  local prototype, machine = prototypes.entity[name], prototypes.entity[machine_name]
  local strength = prototype.distribution_effectivity * (1 + force.beacon_distribution_modifier)
  local speed, consumption, profile, filled = 0, 0, {}, fill_slots(modules)
  for i, value in ipairs(prototype.profile or {}) do profile[i] = value end
  if #profile == 0 then profile[1] = 1 end
  for _, module in ipairs(filled) do
    speed = speed + speed_of(module.name) * strength
    consumption = consumption + consumption_of(module.name) * strength
  end
  local in_machine = fill_slots(machine_modules)
  -- Saving energy stops at a limit. Beacons that only do that are no use past it.
  local useful_count
  if speed <= 0 and consumption < 0 then
    local own, limits = own_effect(machine, in_machine, "consumption")
    for count = 0, #profile do
      if own + count * (profile[count] or 0) * consumption <= limits.low + 1e-6 then
        useful_count = count
        break
      end
    end
  end
  return {
    name = name, size = prototype.tile_width, supply = prototype.get_supply_area_distance(),
    electric = equipment.needs_power(name), profile = profile, modules = filled,
    -- The planner wants to know how much faster the machine gets than it is by itself.
    speed = speed / (1 + limited(own_effect(machine, in_machine, "speed"))),
    useful_count = useful_count,
  }
end

-- The pipe to use, or nil if there is none. Other mods can add more kinds, so prefer the
-- plain ones.
function equipment.pipe(force, surface)
  local function pick(kind, usable)
    local names = list(force, surface, kind, usable, function() return 0 end)
    return contains(names, kind) and kind or names[1]
  end
  local name = pick("pipe", function() return true end)
  if not name then return nil end
  local underground = pick("pipe-to-ground", function(prototype) return prototype.max_underground_distance > 0 end)
  if underground and not can_craft(force, prototypes.entity[underground]) then underground = nil end
  return {
    name = name, underground = underground,
    underground_distance = underground and prototypes.entity[underground].max_underground_distance or nil,
  }
end

-- Some drills put full stacks on the belt, which then carries more per second.
function equipment.belt(force, name, drill_name, surface)
  local prototype = prototypes.entity[name]
  local underground = prototype.related_underground_belt
  local stack = prototypes.entity[drill_name].drops_full_belt_stacks and 1 + force.belt_stack_size_bonus or 1
  if underground and not (can_craft(force, underground) and can_be_built_on(underground, surface)) then underground = nil end
  return {
    name = name, throughput = prototype.belt_speed * ITEMS_PER_BELT_TILE * TICKS_PER_SECOND * stack,
    underground = underground and underground.name,
    underground_distance = underground and underground.max_underground_distance,
  }
end

function equipment.pole(name)
  local prototype = prototypes.entity[name]
  return {
    name = name, size = prototype.tile_width,
    supply = prototype.get_supply_area_distance(), wire = prototype.get_max_wire_distance(),
  }
end

return equipment
