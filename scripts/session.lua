-- One session per player: from selecting a patch to approving or cancelling.

local missed = require("planner.missed")
local planning = require("planner.planning")
local equipment = require("scripts.equipment")
local survey = require("scripts.survey")
local preview = require("scripts.preview")
local build = require("scripts.build")
local replace = require("scripts.replace")
local menu = require("scripts.menu")

local session = {}

local MAX_ORE_TILES = 10000
local MAX_WELLS = 60

-- How much planning to do per tick for all players together, in the planner's own measure.
-- This keeps the work to a few milliseconds a tick.
local WORK_PER_TICK = 20000

-- For how many sets of modules to keep the plans.
local MOST_KEPT = 8

function session.init()
  storage.sessions = storage.sessions or {}
  storage.options = storage.options or {}
end

local function get_surface(current)
  local surface = game.surfaces[current.surface_index]
  return surface and surface.valid and surface or nil
end

-- What the player chose for each module slot. option: "module" for beacons, or
-- "machine_module" for the drill or pumpjack.
local function get_slots(options, option, is_well)
  local name = option == "module" and "modules" or is_well and "jack_modules" or "drill_modules"
  options[name] = options[name] or {}
  return options[name]
end

-- The choices for the slots that this entity has.
local function in_slots(chosen, entity_name)
  local list = {}
  for slot = 1, equipment.module_slots(entity_name) do list[slot] = chosen[slot] end
  return list
end

-- The player's choices, kept between patches. Fills in anything missing and
-- replaces equipment that is gone or doesn't suit this ore.
local function get_options(player, current)
  local options = storage.options[player.index]
  if not options then
    options = { style = "auto", goal = "default", direction = "auto", limit_to_belt = false }
    storage.options[player.index] = options
  end
  if not equipment.contains(menu.styles, options.style) then options.style = menu.styles[1] end
  if not equipment.contains(menu.goals, options.goal) then options.goal = menu.goals[1] end
  local machine = current.is_well and "jack" or "drill"
  if not equipment.contains(current.drills, options[machine]) then
    options[machine] = current.drills[#current.drills]
  end
  if not equipment.contains(current.belts, options.belt) then options.belt = current.belts[1] end
  if options.pole ~= menu.auto_pole and not equipment.contains(current.poles, options.pole) then
    options.pole = equipment.default_pole(current.poles)
  end
  -- The slots of a drill stay empty unless the player asks for modules. Those of a beacon don't.
  current.machine_modules = equipment.machine_modules(player.force, options[machine])
  local chosen = get_slots(options, "machine_module", current.is_well)
  for slot = 1, equipment.module_slots(options[machine]) do
    if not equipment.contains(current.machine_modules, chosen[slot]) then chosen[slot] = equipment.no_module end
  end
  if not equipment.contains(menu.beacons_each, options.beacons_each) then options.beacons_each = "none" end
  current.beacons = current.is_well and equipment.beacons(player.force, options.jack, get_surface(current)) or {}
  current.modules = {}
  if #current.beacons > 0 then
    if not equipment.contains(current.beacons, options.beacon) then
      options.beacon = current.beacons[#current.beacons]
    end
    current.modules = equipment.modules(player.force, options.beacon, options.jack)
    local in_beacon = get_slots(options, "module", true)
    for slot = 1, equipment.module_slots(options.beacon) do
      if in_beacon[slot] ~= equipment.no_module and not equipment.contains(current.modules, in_beacon[slot]) then
        in_beacon[slot] = equipment.default_module(current.modules)
      end
    end
  end
  return options
end

local function find_equipment(player, current)
  local force, surface = player.force, get_surface(current)
  local category = prototypes.entity[current.target].resource_category
  local needs_fluid = survey.required_fluid(current.target) ~= nil
  current.is_well = survey.is_well(current.target)
  for _, name in ipairs(current.allow_mixed and current.solids or {}) do
    needs_fluid = needs_fluid or survey.required_fluid(name) ~= nil
  end
  if current.is_well then
    current.drills = equipment.jacks(force, category, surface)
  else
    current.drills = equipment.drills(force, category, needs_fluid, surface)
  end
  current.belts = equipment.belts(force, surface)
  current.poles = equipment.poles(force, surface)
  if #current.drills == 0 or #current.belts == 0 or #current.poles == 0 then return false end
  current.pipe = (needs_fluid or current.is_well) and equipment.pipe(force, surface) or nil
  if (needs_fluid or current.is_well) and not current.pipe then return false end
  current.needs_fluid = needs_fluid
  current.needs_research = needs_fluid and not force.mining_with_fluid
  return true
end

function session.close(player_index)
  local current = storage.sessions[player_index]
  if not current then return end
  storage.sessions[player_index] = nil
  preview.clear(current.drawn)
  local player = game.get_player(player_index)
  if player then
    local options = storage.options[player_index]
    if options then options.location = menu.location(player) or options.location end
    menu.close(player)
  end
end

-- Runs `work` without letting an error reach the game. The player keeps the last
-- good preview and sees a message instead.
local function guarded(current, work)
  local ok, problem = xpcall(work, debug.traceback)
  if ok then return true end
  log("Surveyor could not finish a plan: " .. tostring(problem))
  current.job = nil
  current.problem = "internal"
  return false
end

-- "most" is not here, because the planner takes nil for that. "none" has no beacon at all.
local BEACONS_EACH = { one = 1, two = 2, four = 4 }

-- Whose old outposts the plan may go over, or nil.
local function old_force(player, current)
  return current.replace and player.force or nil
end

-- The pole that the player chose, or all that the planner may choose from.
local function get_poles(current, options)
  if options.pole ~= menu.auto_pole then return { equipment.pole(options.pole) } end
  local list = {}
  for i, name in ipairs(current.poles) do list[i] = equipment.pole(name) end
  return list
end

-- What to plan: a request for the layout or the wells planner, and its scope. Returns nil and
-- an error code if there is nothing to plan.
local function make_request(player, current, options)
  local surface, force = get_surface(current), player.force
  if current.is_well then
    local in_jack = in_slots(options.jack_modules, options.jack)
    local jack, beacon = equipment.jack(force, options.jack, in_jack), nil
    if menu.wants_beacons(current, options) then
      beacon = equipment.beacon(
        force, options.beacon, in_slots(options.modules, options.beacon), options.jack, in_jack)
    end
    local needs_pole = jack.electric or beacon and beacon.electric
    local request, scope = survey.wells_request(
      surface, current.area, current.target, jack, needs_pole and get_poles(current, options) or {},
      current.pipe, beacon, old_force(player, current), current.added_wells, force)
    if request then request.beacons_each = BEACONS_EACH[options.beacons_each] end
    return request, scope
  end
  local drill = equipment.drill(force, options.drill, in_slots(options.drill_modules, options.drill))
  local poles = drill.electric and get_poles(current, options) or {}
  local request, scope = survey.request(
    surface, current.area, current.target, current.allow_mixed and current.solids or nil, drill,
    equipment.belt(force, options.belt, options.drill, surface), poles, current.pipe, old_force(player, current), force, current.scope)
  if not request then return nil, scope end
  request.goal, request.direction = options.goal, options.direction
  request.limit_to_belt = options.limit_to_belt
  return request, scope
end

-- How much ore the drills dig. It is all that the planner needs to know about their modules.
local function performance_of(drill)
  return drill.speed * (1 + drill.productivity)
end

-- Adding up modules in another order can change the last digits.
local function is_same(a, b) return math.abs(a - b) < 1e-9 * a end

local function start_planning(player, current)
  local options = get_options(player, current)
  local unfinished = current.is_well and current.job or nil
  current.job, current.paused, current.problem, current.performance = nil, nil, nil, nil
  -- The plan on screen is for other options until this one is done.
  current.is_stale, current.has_all_layouts, current.misfits = true, false, nil
  guarded(current, function()
    local request, scope = make_request(player, current, options)
    local problem = not request and scope or nil
    if request then
      scope.found = survey.signature(request.existing)
      current.scope = scope
    end
    current.missed_wells = request and current.is_well and survey.missed_wells(
      get_surface(current), player.force, current.area, current.target, current.added_wells,
      MAX_WELLS - #request.wells, old_force(player, current)) or nil
    if request and current.is_well then
      current.job, problem = planning.start(request, current.result and current.result.routed, unfinished)
    elseif request then
      -- Don't work on anything if the chosen layout can't be the result.
      current.misfits = planning.misfits(request)
      current.performance = performance_of(request.drill)
      problem = current.misfits[options.style]
      if not problem then current.job, problem = planning.start(request) end
      if current.job then planning.prefer(current.job, options.style) end
    end
    current.problem = problem
  end)
  menu.show(player, current, options, options.location)
end

-- The open patch, the options and the numbers in the menu as text, to plan it again
-- elsewhere. Returns nil if no menu is open.
function session.export(player)
  local current = storage.sessions[player.index]
  if not current then return end
  -- An error here is worth reporting too, so it goes in the text instead of stopping the game.
  local ok, request, scope = pcall(make_request, player, current, get_options(player, current))
  local problem = not ok and tostring(request) or not request and scope or nil
  if not ok then request = nil end
  return helpers.encode_string(helpers.table_to_json({
    mods = script.active_mods, request = request, problem = problem or current.problem,
    shown = current.plan and current.plan.stats, busy = current.job ~= nil, is_stale = current.is_stale,
  }))
end

-- Swaps the preview to the chosen layout. The old one goes only after the new
-- one is drawn.
local function show_plan(player, current)
  local options = get_options(player, current)
  local result, chosen = current.result, nil
  if not result then return end
  for _, plan in ipairs(result.plans) do
    if plan.style == options.style and not current.is_well then chosen = plan end
  end
  if not chosen then
    chosen = result.best
    if not current.is_well then current.problem = "style-does-not-fit" end
  end
  local surface = get_surface(current)
  local old = current.replace and replace.find(chosen, surface, player.force, current.scope) or {}
  local scope, missed_ore = current.scope, nil
  -- `resources` is not there in games saved before this was added.
  if not current.is_well and scope.resources then
    missed_ore = missed.find(scope.resources, scope.ores, scope.drill, chosen)
  end
  local drawn = preview.draw(chosen, surface, player, old, current.missed_wells, missed_ore)
  if drawn then
    current.old_count, current.old_found = #old, replace.signature(old)
    preview.clear(current.drawn)
    current.drawn, current.plan, current.is_stale = drawn, chosen, false
  else
    current.problem = "internal"
  end
end

function session.start(player, surface, area)
  local function tell(...) player.create_local_flying_text({ text = { ... }, create_at_cursor = true }) end
  local found, counts = survey.ores(surface, area, player.force)
  if #found == 0 then return tell("surveyor-message.no-ore") end
  local tiles, ores, solids, is_locked, is_too_big = 0, {}, {}, false, false
  -- What can't be planned is left out, so that the player can still plan the rest.
  for _, name in ipairs(found) do
    if not survey.is_well(name) then
      local category, fluid = prototypes.entity[name].resource_category, survey.required_fluid(name)
      if #equipment.drills(player.force, category, fluid ~= nil, surface) == 0 then
        is_locked = true
      elseif counts[name] <= MAX_ORE_TILES then
        ores[#ores + 1], solids[#solids + 1], tiles = name, name, tiles + counts[name]
      else
        is_too_big = true
      end
    elseif counts[name] > MAX_WELLS then
      tell("surveyor-message.too-many-wells", MAX_WELLS)
    elseif #equipment.jacks(player.force, prototypes.entity[name].resource_category, surface) == 0 then
      is_locked = true
    else
      ores[#ores + 1] = name
    end
  end
  if is_too_big then tell("surveyor-message.too-big", MAX_ORE_TILES) end
  if #ores == 0 then
    if is_locked then tell("surveyor-message.no-equipment") end
    return
  end

  local current = {
    surface_index = surface.index, area = area, ores = ores, solids = solids, target = ores[1],
    can_mix = tiles <= MAX_ORE_TILES and survey.can_mix(solids), allow_mixed = false, replace = false,
  }
  if not find_equipment(player, current) then return tell("surveyor-message.no-equipment") end
  session.close(player.index)
  storage.sessions[player.index] = current
  player.clear_cursor()
  start_planning(player, current)
end

-- Is the last result better than the plan on screen? The Auto layout shows its own plan first,
-- and takes one of the other layouts if that turns out better. The automatic pole shows the plan of
-- the first pole, and takes another pole if that turns out better.
local function found_better(current, options)
  if not current.result or not current.plan then return false end
  for _, plan in ipairs(current.result.plans) do
    if plan.style == options.style then return plan.made_from ~= current.plan.made_from or plan.pole ~= current.plan.pole end
  end
  return false
end

-- Does some of a player's planning, and shows the plan as soon as the layout they chose is
-- done. The other layouts follow, so that switching to one is quick.
local function advance(player, current, budget)
  -- The options were checked when the job started. Doing that each tick would take too long.
  local job, options = current.job, storage.options[player.index]
  local is_done = planning.step(job, budget)
  local result, problem
  if is_done then
    current.job = nil
    result, problem = planning.result(job)
  else
    result = planning.partial(job, options.style)
    -- With a plan on screen, only another pole can bring news before the end.
    if not current.is_stale and (not result or result.poles_done == current.poles_done) then return end
  end
  current.result, current.poles_done = result or current.result, result and result.poles_done
  current.has_all_layouts = is_done and result ~= nil and not current.is_well
  if not current.is_stale and not found_better(current, options) then return end
  if is_done then current.problem = problem end
  if result then show_plan(player, current) end
  if is_done or result then
    menu.show(player, current, options)
  else
    menu.progress(player, planning.progress(job, options.style))
  end
end

function session.tick()
  local count = 0
  for _, current in pairs(storage.sessions) do
    if current.job then count = count + 1 end
  end
  for player_index, current in pairs(storage.sessions) do
    if current.job then
      local player = game.get_player(player_index)
      local work = function() advance(player, current, WORK_PER_TICK / count) end
      if not guarded(current, work) then menu.show(player, current, get_options(player, current)) end
    end
  end
end

-- Did someone build or remove something that matters to the plan on screen? old: what has to
-- go for it now.
local function has_changed(player, current, surface, old)
  local scope, force = current.scope, old_force(player, current)
  return not build.is_clear(current.plan, surface, force)
    or survey.signature(survey.existing(surface, scope.area, scope.belt, scope.pipe, force)) ~= scope.found
    or replace.signature(old) ~= current.old_found
end

local function approve(player, current)
  if not current.plan or current.is_stale then return end
  local surface, scope = get_surface(current), current.scope
  local old = scope and current.replace and replace.find(current.plan, surface, player.force, scope) or {}
  if not scope or has_changed(player, current, surface, old) then
    -- Plan again around it, and let the player check.
    current.kept = nil
    start_planning(player, current)
    player.create_local_flying_text({ text = { "surveyor-message.changed" }, create_at_cursor = true })
    return
  end
  local plan = current.plan
  if not current.is_well then
    -- The plan can be from before the last change of modules, see change_drill_modules.
    local options = get_options(player, current)
    local modules = equipment.drill(player.force, options.drill, in_slots(options.drill_modules, options.drill)).modules
    for _, entity in ipairs(plan.entities) do
      if entity.kind == "drill" then entity.modules = modules end
    end
  end
  session.close(player.index)
  local placed, refused = build.place(plan, surface, player.force, player, old)
  if placed < #plan.entities then
    player.print({ "surveyor-message.not-placed", #plan.entities - placed, #plan.entities })
  end
  if refused > 0 then player.print({ "surveyor-message.not-removed", refused }) end
end

-- Adds the wells nearby that the player may have missed.
local function add_wells(player, current)
  local added = {}
  for _, list in ipairs({ current.added_wells or {}, current.missed_wells or {} }) do
    for _, well in ipairs(list) do added[#added + 1] = well end
  end
  current.added_wells = added
  start_planning(player, current)
end

local function give_up(player)
  player.create_local_flying_text({ text = { "surveyor-message.no-equipment" }, create_at_cursor = true })
  session.close(player.index)
end

-- Shows the menu in the middle of planning. The bar is about the chosen layout only, so leave it
-- full if that one is done and just the others are still being planned.
local function show_menu(player, current, options)
  menu.show(player, current, options)
  if current.job and current.is_stale then
    menu.progress(player, planning.progress(current.job, options.style))
  end
end

-- Shows the chosen layout from what is planned already, or works on it next. Returns false if
-- there is nothing to go on with.
local function go_on(player, current)
  local options = get_options(player, current)
  local misfit = current.misfits and current.misfits[options.style]
  if misfit then
    -- Nothing to plan. The last preview stays, and the other layouts wait.
    current.paused, current.job = current.job or current.paused, nil
    current.is_stale, current.problem = true, misfit
  elseif current.job or current.paused then
    current.job, current.paused = current.job or current.paused, nil
    current.problem, current.is_stale = nil, true
    planning.prefer(current.job, options.style)
    guarded(current, function()
      local result = planning.partial(current.job, options.style)
      current.result, current.poles_done = result or current.result, result and result.poles_done
      if result then show_plan(player, current) end
    end)
  elseif current.has_all_layouts then
    current.problem = nil
    guarded(current, function() show_plan(player, current) end)
  else
    return false
  end
  show_menu(player, current, options)
  return true
end

-- Puts what is planned aside, in case the player goes back to the modules that it is for.
local function put_aside(current)
  local kept, job = current.kept or {}, current.job or current.paused
  current.paused = nil
  if current.performance and (job or current.has_all_layouts) then
    -- A job takes a lot of memory, and also makes saved games larger, so keep only the last one.
    if job then
      for i = #kept, 1, -1 do if kept[i].job then table.remove(kept, i) end end
    end
    if #kept == MOST_KEPT then table.remove(kept, 1) end
    kept[#kept + 1] = {
      performance = current.performance, job = job, scope = current.scope, misfits = current.misfits,
      result = current.has_all_layouts and current.result or nil, has_all_layouts = current.has_all_layouts,
    }
  end
  current.kept = kept
end

-- Takes what was put aside for this performance out of the list, or returns nil.
local function find_kept(current, performance)
  for i, plans in ipairs(current.kept or {}) do
    if is_same(plans.performance, performance) then return table.remove(current.kept, i) end
  end
end

-- Goes on after a change of the modules in the drills. A layout depends on how much each drill
-- digs, because that fills the belts, so only plan again if there is no plan for that yet.
local function change_drill_modules(player, current)
  local options = get_options(player, current)
  local performance = performance_of(equipment.drill(player.force, options.drill, in_slots(options.drill_modules, options.drill)))
  if current.performance and is_same(current.performance, performance) then
    show_menu(player, current, options)
    return
  end
  local plans = find_kept(current, performance)
  put_aside(current)
  if plans then
    for _, name in ipairs({ "performance", "job", "scope", "misfits", "has_all_layouts" }) do current[name] = plans[name] end
    current.result = plans.result or current.result
    if go_on(player, current) then return end
  end
  start_planning(player, current)
end

-- slot: which module slot, if the option is one.
local function set(player, current, option, value, slot)
  local options = get_options(player, current)
  local before = options[option]
  if slot then before = get_slots(options, option, current.is_well)[slot] end
  if option == "ore" then before = current.allow_mixed and menu.mix or current.target end
  if option == "replace" then before = current.replace end
  if value == before then return end

  if option == "ore" then
    current.allow_mixed = value == menu.mix
    current.target = current.allow_mixed and current.solids[1] or value
    current.added_wells = nil
    if not find_equipment(player, current) then return give_up(player) end
  elseif option == "replace" then
    current.replace = value
  elseif slot then
    get_slots(options, option, current.is_well)[slot] = value
  else
    options[option] = value
  end
  if option == "machine_module" and not current.is_well then return change_drill_modules(player, current) end
  if option == "style" and go_on(player, current) then return end
  current.kept = nil
  start_planning(player, current)
end

local CHOICES = {
  style = menu.styles, goal = menu.goals, direction = menu.directions, beacons_each = menu.beacons_each,
}
local ICONS = {
  ore = true, drill = true, jack = true, belt = true, pole = true, beacon = true,
}

-- Handles any menu event.
function session.on_gui(event)
  local element = event.element
  if not (element and element.valid) then return end
  local tags = element.tags
  local option = tags.surveyor
  if not option then return end
  local player, current = game.get_player(event.player_index), storage.sessions[event.player_index]
  if not current then return menu.close(player) end

  if event.name == defines.events.on_gui_click then
    if option == "cancel" then
      session.close(player.index)
    elseif option == "approve" then
      approve(player, current)
    elseif option == "add_wells" then
      add_wells(player, current)
    elseif ICONS[option] then
      set(player, current, option, tags.value, tags.slot)
    end
  elseif event.name == defines.events.on_gui_elem_changed then
    set(player, current, option, element.elem_value or equipment.no_module, tags.slot)
  elseif event.name == defines.events.on_gui_selection_state_changed then
    set(player, current, option, CHOICES[option][element.selected_index])
  elseif event.name == defines.events.on_gui_checked_state_changed then
    set(player, current, option, element.state)
  end
end

function session.close_on_surface(surface_index)
  for player_index, current in pairs(storage.sessions) do
    if current.surface_index == surface_index then session.close(player_index) end
  end
end

function session.close_all()
  for player_index in pairs(storage.sessions) do session.close(player_index) end
end

function session.forget(player_index)
  session.close(player_index)
  storage.options[player_index] = nil
end

return session
