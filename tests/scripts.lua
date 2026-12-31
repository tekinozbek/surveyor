-- Tests the in-game scripts against a stand-in for the game.
-- Run from the mod's root folder: lua5.2 tests/scripts.lua

package.path = "./?.lua;" .. package.path

local fake = require("tests.fake_game")

local passed, failed = 0, 0

local function test(name, body)
  local ok, problem = xpcall(body, debug.traceback)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    print("FAIL  " .. name .. ": " .. problem)
  end
end

local function patch(world, ore, cx, cy, radius)
  for y = cy - radius, cy + radius do
    for x = cx - radius, cx + radius do
      if (x - cx) ^ 2 + (y - cy) ^ 2 <= radius ^ 2 then world.add(ore, x, y) end
    end
  end
end

local function planned()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  world.select(-12, -12, 12, 12)
  world.run()
  return world
end

local function count(plan, name)
  local total = 0
  for _, entity in ipairs(plan.entities) do if entity.name == name then total = total + 1 end end
  return total
end

local function session() return storage.sessions[1] end

local function oil_field()
  local world = fake.new()
  for _, well in ipairs({ { 0, 0 }, { 12, 3 }, { 5, 14 }, { -9, 8 }, { 17, 16 } }) do
    world.add("crude-oil", well[1], well[2], 1500)
  end
  world.select(-12, -4, 20, 20)
  return world
end

test("selecting ore opens the menu and draws a preview, without ghosts", function()
  local world = planned()
  assert(world.screen["surveyor-menu"], "no menu")
  assert(session().plan and not session().problem)
  assert(world.visible() == #session().plan.entities, "preview does not match the plan")
  assert(#world.ghosts() == 0, "ghosts were placed before approval")
  assert(world.screen["surveyor-menu"].actions.approve.enabled)
end)

test("approve places every ghost, removes the preview and closes", function()
  local world = planned()
  local plan = session().plan
  world.click("approve")
  assert(#world.ghosts() == #plan.entities, "wrong number of ghosts")
  assert(world.visible() == 0 and not session() and not world.screen["surveyor-menu"])
  for _, ghost in ipairs(world.ghosts()) do
    assert(ghost.options.force == world.force and ghost.options.player == world.player)
    assert(ghost.options.undo_index == (ghost == world.ghosts()[1] and 0 or 1), "not one undo step")
  end
end)

test("all poles end up in one network, even if the game doesn't wire them", function()
  local world = planned()
  world.click("approve")
  local poles, wires = 0, 0
  for _, ghost in ipairs(world.ghosts()) do
    if ghost.options.inner_name:find("pole") then
      poles, wires = poles + 1, wires + #ghost.get_wire_connector().connections
    end
  end
  assert(poles > 1 and wires / 2 == poles - 1, poles .. " poles, " .. wires / 2 .. " wires")
end)

test("another mod may build or remove the ghosts as soon as they are placed", function()
  local world, built, with_modules = fake.new(), 0, 0
  patch(world, "iron-ore", 0, 0, 9)
  world.select(-12, -12, 12, 12)
  world.pick("machine_module", "speed-module", 1)
  world.run()
  local plan = session().plan
  world.on_built = function(ghost)
    built = built + 1
    if ghost.insert_plan then with_modules = with_modules + 1 end
    ghost.valid = false
  end
  world.click("approve")
  assert(built == #plan.entities, "the other mod was not told about every ghost")
  assert(with_modules == plan.stats.drills, "a drill had no modules yet when the other mod saw it")
  assert(#world.texts == 0, "it says that something is wrong")
end)

test("a curved rail blocks both of its boxes", function()
  local world = fake.new()
  world.add("stone-wall", 0, 0, 1, {
    bounding_box = { left_top = { x = 0.1, y = 0.1 }, right_bottom = { x = 1.9, y = 1.9 } },
    secondary_bounding_box = { left_top = { x = 2.1, y = 3.1 }, right_bottom = { x = 3.9, y = 4.9 } },
  })
  local list = require("scripts.survey").blocked(world.surface, { { -5, -5 }, { 9, 9 } }, { "pipe" })
  assert(#list == 8, #list .. " tiles are blocked, not 8")
end)

test("the export command shows what was planned as text", function()
  local world = fake.new()
  world.fire("surveyor-export")
  assert(world.texts[#world.texts] == "surveyor-message.nothing-to-export")
  world = planned()
  local plan = session().plan
  world.fire("surveyor-export")
  world.fire("surveyor-export")
  assert(#world.screen.children == 2, "expected the menu and one export window")
  local again = require("planner.planning").plan(world.exported.request).best
  assert(again.stats.output == plan.stats.output and #again.entities == #plan.entities, "the exported patch plans differently")
  local frame = world.screen["surveyor-export"]
  assert(frame.children[2].text == "encoded json")
  world.fire("on_gui_click", { element = frame.children[3] })
  assert(not world.screen["surveyor-export"] and session(), "closing the export should keep the menu")
end)

test("the export button works with a plan and after an error", function()
  for _, fails in ipairs({ false, true }) do
    local world = planned()
    local survey = require("scripts.survey")
    local original = survey.request
    if fails then survey.request = function() error("made up") end end
    local button
    for _, child in ipairs(world.screen["surveyor-menu"].children[1].children) do
      if child.tags and child.tags.surveyor_export then button = child end
    end
    local ok, problem = pcall(world.fire, "on_gui_click", { element = button })
    survey.request = original
    assert(ok, problem)
    assert(world.screen["surveyor-export"], "no export window")
    if fails then
      assert(world.exported.problem:find("made up"), "the error is not in the text")
    else
      assert(world.exported.request and not world.exported.problem)
    end
  end
end)

test("cancel leaves nothing behind", function()
  local world = planned()
  world.click("cancel")
  assert(world.visible() == 0 and #world.ghosts() == 0 and not session() and not world.screen["surveyor-menu"])
end)

test("every option can be changed, even while a plan is being worked out", function()
  local world = planned()
  world.choose("style", 3)
  for _, drill in ipairs({ "burner-mining-drill", "electric-mining-drill", "big-mining-drill" }) do
    world.click("drill", drill)
    for _, pole in ipairs({ "small-electric-pole", "medium-electric-pole", "substation" }) do
      if world.find("pole", pole) then world.click("pole", pole) end
      for direction = 1, 5 do
        world.choose("direction", direction)
        world.fire("on_tick")
        for goal = 1, 3 do
          world.choose("goal", goal)
          world.fire("on_tick")
          assert(world.visible() > 0, "the old preview went away too early")
        end
        world.check("limit_to_belt", direction % 2 == 0)
        world.run()
        assert(session().problem == nil, session().problem)
        for style = 4, 1, -1 do
          world.choose("style", style)
          assert(not session().job, "changing the layout should not plan again")
          assert(world.visible() == #session().plan.entities, "old preview left on screen")
        end
      end
    end
  end
  assert(not world.logged, world.logged)
end)

test("choosing what is already chosen does nothing", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  patch(world, "copper-ore", 22, 0, 7)
  world.select(-12, -12, 32, 12)
  world.run()
  world.choose("style", 3)
  world.run()
  local plan, options = session().plan, storage.options[1]
  local function unchanged(what)
    assert(not session().job and session().plan == plan, what .. " planned again")
  end
  for _, option in ipairs({ "drill", "belt", "pole" }) do
    world.click(option, options[option])
    unchanged(option)
  end
  world.click("ore", "iron-ore")
  unchanged("ore")
  for _, option in ipairs({ "style", "goal", "direction" }) do
    world.choose(option, world.find(option).selected_index)
    unchanged(option)
  end
  world.check("limit_to_belt", false)
  unchanged("limit_to_belt")
  world.click("drill", "burner-mining-drill")
  assert(session().job, "a real change did not plan again")
end)

test("a failed drawing keeps the last preview", function()
  local world = planned()
  local before = world.visible()
  world.draw_limit = #world.drawn + 5
  world.click("drill", "burner-mining-drill")
  world.run()
  assert(world.visible() == before and session().problem == "internal" and session().plan)
end)

test("an error while planning keeps the last preview and does not reach the game", function()
  local world = planned()
  local before = world.visible()
  local layout = require("planner.layout")
  local step = layout.step
  layout.step = function() error("planning failed on purpose") end
  world.click("drill", "burner-mining-drill")
  local ok = pcall(world.run)
  layout.step = step
  assert(ok and world.visible() == before and session().problem == "internal")
  assert(world.logged:find("on purpose"))
  world.click("drill", "electric-mining-drill")
  world.run()
  assert(session().problem == nil, "did not recover")
end)

test("no room keeps the last preview and says so", function()
  local world = planned()
  local before = world.visible()
  for y = -25, 25 do for x = -25, 25 do world.water[#world.water + 1] = { x = x, y = y } end end
  world.click("drill", "burner-mining-drill")
  world.run()
  assert(session().problem == "no-layout" and world.visible() == before)
end)

-- Can the player approve the plan on screen, by the menu?
local function is_ready(world)
  local menu = world.screen["surveyor-menu"]
  local says_ready = menu.panel.body.status.heading.caption[1] == "surveyor-menu.ready"
  assert(says_ready == menu.actions.approve.enabled, "the heading and the button disagree")
  return says_ready
end

test("after a plan fails, the old one can't be approved, also after changing the layout", function()
  local world = planned()
  assert(is_ready(world))
  local water = {}
  for y = -25, 25 do for x = -25, 25 do water[#water + 1] = { x = x, y = y } end end
  for _, tile in ipairs(water) do world.water[#world.water + 1] = tile end
  world.click("drill", "burner-mining-drill")
  assert(not is_ready(world))
  world.run()
  assert(session().problem == "no-layout" and not is_ready(world))
  world.choose("style", 3)
  if session().job then world.run() end
  assert(session().problem == "no-layout" and not is_ready(world), "the old plan is shown as ready")
  world.fire("on_gui_click", { element = world.find("approve") })
  assert(#world.ghosts() == 0 and session(), "approved a plan for other options")
  for i = #world.water, 1, -1 do world.water[i] = nil end
  world.choose("style", 2)
  world.run()
  assert(is_ready(world) and not session().problem and session().plan.style == "standard")
  assert(count(session().plan, "burner-mining-drill") > 0, "still the plan for the old drill")
end)

test("after switching to an ore that can't be planned, the old plan can't be approved", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  patch(world, "copper-ore", 60, 0, 6)
  world.select(-12, -12, 72, 12)
  world.run()
  for y = -20, 20 do for x = 40, 80 do world.water[#world.water + 1] = { x = x, y = y } end end
  world.click("ore", "copper-ore")
  world.run()
  world.choose("style", 4)
  if session().job then world.run() end
  assert(session().problem and not is_ready(world), "iron's plan is shown for copper")
end)

test("building in the way before approving plans again", function()
  local world = planned()
  local drill
  for _, entity in ipairs(session().plan.entities) do if entity.kind == "drill" then drill = entity end end
  world.add("stone-wall", math.floor(drill.x), math.floor(drill.y))
  world.click("approve")
  assert(#world.ghosts() == 0 and session().job, "approved over an obstacle")
  assert(world.texts[#world.texts] == "surveyor-message.changed")
  world.run()
  world.click("approve")
  assert(#world.ghosts() > 0)
end)

-- An old outpost across a round patch: drills, belts and a pole, and a chest that must stay.
local function with_old_outpost()
  local world, old = fake.new(), {}
  patch(world, "iron-ore", 0, 0, 9)
  local function add(name, x, y, changes)
    old[#old + 1] = world.add(name, x, y, 1, changes)
    return old[#old]
  end
  for x = -12, 40 do add("transport-belt", x, 0, { direction = 4 }) end
  for x = -8, 7, 3 do
    add("electric-mining-drill", x + 1, 2, {
      bounding_box = { left_top = { x = x + 0.1, y = 1.1 }, right_bottom = { x = x + 2.9, y = 3.9 } },
    })
  end
  add("medium-electric-pole", 0, 5)
  return world, old
end

test("an old outpost blocks a plan, unless the player wants to replace it", function()
  local world, old = with_old_outpost()
  local other = world.make("other force", { name = "other" })
  local theirs = world.add("transport-belt", 3, 5, 1, { direction = 4, force = other })
  local chest = world.add("stone-wall", -3, -5)
  world.select(-12, -12, 12, 12)
  world.run()
  local around = session().plan.stats.drills
  assert(not world.find("replace").state and session().old_count == 0)
  world.check("replace", true)
  world.run()
  local plan, removed = session().plan, session().old_count
  assert(plan.stats.drills > around, "still plans around the old outpost")
  assert(world.visible() == #plan.entities + removed, "a mark for each old building")
  for _, entity in ipairs(old) do assert(not entity.to_be_deconstructed(), "removed before approval") end
  world.click("approve")
  assert(#world.ghosts() == #plan.entities)
  local marked = 0
  for _, entity in ipairs(old) do
    if entity.to_be_deconstructed() then marked = marked + 1 end
    if entity.type == "mining-drill" then assert(entity.to_be_deconstructed(), "an old drill stays") end
    if entity.position.x > 25 then assert(not entity.to_be_deconstructed(), "a belt far away goes") end
  end
  assert(marked == removed and marked > 6, marked .. " marked, " .. removed .. " announced")
  assert(not theirs.to_be_deconstructed() and not chest.to_be_deconstructed(), "removed what is not ours")
  -- The next patch starts with this off again.
  world.select(-12, -12, 12, 12)
  assert(not session().replace)
end)

test("something new to take down needs another look before it goes", function()
  local world = with_old_outpost()
  world.select(-12, -12, 12, 12)
  world.check("replace", true)
  world.run()
  local drill
  for _, entity in ipairs(session().plan.entities) do if entity.kind == "drill" then drill = entity end end
  local added = world.add("inserter", math.floor(drill.x), math.floor(drill.y))
  world.click("approve")
  assert(#world.ghosts() == 0 and not added.to_be_deconstructed(), "approved without showing it")
  world.run()
  world.click("approve")
  assert(#world.ghosts() > 0 and added.to_be_deconstructed())
end)

test("ghosts of an older plan make room for a new one", function()
  local world = planned()
  world.click("approve")
  local before = #world.ghosts()
  world.select(-12, -12, 12, 12)
  world.run()
  assert(not session().plan or session().plan.stats.drills < before)
  world.check("replace", true)
  world.run()
  local plan = session().plan
  world.click("approve")
  assert(#world.ghosts() == #plan.entities, #world.ghosts() .. " ghosts, not " .. #plan.entities)
end)

test("old pumpjacks and pipes can be replaced", function()
  local world = oil_field()
  world.run()
  local wells = session().plan.stats.drills
  world.click("approve")
  world.select(-12, -4, 20, 20)
  world.run()
  assert(not session().plan)
  world.check("replace", true)
  world.run()
  assert(session().plan.stats.drills == wells and session().old_count > wells)
  local size = #session().plan.entities
  world.click("approve")
  assert(#world.ghosts() == size)
end)

test("a drill for ore stays when an oil field is planned next to it", function()
  local world = fake.new()
  world.add("crude-oil", 5, 0)
  world.add("crude-oil", 24, 0)
  -- The area that they mine has the wells in it, but they can't mine oil.
  local drill = world.add("big-mining-drill", 0, 0)
  world.surface.create_entity({ name = "entity-ghost", inner_name = "big-mining-drill", position = { 0.5, 8.5 }, force = world.force })
  world.select(4, -1, 7, 2)
  world.check("replace", true)
  world.run()
  assert(session().old_count == 0, session().old_count .. " marked")
  world.add("big-mining-drill", 29, 0)
  world.click("add_wells")
  world.run()
  assert(session().plan.stats.wells == 2 and session().old_count == 0, "marked next to an added well")
  world.click("cancel")
  -- One in the way still goes, and so does a pumpjack on the well.
  local close = world.add("big-mining-drill", 6, 0)
  local jack = world.add("pumpjack", 5, 0)
  world.select(4, -1, 7, 2)
  world.check("replace", true)
  world.run()
  assert(session().old_count == 2, session().old_count .. " marked")
  world.click("approve")
  assert(close.to_be_deconstructed() and jack.to_be_deconstructed() and not drill.to_be_deconstructed())
end)

test("the player hears about ghosts and removals that fail", function()
  local world, old = with_old_outpost()
  world.select(-12, -12, 12, 12)
  world.check("replace", true)
  world.run()
  local create, failed, total = world.surface.create_entity, 0, #session().plan.entities
  world.surface.create_entity = function(options)
    if options.inner_name:find("drill") and failed == 0 then
      failed = 1
      return nil
    end
    return create(options)
  end
  for _, entity in ipairs(old) do
    if entity.type == "mining-drill" then entity.order_deconstruction = function() return false end end
  end
  world.click("approve")
  assert(failed == 1 and #world.ghosts() == total - 1)
  local texts = table.concat(world.texts, " ")
  assert(texts == "surveyor-message.not-placed surveyor-message.not-removed", texts)
  for i, ghost in ipairs(world.ghosts()) do assert(i == 1 or ghost.options.undo_index == 1, "not one undo step") end
end)

test("a big rock that can't be removed counts once", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  local asked, said = 0, nil
  local rock = world.add("tree", 0, 0, 1, { bounding_box = { left_top = { x = -2, y = -2 }, right_bottom = { x = 3, y = 3 } } })
  rock.order_deconstruction = function() asked = asked + 1 return false end
  world.select(-12, -12, 12, 12)
  world.run()
  world.player.print = function(text) said = text end
  world.click("approve")
  assert(asked == 1 and said[1] == "surveyor-message.not-removed" and said[2] == 1, "asked " .. asked .. " times")
end)

test("ore that no drill can mine is left out, and the rest can be planned", function()
  local world = fake.new()
  world.prototypes["copper-ore"].resource_category = "too-hard"
  patch(world, "copper-ore", 0, 0, 9)
  patch(world, "iron-ore", 25, 0, 5)
  world.select(-12, -12, 32, 12)
  world.run()
  assert(session().target == "iron-ore" and #session().ores == 1 and session().plan)
  world.click("cancel")
  world.select(-12, -12, 12, 12)
  assert(not session() and world.texts[#world.texts] == "surveyor-message.no-equipment")
end)

test("equipment that can't be built on this planet is not offered", function()
  local world = fake.new()
  for _, name in ipairs({ "burner-mining-drill", "underground-belt", "pumpjack" }) do
    world.prototypes[name].surface_conditions = { { property = "pressure", min = 10, max = 5000 } }
  end
  patch(world, "iron-ore", 0, 0, 9)
  world.add("crude-oil", 30, 0, 1500)
  world.select(-12, -12, 12, 12)
  assert(world.find("drill", "burner-mining-drill"), "not offered where it can be built")
  world.click("cancel")
  world.properties.pressure = 0
  world.select(-12, -12, 12, 12)
  assert(not world.find("drill", "burner-mining-drill") and world.find("drill", "electric-mining-drill"))
  world.run()
  assert(session().plan and count(session().plan, "underground-belt") == 0)
  world.click("cancel")
  world.select(28, -2, 32, 2)
  assert(not session() and world.texts[#world.texts] == "surveyor-message.no-equipment")
end)

test("a drill without the bonus from mining research gets none", function()
  local world = fake.new()
  local equipment = require("scripts.equipment")
  assert(math.abs(equipment.drill(world.force, "electric-mining-drill").productivity - 0.1) < 1e-9)
  world.prototypes["electric-mining-drill"].uses_force_mining_productivity_bonus = false
  assert(equipment.drill(world.force, "electric-mining-drill").productivity == 0)
end)

test("an old plan that can't be approved doesn't say that it removes anything", function()
  local world = with_old_outpost()
  world.select(-12, -12, 12, 12)
  world.check("replace", true)
  world.run()
  local function status() return world.screen["surveyor-menu"].panel.body.status end
  assert(status().removes, "it doesn't say what goes")
  world.click("pole", "substation")
  world.choose("style", 5)
  assert(session().plan and not session().job and status().heading.caption[1] == "surveyor-menu.no-plan")
  assert(not status().removes, "it still says what goes")
end)

test("trees are marked for removal, and only on approval", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  local tree = world.add("tree", 0, 0)
  world.select(-12, -12, 12, 12)
  world.run()
  assert(not tree.to_be_deconstructed())
  world.click("approve")
  local covered = false
  for _, ghost in ipairs(world.ghosts()) do
    local half = ghost.ghost_prototype.tile_width / 2
    if math.abs(ghost.position.x - 0.5) < half and math.abs(ghost.position.y - 0.5) < half then covered = true end
  end
  assert(tree.to_be_deconstructed() == covered)
end)

test("two ores: the bigger one first, switch, then mix", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  patch(world, "copper-ore", 22, 0, 7)
  world.select(-12, -12, 32, 12)
  world.run()
  assert(session().target == "iron-ore")
  local alone = session().plan.stats.ore_tiles
  world.click("ore", "copper-ore")
  world.run()
  assert(session().plan.stats.ore_tiles < alone)
  local function chosen()
    local list = {}
    for _, value in ipairs({ "iron-ore", "copper-ore", "mix" }) do
      if world.find("ore", value).toggled then list[#list + 1] = value end
    end
    return table.concat(list, " ")
  end
  assert(chosen() == "copper-ore", chosen())
  world.click("ore", "mix")
  world.run()
  assert(session().plan.stats.ore_tiles > alone and chosen() == "mix", chosen())
  world.click("ore", "mix")
  assert(not session().job, "choosing the mix again planned again")
  world.click("ore", "iron-ore")
  world.run()
  assert(session().plan.stats.ore_tiles == alone and chosen() == "iron-ore", chosen())
end)

test("a mix leaves out ores next to the selection", function()
  local world = fake.new()
  for y = -8, 8 do
    for x = -14, 13 do world.add(x < -7 and "iron-ore" or x < 0 and "copper-ore" or "uranium-ore", x, y) end
  end
  world.select(-15, -10, 0, 10)
  world.click("ore", "mix")
  world.run()
  local plan, drills = session().plan, 0
  for _, entity in ipairs(plan.entities) do
    if entity.kind == "drill" then
      drills = drills + 1
      local reach = world.prototypes[entity.name].get_mining_drill_radius()
      assert(entity.x + reach < 0.1, "a drill reaches the uranium")
    end
  end
  assert(drills > 0 and plan.stats.ore_tiles == 14 * 17, "wrong ore")
end)

test("only ores that one drill can mine with one fluid can be mixed", function()
  local world = fake.new()
  local uranium = world.prototypes["uranium-ore"].mineable_properties
  local survey = require("scripts.survey")
  assert(survey.can_mix({ "iron-ore", "copper-ore", "uranium-ore" }) and not survey.can_mix({ "iron-ore" }))
  world.prototypes["copper-ore"].mineable_properties.required_fluid = "water"
  assert(uranium.required_fluid and not survey.can_mix({ "copper-ore", "iron-ore", "uranium-ore" }))
  world.prototypes["iron-ore"].resource_category = "hard-solid"
  assert(not survey.can_mix({ "copper-ore", "iron-ore" }))
end)

-- The parts of the menu, top to bottom, by type and name.
local function shape(world)
  local list = {}
  for _, part in ipairs(world.screen["surveyor-menu"].panel.body.children) do
    list[#list + 1] = part.type .. " " .. part.name .. " " .. (part.type == "table" and #part.children or "")
  end
  return table.concat(list, "\n")
end

test("the menu keeps its shape and progress bar while planning and after", function()
  for _, ore in ipairs({ "iron-ore", "uranium-ore", "crude-oil" }) do
    local world = fake.new()
    if ore == "crude-oil" then
      world.add(ore, 0, 0) world.add(ore, 9, 5)
    else
      patch(world, ore, 0, 0, 9)
    end
    world.select(-12, -12, 12, 12)
    local function status() return world.screen["surveyor-menu"].panel.body.status end
    local before = shape(world)
    assert(status().heading.caption[1] == "surveyor-menu.calculating" and status().bar.value < 1)
    world.fire("on_tick")
    assert(status().bar.value > 0 or not session().job, "the progress bar does not move")
    world.run()
    assert(status().heading.caption[1] == "surveyor-menu.ready" and status().bar.value == 1, "not shown as ready")
    assert(shape(world) == before, "the menu changed from\n" .. before .. "\nto\n" .. shape(world))
    world.click("pole", "small-electric-pole")
    assert(shape(world) == before and status().bar.value < 1)
  end
end)

test("unknown saved choices are replaced", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  world.select(-12, -12, 12, 12)
  local options = storage.options[1]
  assert(options.style == "auto" and options.direction == "auto" and options.goal == "default")
  world.run()
  options.goal, options.style = "gone", "gone"
  world.select(-12, -12, 12, 12)
  assert(options.goal == "default" and options.style == "auto" and not session().problem)
end)

test("the status says how much ore is missed", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 14)
  world.select(-20, -20, 20, 20)
  world.click("drill", "burner-mining-drill")
  local status = function() return world.screen["surveyor-menu"].panel.body.status end
  assert(not status().missed, "shown before there is a plan")
  world.run()
  local stats = session().plan.stats
  assert((stats.missed_ore > 0) == (status().missed ~= nil), "wrong about the missed ore")
  world.choose("goal", 3)
  world.run()
  world.choose("style", 4)
  stats = session().plan.stats
  assert(stats.missed_ore > 0 and status().missed, "nothing about the missed ore")
  assert(status().missed.caption[1] == "surveyor-menu.missed-ore")
  assert(world.shaded() > 0 and world.shaded() == stats.ore_tiles - stats.covered_tiles, "wrong ore is shaded")
  world.click("cancel")
  assert(world.shaded() == 0, "a shade is left over")
end)

test("empty selections and huge patches only show a message", function()
  local world = fake.new()
  world.select(0, 0, 5, 5)
  assert(world.texts[1] == "surveyor-message.no-ore")
  for y = 0, 100 do for x = 0, 100 do world.add("iron-ore", x, y) end end
  world.select(0, 0, 101, 101)
  assert(world.texts[2] == "surveyor-message.too-big" and not session())
end)

test("two large ores can be selected together, but not mixed", function()
  local world = fake.new()
  for y = 0, 59 do for x = 0, 179 do world.add(x < 90 and "iron-ore" or "copper-ore", x, y) end end
  world.select(0, 0, 180, 60)
  assert(session() and #world.texts == 0, world.texts[1])
  assert(#session().ores == 2 and not session().can_mix and not world.find("ore", "mix"), "too much ore to mix")
  world.click("cancel")
  -- One that is too big by itself is left out.
  for y = 60, 139 do for x = 0, 89 do world.add("iron-ore", x, y) end end
  world.select(0, 0, 180, 140)
  assert(world.texts[1] == "surveyor-message.too-big" and #session().ores == 1 and session().target == "copper-ore")
end)

test("an ore that is too big stays out of a mix of the others", function()
  local world = fake.new()
  for y = 0, 100 do for x = 0, 100 do world.add("iron-ore", x, y) end end
  patch(world, "copper-ore", 10, 111, 9)
  patch(world, "uranium-ore", 32, 111, 9)
  world.select(-5, -5, 105, 125)
  assert(world.texts[1] == "surveyor-message.too-big" and #session().ores == 2)
  world.click("ore", "mix")
  local scope = session().scope
  assert(#scope.ores == 2, "the mix has " .. table.concat(scope.ores, ", "))
  for _, tile in ipairs(scope.resources) do
    assert((tile.name == "iron-ore") == (tile.is_foreign or false), tile.name .. " is on the wrong list")
  end
end)

test("ore that needs a fluid gets pipes, and no drill without a connection", function()
  local world = fake.new()
  patch(world, "uranium-ore", 0, 0, 9)
  world.select(-11, -11, 11, 11)
  world.run()
  local current = session()
  assert(current.needs_fluid and current.plan and not current.needs_research and not current.problem)
  assert(count(current.plan, "pipe") + count(current.plan, "pipe-to-ground") == current.plan.stats.pipes)
  assert(not world.find("drill", "burner-mining-drill") and world.find("drill", "electric-mining-drill"))
  world.click("cancel")
  world.force.mining_with_fluid = false
  world.select(-11, -11, 11, 11)
  world.run()
  assert(session().needs_research, "missing research is not noticed")
end)

test("ordinary ore gets no pipes, unless it is mixed with one that needs them", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 8)
  patch(world, "uranium-ore", 18, 0, 5)
  world.select(-9, -9, 24, 9)
  world.run()
  assert(not session().plan.stats.pipes and world.find("drill", "burner-mining-drill"))
  world.click("ore", "mix")
  world.run()
  assert(session().needs_fluid and session().plan.stats.pipes, "no pipes for the mix")
end)

test("an oil field gets pumpjacks, pipes and poles", function()
  local world = oil_field()
  world.run()
  local current = session()
  assert(current.is_well and current.plan and not current.problem)
  assert(count(current.plan, "pumpjack") == 5 and current.plan.stats.pipes > 0 and current.plan.stats.poles > 0)
  -- 5 wells at 150%, 10 a second each, and 10% productivity.
  assert(math.abs(current.plan.stats.output - 82.5) < 1e-6, current.plan.stats.output)
  assert(world.find("jack", "pumpjack") and not world.find("belt") and not world.find("style"))
  assert(world.visible() == #current.plan.entities)
  world.click("pole", "small-electric-pole")
  world.run()
  assert(count(session().plan, "small-electric-pole") > 0)
  local plan = session().plan
  world.click("approve")
  assert(#world.ghosts() == #plan.entities and not session())
  for i, entity in ipairs(plan.entities) do
    assert(world.ghosts()[i].options.mirror == entity.mirror, "a mirrored pumpjack is built the wrong way")
  end
end)

test("wells that the player missed are only added when asked", function()
  local world = oil_field()
  world.run()
  assert(#session().missed_wells == 0 and not world.find("add_wells"), "nothing was missed")
  world.click("cancel")
  world.add("crude-oil", 30, 0) -- 20 or so from the field
  world.add("crude-oil", 50, 0) -- close to that one
  world.add("crude-oil", 70, 0) -- the player has not seen this part of the map
  world.add("crude-oil", 120, 0) -- too far
  world.add("crude-oil", 30, 20) -- has a pumpjack
  world.add("pumpjack", 30, 20)
  world.uncharted["2,0"] = true
  world.select(-12, -4, 20, 20)
  world.run()
  local before = session().plan.stats.wells
  assert(#session().missed_wells == 2, #session().missed_wells)
  assert(world.visible() == #session().plan.entities + 2, "no circles around the missed wells")
  world.click("add_wells")
  world.run()
  assert(session().plan.stats.wells == before + 2 and #session().missed_wells == 0 and not world.find("add_wells"))
  assert(world.visible() == #session().plan.entities)
  world.click("pole", "small-electric-pole")
  world.run()
  assert(session().plan.stats.wells == before + 2, "another option lost the added wells")
end)

test("missed wells never go over the limit", function()
  local world = fake.new()
  for i = 0, 58 do world.add("crude-oil", i % 10 * 6, math.floor(i / 10) * 6) end
  for i = 0, 3 do world.add("crude-oil", 70, i * 6) end
  world.select(-2, -2, 60, 60)
  assert(#session().missed_wells == 1, #session().missed_wells)
end)

test("beacons are offered for oil only, and their modules are requested", function()
  local world = oil_field()
  world.run()
  local plain = session().plan.stats
  assert(plain.beacons == 0 and not world.find("module") and #world.find("beacons_each").items == 5)
  world.choose("beacons_each", 2)
  local ticks = world.run()
  assert(ticks < 20, "the pipes were worked out again: " .. ticks)
  local plan = session().plan
  assert(plan.stats.beacons > 0 and plan.stats.pipes == plain.pipes and plan.stats.output > plain.output)
  assert(not world.find("beacon"), "a choice of one beacon")
  for slot = 1, 2 do
    assert(world.find("module", nil, slot).item == "speed-module-2", "the best speed module should be the first choice")
  end
  assert(world.offers("module", "speed-module") and world.offers("module", "efficiency-module"))
  assert(not world.find("module", nil, 3) and not world.offers("module", "productivity-module"))
  world.choose("beacons_each", 5)
  world.run()
  local most = session().plan.stats
  assert(most.beacons > plan.stats.beacons)
  world.pick("module", "efficiency-module", 2)
  world.run()
  local mixed = session().plan.stats
  assert(mixed.output < most.output and mixed.output > plain.output, "the second slot changes nothing")
  local count = mixed.beacons
  world.click("approve")
  local found = 0
  for _, ghost in ipairs(world.ghosts()) do
    if ghost.options.inner_name == "beacon" then
      found = found + 1
      local first, second = ghost.insert_plan[1], ghost.insert_plan[2]
      assert(first.id.name == "speed-module-2" and first.items.in_inventory[1].stack == 0)
      assert(second.id.name == "efficiency-module" and second.items.in_inventory[1].stack == 1)
    end
  end
  assert(found == count and count > 0)
end)

test("two efficiency modules save energy without changing the output", function()
  local world = oil_field()
  world.run()
  local plain = session().plan.stats
  world.choose("beacons_each", 2)
  world.pick("module", "efficiency-module", 1)
  world.pick("module", "efficiency-module", 2)
  world.run()
  local one = session().plan.stats
  assert(one.beacons > 0 and one.short_of_beacons == 0 and math.abs(one.output - plain.output) < 1e-6)
  world.choose("beacons_each", 5)
  world.run()
  -- One beacon already saves 90%, and no machine can save more than 80%.
  assert(session().plan.stats.beacons == one.beacons, "beacons that don't help")
end)

local function has_modules(ghost, expected)
  local found = {}
  for _, request in ipairs(ghost.insert_plan or {}) do
    for _, place in ipairs(request.items.in_inventory) do
      assert(place.inventory == expected.inventory, "the modules go in the wrong place")
      found[place.stack + 1] = request.id.name
    end
  end
  for slot = 1, 4 do assert(found[slot] == expected[slot], "slot " .. slot .. " has " .. tostring(found[slot])) end
end

test("drills get the modules that the player picks, and may have empty slots", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 10)
  world.select(-1, -1, 21, 21)
  world.run()
  local plain = session().plan.stats
  for slot = 1, 4 do assert(not world.find("machine_module", nil, slot).item, "slots should start empty") end
  assert(not world.find("machine_module", nil, 5) and world.offers("machine_module", "productivity-module"))
  world.pick("machine_module", "speed-module-2", 2)
  world.pick("machine_module", "productivity-module", 4)
  world.run()
  local per_drill = plain.potential_output / plain.drills
  local stats = session().plan.stats
  -- Research adds 10%, and the modules 4% productivity and 30% - 5% speed.
  local expected = per_drill * 1.25 * 1.14 / 1.1
  assert(math.abs(stats.potential_output / stats.drills - expected) < 1e-6)
  world.pick("machine_module", "none", 4)
  world.run()
  world.click("approve")
  local drills = 0
  for _, ghost in ipairs(world.ghosts()) do
    if ghost.ghost_type == "mining-drill" then
      drills = drills + 1
      has_modules(ghost, { [2] = "speed-module-2", inventory = defines.inventory.mining_drill_modules })
    end
  end
  assert(drills > 0)
  -- Drills with fewer slots only show those, and the choice is kept.
  world.select(-1, -1, 21, 21)
  world.run()
  assert(world.find("machine_module", nil, 2).item == "speed-module-2" and not world.find("machine_module", nil, 4).item)
  world.click("drill", "electric-mining-drill")
  world.run()
  assert(world.find("machine_module", nil, 3) and not world.find("machine_module", nil, 4))
  world.click("drill", "burner-mining-drill")
  world.run()
  assert(not world.find("machine_module"), "a burner drill has no slots")
end)

test("pumpjacks take modules, and beacons can stay empty", function()
  local world = oil_field()
  world.run()
  local plain = session().plan.stats
  world.pick("machine_module", "speed-module", 1)
  world.pick("machine_module", "speed-module", 2)
  assert(world.run() < 20, "the pipes were worked out again")
  local fast = session().plan.stats
  assert(math.abs(fast.output - plain.output * 1.4) < 1e-6, "output " .. fast.output)
  world.choose("beacons_each", 2)
  world.run()
  local with_beacons = session().plan.stats
  world.pick("module", "none", 1)
  world.pick("module", "none", 2)
  world.run()
  local empty = session().plan.stats
  assert(empty.beacons > 0 and math.abs(empty.output - fast.output) < 1e-6 and with_beacons.output > fast.output)
  -- What beacons add does not depend on the pumpjack's own modules: 2 * 0.3 * 1.5 of its own speed.
  assert(with_beacons.output - fast.output >= plain.output * 0.9 - 1e-6)
  world.click("approve")
  for _, ghost in ipairs(world.ghosts()) do
    if ghost.options.inner_name == "beacon" then has_modules(ghost, {}) end
    if ghost.options.inner_name == "pumpjack" then
      has_modules(ghost, { "speed-module", "speed-module", inventory = defines.inventory.mining_drill_modules })
    end
  end
end)

test("efficiency modules in a pumpjack leave less for beacons to save", function()
  local world = oil_field()
  world.run()
  world.pick("machine_module", "efficiency-module", 1)
  world.pick("machine_module", "efficiency-module", 2)
  world.choose("beacons_each", 5)
  world.pick("module", "efficiency-module", 1)
  world.pick("module", "none", 2)
  world.run()
  local stats = session().plan.stats
  -- The modules save 60%, and one beacon the other 20%.
  assert(stats.beacons > 0 and stats.beacons <= stats.drills, stats.beacons .. " beacons")
end)

test("a choice of beacon shows only when there are several", function()
  local world = oil_field()
  local other = {}
  for key, value in pairs(world.prototypes["beacon"]) do other[key] = value end
  other.name, other.module_inventory_size, other.distribution_effectivity = "big-beacon", 1, 3
  world.prototypes["big-beacon"] = world.make("big-beacon", other)
  storage.options[1].beacon = nil
  world.choose("beacons_each", 2)
  world.run()
  assert(world.find("beacon", "big-beacon").toggled and world.find("module", nil, 1) and not world.find("module", nil, 2))
  world.click("beacon", "beacon")
  world.run()
  assert(world.find("module", nil, 2) and count(session().plan, "beacon") > 0)
end)

test("modules that don't change the speed keep the planning going, and get built", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 10)
  world.select(-12, -12, 12, 12)
  for _ = 1, 5 do world.fire("on_tick") end
  local job = session().job
  assert(job, "it is done too soon for this test")
  world.pick("machine_module", "efficiency-module", 1)
  assert(session().job == job and #(session().kept or {}) == 0, "it starts again")
  assert(world.screen["surveyor-menu"].panel.body.status.bar.value > 0, "the bar starts again")
  world.run()
  world.pick("machine_module", "efficiency-module", 2)
  assert(not session().job and is_ready(world), "it plans again")
  world.click("approve")
  for _, ghost in ipairs(world.ghosts()) do
    if ghost.ghost_type == "mining-drill" then
      has_modules(ghost, { "efficiency-module", "efficiency-module", inventory = defines.inventory.mining_drill_modules })
    end
  end
end)

test("going back to earlier modules goes on with their plans", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 10)
  world.select(-12, -12, 12, 12)
  for _ = 1, 5 do world.fire("on_tick") end
  local first = session().job
  world.pick("machine_module", "speed-module", 1)
  local second = session().job
  assert(first and second and first ~= second, "faster drills need a new plan")
  world.pick("machine_module", "none", 1)
  assert(session().job == first and #session().kept == 1, "the first one starts again")
  world.run()
  local slow = session().plan
  -- The same module in another slot is the same to the planner.
  world.pick("machine_module", "speed-module", 3)
  assert(session().job == second)
  world.run()
  assert(session().plan ~= slow and session().plan.stats.potential_output / session().plan.stats.drills
    > slow.stats.potential_output / slow.stats.drills)
  world.pick("machine_module", "none", 3)
  assert(not session().job and is_ready(world) and session().plan == slow, "a finished plan is made again")
  assert(world.visible() == #slow.entities)
  world.choose("goal", 2)
  assert(session().job and not session().kept, "plans for another goal are kept")
  world.run()
  -- Only one unfinished job is kept, however many modules the player tries.
  world.pick("machine_module", "speed-module", 1)
  world.pick("machine_module", "speed-module", 2)
  world.pick("machine_module", "speed-module", 3)
  local jobs = 0
  for _, plans in ipairs(session().kept) do if plans.job then jobs = jobs + 1 end end
  assert(jobs == 1 and #session().kept == 2, jobs .. " jobs of " .. #session().kept)
end)

test("the progress bar is full when the plan on screen is ready", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 10)
  world.select(-12, -12, 12, 12)
  local function check(when)
    assert(session().job and not session().is_stale, "the other layouts should still be planned " .. when)
    assert(is_ready(world), "it isn't ready " .. when)
    local value = world.screen["surveyor-menu"].panel.body.status.bar.value
    assert(value == 1, "the bar is at " .. value .. " " .. when)
  end
  -- Until the chosen layout is there, and the others are still being planned.
  while session().is_stale do world.fire("on_tick") end
  check("at first")
  world.pick("machine_module", "efficiency-module", 1)
  check("after a module that changes nothing")
  world.pick("machine_module", "speed-module", 2)
  assert(session().is_stale and not is_ready(world))
  world.pick("machine_module", "none", 2)
  check("back at the first modules")
  local first = session().plan.style
  world.choose("style", first == "standard" and 3 or 2)
  assert(session().is_stale and not is_ready(world))
  while session().is_stale do world.fire("on_tick") end
  for index = 1, 10 do
    if require("scripts.menu").styles[index] == first then world.choose("style", index) end
  end
  check("back at the first layout")
end)

test("beacons are not offered without modules, or for ore", function()
  local world = oil_field()
  world.click("cancel")
  world.locked["speed-module"], world.locked["speed-module-2"] = true, true
  world.select(-12, -4, 20, 20)
  world.run()
  assert(world.find("beacons_each"), "efficiency modules alone are enough")
  world.locked["efficiency-module"] = true
  world.click("cancel")
  world.select(-12, -4, 20, 20)
  world.run()
  assert(not world.find("beacons_each"), "offered without any modules")
  world.click("cancel")
  world.locked = {}
  patch(world, "iron-ore", 40, 0, 7)
  world.select(30, -9, 50, 9)
  world.run()
  assert(not world.find("beacons_each"), "offered for ore")
end)

-- Does any pipe or pumpjack of the plan open onto this tile?
local function touches(plan, x, y)
  for _, entity in ipairs(plan.entities) do
    local dx, dy = math.abs(entity.x - x - 0.5), math.abs(entity.y - y - 0.5)
    if entity.name == "pipe" and dx + dy == 1 then return true end
  end
  return false
end

test("pipes keep away from the ones that are there, and from ones built before approving", function()
  local world = oil_field()
  world.run()
  world.click("cancel")
  -- A pipe right beside where the plan has one.
  world.select(-12, -4, 20, 20)
  world.run()
  local spot
  for _, entity in ipairs(session().plan.entities) do
    if entity.name == "pipe" and not spot then
      for _, side in ipairs({ { 0, -1 }, { 1, 0 }, { 0, 1 }, { -1, 0 } }) do
        local x, y, is_free = math.floor(entity.x) + side[1], math.floor(entity.y) + side[2], true
        for _, other in ipairs(session().plan.entities) do
          local half = other.size / 2
          if math.abs(other.x - x - 0.5) < half and math.abs(other.y - y - 0.5) < half then is_free = false end
        end
        if is_free then spot = { x, y } end
      end
    end
  end
  assert(spot and touches(session().plan, spot[1], spot[2]), "nowhere to put the pipe")
  world.add("pipe", spot[1], spot[2])
  world.click("approve")
  assert(#world.ghosts() == 0 and session().job, "approved a plan that joins the player's pipe")
  world.run()
  assert(not touches(session().plan, spot[1], spot[2]), "a new pipe joins the player's pipe")
  world.click("approve")
  assert(#world.ghosts() > 0)
end)

test("the survey finds what new belts and pipes could connect to", function()
  local world = fake.new()
  local survey = require("scripts.survey")
  world.add("pipe-to-ground", 0, 0, nil, { direction = 4 })
  world.add("underground-belt", 5, 0, nil, { direction = 4, belt_to_ground_type = "input" })
  world.add("transport-belt", 0, 5, nil, { direction = 8 })
  world.add("pumpjack", 5, 5, nil, { direction = 0, mirroring = true })
  world.surface.create_entity({ name = "entity-ghost", inner_name = "underground-belt", position = { 9.5, 9.5 }, direction = 0, type = "output" })
  local belt = { name = "transport-belt", underground = "underground-belt", underground_distance = 5 }
  local pipe = { name = "pipe", underground = "pipe-to-ground", underground_distance = 10 }
  local function list(tiles)
    local parts = {}
    for i, tile in ipairs(tiles) do parts[i] = table.concat({ tile.x, tile.y, tile.direction }, ",") end
    return table.concat(parts, " ")
  end
  local found = survey.existing(world.surface, { { -3, -3 }, { 12, 12 } }, belt, pipe)
  assert(list(found.openings) == "1,0,12 4,3,8", list(found.openings))
  assert(list(found.tunnels) == "0,0,12 5,0,4 9,9,8", list(found.tunnels))
  assert(list(found.drops) == "0,6 5,4 9,8", list(found.drops))
  assert(#found.belts == 3)
  local signature = survey.signature(found)
  world.add("pipe", 8, 0)
  assert(survey.signature(survey.existing(world.surface, { { -3, -3 }, { 12, 12 } }, belt, pipe)) ~= signature)
end)

test("a blocked well is left out and reported", function()
  local world = oil_field()
  world.run()
  world.click("cancel")
  world.add("stone-wall", 5, 15)
  world.select(-12, -4, 20, 20)
  world.run()
  local stats = session().plan.stats
  assert(stats.drills == 4 and stats.wells == 5)
end)

test("the menu switches between ore and oil in one selection", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 7)
  world.add("crude-oil", 20, 0, 1000)
  world.add("crude-oil", 27, 4, 1000)
  world.select(-9, -9, 30, 9)
  world.run()
  assert(not session().is_well and not world.find("ore", "mix"), "ore and oil can't be mixed")
  world.click("ore", "crude-oil")
  world.run()
  assert(session().is_well and session().plan.stats.wells == 2)
  world.click("ore", "iron-ore")
  world.run()
  assert(not session().is_well and session().plan.stats.belts > 0)
end)

test("only equipment the force can make is offered", function()
  local world = fake.new()
  world.locked["big-mining-drill"], world.locked["substation"] = true, true
  world.locked["underground-belt"] = true
  patch(world, "iron-ore", 0, 0, 9)
  world.select(-12, -12, 12, 12)
  world.run()
  assert(not world.find("drill", "big-mining-drill") and not world.find("pole", "substation"))
  assert(world.find("drill", "electric-mining-drill"))
end)

test("equipment that the planner can't use is not offered", function()
  local world = fake.new()
  local function change(name, copy_of, changes)
    local fields = {}
    for key, value in pairs(world.prototypes[copy_of]) do fields[key] = value end
    for key, value in pairs(changes) do fields[key] = value end
    fields.name = name
    world.prototypes[name] = world.make(name, fields)
  end
  local function always(value) return function() return value end end
  change("slow-drill", "electric-mining-drill", { mining_speed = 0 })
  change("blind-drill", "electric-mining-drill", { get_mining_drill_radius = always(0) })
  change("side-drill", "electric-mining-drill", { vector_to_place_result = { 1.85, 0 } })
  change("between-drill", "electric-mining-drill", { vector_to_place_result = { 0.5, -1.85 } })
  change("lone-pole", "medium-electric-pole", { get_max_wire_distance = always(0) })
  change("still-belt", "transport-belt", { belt_speed = 0 })
  patch(world, "iron-ore", 0, 0, 9)
  world.select(-12, -12, 12, 12)
  for _, pair in ipairs({ { "drill", "slow-drill" }, { "drill", "blind-drill" }, { "drill", "side-drill" },
    { "drill", "between-drill" },
    { "pole", "lone-pole" }, { "belt", "still-belt" } }) do
    assert(not world.find(pair[1], pair[2]), pair[2] .. " is offered")
  end
  assert(world.find("drill", "electric-mining-drill") and world.find("belt", "transport-belt"))
end)

test("the survey sees everything that a plan can reach, also with a wide drill", function()
  local layout = require("planner.layout")
  for _, shape in ipairs({ { 3, 2.49 }, { 5, 6.49 }, { 5, 7 }, { 4, 3.5 }, { 2, 0.99 } }) do
    local world = fake.new()
    local survey, support = require("scripts.survey"), require("tests.support")
    local drill = { name = "electric-mining-drill", size = shape[1], radius = shape[2], speed = 1 }
    patch(world, "iron-ore", 0, 0, 5)
    for x = 5, 40 do world.add("stone-wall", x, 0) end
    local request = survey.request(world.surface, { { -9, -9 }, { 9, 9 } }, "iron-ore", false, drill,
      support.belts.yellow, { support.poles.substation })
    local farthest = 0
    for _, tile in ipairs(request.blocked) do farthest = math.max(farthest, tile.x) end
    assert(farthest >= 5 + layout.margin(drill, support.poles.substation), "sees only up to " .. farthest)
    request.direction = "auto"
    local job = assert(layout.start(request))
    repeat layout.step(job, 1) until not job.flows
    for _, field in ipairs(job.fields) do assert(field.grid.x1 <= farthest or field.flow ~= 4, "plans past what it sees") end
  end
end)

test("the chosen layout shows before the others are done, and another one can go first", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 14)
  world.select(-20, -20, 20, 20)
  local function wait()
    for _ = 1, 5000 do
      if is_ready(world) then return end
      world.fire("on_tick")
    end
    error("never ready")
  end
  wait()
  assert(session().job and session().plan.style == "auto", "not before the others")
  world.choose("style", 5)
  assert(not is_ready(world) and session().job)
  wait()
  assert(session().job and session().plan.style == "tight")
  world.choose("style", 1)
  assert(is_ready(world) and session().plan.style == "auto", "should be ready at once")
  world.click("approve")
  assert(#world.ghosts() > 0 and not session())
  world.fire("on_tick")
end)

test("the Auto layout takes another layout if that turns out better", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 14)
  world.select(-20, -20, 20, 20)
  for _ = 1, 5000 do
    if is_ready(world) then break end
    world.fire("on_tick")
  end
  local first = session().plan
  assert(session().job and first.style == "auto" and not first.made_from)
  -- Say that a belt of the first plan can't be carried on, so that one of the others wins.
  session().job.plans.auto.is_shut = true
  world.run()
  local plan = session().plan
  assert(is_ready(world) and plan.style == "auto" and plan.made_from and plan ~= first)
  assert(world.visible() == #plan.entities, "old preview left on screen")
end)

test("poles are listed small, medium, big, substation", function()
  planned()
  assert(table.concat(session().poles, " ") == "small-electric-pole medium-electric-pole big-electric-pole substation")
  assert(storage.options[1].pole == "medium-electric-pole", "medium should be the first choice")
end)

test("a look at a layout that can't be planned doesn't throw away the work so far", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 10)
  world.select(-12, -12, 12, 12)
  world.click("pole", "substation")
  for _ = 1, 3 do world.fire("on_tick") end
  local job = session().job
  assert(job, "it is done too soon for this test")
  world.choose("style", 5)
  assert(session().problem == "needs-small-pole" and not session().job, "it still plans")
  world.choose("style", 6)
  world.choose("style", 1)
  assert(session().job == job and not session().problem, "it starts again")
  -- Also with other modules in between.
  world.choose("style", 5)
  world.pick("machine_module", "speed-module", 1)
  world.pick("machine_module", "none", 1)
  world.choose("style", 1)
  assert(session().job == job, "it starts again after other modules")
  world.choose("style", 5)
  world.choose("goal", 2)
  world.choose("style", 1)
  assert(session().job ~= job, "it goes on with another goal")
  world.run()
  assert(is_ready(world) and session().plan.style == "auto")
end)

test("a layout that can't use the chosen pole says why, and works again with another", function()
  local world = planned()
  world.choose("style", 5)
  assert(session().plan.style == "tight" and not session().problem)
  local plan, shown = session().plan, world.visible()
  world.click("pole", "substation")
  assert(not session().job and session().problem == "needs-small-pole", "it plans a layout that can't work")
  assert(session().plan == plan and world.visible() == shown, "the old preview is gone")
  assert(not world.screen["surveyor-menu"].actions.approve.enabled, "the old plan can still be built")
  local items = world.find("style").items
  assert(items[5][1] == "surveyor-menu.misfit" and items[6][1] == "surveyor-menu.misfit" and items[2][1] == "surveyor-style.standard")
  world.choose("style", 2)
  world.run()
  assert(session().plan.style == "standard" and not session().problem)
  -- There and back needs no new planning.
  world.choose("style", 6)
  assert(session().problem == "needs-longer-tunnel" and session().is_stale and not session().job)
  world.choose("style", 3)
  assert(session().plan.style == "compact" and not session().problem and not session().job and is_ready(world))
  world.choose("style", 5)
  world.click("pole", "medium-electric-pole")
  world.run()
  assert(session().plan.style == "tight" and not session().problem)
end)

test("wells that can't be planned don't keep the player from planning ore", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 5)
  for i = 0, 60 do world.add("crude-oil", 20 + i % 10 * 6, math.floor(i / 10) * 6) end
  world.select(-9, -9, 90, 60)
  assert(world.texts[1] == "surveyor-message.too-many-wells" and #session().ores == 1 and session().target == "iron-ore")
  world.click("cancel")
  world.select(15, -9, 90, 60)
  assert(#world.texts == 2 and not session())
end)

test("pumpjacks are only offered once the player can make them", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 5)
  world.add("crude-oil", 20, 0)
  world.locked["pumpjack"] = true
  world.select(-9, -9, 30, 9)
  assert(#session().ores == 1 and #world.texts == 0)
  world.click("cancel")
  world.select(15, -9, 30, 9)
  assert(world.texts[1] == "surveyor-message.no-equipment" and not session())
end)

test("ore and wells in parts of the map that the player has not seen stay a secret", function()
  local world = fake.new()
  patch(world, "iron-ore", 32, 5, 6)
  world.add("crude-oil", 40, 20)
  world.uncharted["1,0"], world.uncharted["1,-1"] = true, true
  world.select(20, -5, 60, 25)
  world.run()
  assert(#session().ores == 1 and session().plan)
  for _, ore in ipairs(session().scope.resources) do assert(ore.x < 32, "unseen ore is planned") end
  world.click("cancel")
  world.select(32, -1, 60, 25)
  assert(world.texts[1] == "surveyor-message.no-ore" and not session())
end)

test("patches that are too far apart get a message instead of a long wait", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 5)
  patch(world, "iron-ore", 200, 200, 5)
  world.select(-9, -9, 210, 210)
  assert(session().problem == "too-far-apart" and not session().job)
  world.click("cancel")
  world.select(-9, -9, 9, 9)
  world.run()
  assert(session().plan and not session().problem)
end)

test("planning does not read the equipment again each tick", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 12)
  world.select(-15, -15, 15, 15)
  local equipment = require("scripts.equipment")
  local before, count = equipment.machine_modules, 0
  equipment.machine_modules = function(...) count = count + 1 return before(...) end
  world.run()
  equipment.machine_modules = before
  assert(count < 20, count .. " times")
end)

test("the menu stays on the screen, also a small one", function()
  local world = planned()
  local frame = world.screen["surveyor-menu"]
  frame.location = { x = 1800, y = 1000 }
  world.click("cancel")
  world.player.display_resolution = { width = 1280, height = 720 }
  world.select(-12, -12, 12, 12)
  frame = world.screen["surveyor-menu"]
  assert(frame.location.x == 1080 and frame.location.y == 520, frame.location.x .. "," .. frame.location.y)
  assert(frame.panel.body.style.maximal_height == 470)
end)

test("choices are kept for the next patch", function()
  local world = planned()
  world.click("drill", "burner-mining-drill")
  world.run()
  world.click("cancel")
  world.select(-12, -12, 12, 12)
  world.run()
  assert(session().plan.entities[1].name == "burner-mining-drill")
end)

test("ore that is gone while the menu is open is not an error", function()
  local world = planned()
  for i = #world.entities, 1, -1 do world.entities[i] = nil end
  world.click("drill", "burner-mining-drill")
  assert(session().problem == "no-resources" and session().plan)
end)

test("other options use the ore that was read before, unless it changed", function()
  local world = planned()
  local find, reads = world.surface.find_entities_filtered, 0
  world.surface.find_entities_filtered = function(filter)
    if filter.type == "resource" and not filter.invert then reads = reads + 1 end
    return find(filter)
  end
  local function count_reads(goal)
    reads = 0
    world.choose("goal", goal)
    return reads - 1 -- counting them finds them, too
  end
  assert(count_reads(2) == 0, "it reads the ore again")
  table.remove(world.entities, 1)
  assert(count_reads(1) > 0, "it does not see that ore is gone")
  assert(count_reads(2) == 0)
  game.tick = 5000
  assert(count_reads(1) > 0, "it never looks again")
  world.run()
  assert(is_ready(world) and session().plan.stats.ore_tiles == #world.entities)
end)

test("leaving, being removed, and losing the surface all clean up", function()
  for _, event in ipairs({ "on_player_left_game", "on_player_changed_force", "on_pre_surface_deleted",
    "on_pre_surface_cleared", "on_player_removed" }) do
    local world = planned()
    if event == "on_player_removed" then world.player = nil end
    world.fire(event, { surface_index = 1 })
    assert(not session() and world.visible() == 0, event)
    world.fire("on_tick")
  end
  local world = planned()
  world.handlers.changed()
  assert(not session() and world.visible() == 0 and not world.screen["surveyor-menu"])
end)

test("a click after the session is gone just closes the menu", function()
  local world = planned()
  storage.sessions[1] = nil
  world.click("approve")
  assert(not world.screen["surveyor-menu"] and #world.ghosts() == 0)
end)

test("every text the menu uses is in the locale file", function()
  local known, section = {}, ""
  for line in io.lines("locale/en/surveyor.cfg") do
    section = line:match("^%[(.-)%]$") or section
    local key = line:match("^([^=;%[]+)=")
    if key then known[section .. "." .. key] = true end
  end
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  patch(world, "copper-ore", 22, 0, 7)
  world.select(-12, -12, 32, 12)
  world.run()
  local function look(value)
    if type(value) ~= "table" then return end
    if type(value[1]) == "string" and value[1]:find("^surveyor") then assert(known[value[1]], "missing " .. value[1]) end
    for _, inner in ipairs(value) do look(inner) end
  end
  local function walk(parent)
    for _, child in ipairs(parent.children) do
      look(child.caption); look(child.tooltip); look(child.items)
      walk(child)
    end
  end
  walk(world.screen)
  for _, file in ipairs({ "scripts/session.lua", "planner/wells.lua", "planner/layout.lua", "planner/planning.lua", "scripts/survey.lua", "scripts/menu.lua" }) do
    for line in io.lines(file) do
      for key in line:gmatch('"(surveyor%-%a+%.[%w%-_]+)"') do
        if key:sub(-1) ~= "." then assert(known[key], "missing " .. key) end
      end
    end
  end
  -- Every error code there is, which each need a text or the general one.
  local codes = { "no-resources", "no-layout", "internal", "style-does-not-fit", "needs-small-pole",
    "needs-longer-tunnel", "needs-odd-drill", "no-fluid" }
  for _, file in ipairs({ "planner/wells.lua", "planner/layout.lua", "planner/planning.lua", "scripts/survey.lua" }) do
    for line in io.lines(file) do
      for code in line:gmatch('"([%a]+%-[%a%-]+)"') do
        if line:find("return") and not code:find("^surveyor") then codes[#codes + 1] = code end
      end
    end
  end
  for _, code in ipairs(codes) do
    session().problem = code
    require("scripts.menu").show(world.player, session(), storage.options[1])
    local shown = world.screen["surveyor-menu"].panel.body.status.children[3].caption[1]
    assert(known[shown] and shown:find("^surveyor%-problem"), code .. " shows " .. tostring(shown))
  end
end)

test("the automatic pole is off at first, and shows which pole it chose", function()
  local world = planned()
  assert(storage.options[1].pole ~= "auto" and not world.find("pole", "auto").toggled)
  world.click("pole", "auto")
  assert(session().job and session().is_stale and world.visible() > 0, "the old preview went away")
  world.run()
  assert(storage.options[1].pole == "auto" and world.find("pole", "auto").toggled and not session().problem, session().problem)
  local plan, shown = session().plan, nil
  local function look(parent)
    for _, child in ipairs(parent.children) do
      if type(child.caption) == "table" and child.caption[1] == "surveyor-stats.poles-of-kind" then shown = child.caption end
      look(child)
    end
  end
  look(world.screen)
  assert(shown and shown[2] == plan.stats.poles and shown[3][1] == "entity-name." .. plan.pole, "the menu doesn't say which pole")
  for style = 1, 6 do
    world.choose("style", style)
    local problem = session().problem
    -- The drill that is chosen first is too large for Woven with these belts.
    assert(not session().job and (not problem or problem == "needs-longer-tunnel"), "layout " .. style .. ": " .. tostring(problem))
  end
  world.choose("style", 1)
  world.click("approve")
  local poles = 0
  for _, ghost in ipairs(world.ghosts()) do if ghost.options.inner_name == plan.pole then poles = poles + 1 end end
  assert(poles == plan.stats.poles and #world.ghosts() == #plan.entities)
end)

test("the automatic pole shows the plan of the first pole while it tries the others", function()
  local world = fake.new()
  patch(world, "iron-ore", 0, 0, 9)
  world.select(-12, -12, 12, 12)
  world.click("pole", "auto")
  local function wait()
    local ticks = 0
    while session().is_stale and session().job do
      world.fire("on_tick")
      ticks = ticks + 1
    end
    return ticks
  end
  for _, style in ipairs({ 1, 2 }) do
    world.choose("style", style)
    world.choose("goal", style)
    wait()
    local job, finished = session().job, 0
    assert(job and job.jobs and is_ready(world), "no plan before all is done")
    for _, own in ipairs(job.jobs) do
      if require("planner.layout").has_finished(own, style == 1 and "auto" or "standard") then finished = finished + 1 end
    end
    assert(finished == 1, "it waited for " .. finished .. " poles")
    world.run()
    local shown = session().plan
    for _, plan in ipairs(session().result.plans) do
      if plan.style == shown.style then assert(plan == shown, "the plan on screen is not the best one") end
    end
    assert(world.visible() == #shown.entities and is_ready(world))
  end
end)

test("the automatic pole only takes poles that can be made", function()
  local world = fake.new()
  world.locked["medium-electric-pole"], world.locked["substation"], world.locked["big-electric-pole"] = true, true, true
  patch(world, "iron-ore", 0, 0, 9)
  world.select(-12, -12, 12, 12)
  world.click("pole", "auto")
  world.run()
  assert(session().plan.pole == "small-electric-pole" and not session().problem)
end)

test("the automatic pole works for oil, beacons, burner drills and the export", function()
  local world = oil_field()
  world.run()
  world.click("pole", "auto")
  world.run()
  assert(session().plan.pole and session().plan.stats.drills == 5 and not session().problem)
  assert(session().result.routed, "the pipes are lost")
  world.choose("beacons_each", 3)
  for _ = 1, 3 do world.fire("on_tick") end
  world.click("pole", "medium-electric-pole")
  world.fire("on_tick")
  world.click("pole", "auto")
  world.run()
  assert(session().plan.stats.beacons > 0 and not session().problem and not world.logged, world.logged)
  local plan = session().plan
  world.fire("surveyor-export")
  assert(#world.exported.request.poles == 4 and not world.exported.request.pole)
  local again = require("planner.planning").plan(world.exported.request).best
  assert(again.pole == plan.pole and #again.entities == #plan.entities, "the exported field plans differently")
  world.click("cancel")
  patch(world, "iron-ore", 60, 0, 6)
  world.select(50, -10, 70, 10)
  world.click("drill", "burner-mining-drill")
  world.run()
  assert(not session().problem and session().plan.stats.poles == 0 and not session().plan.pole)
  world.click("drill", "electric-mining-drill")
  world.run()
  assert(session().plan.pole and not session().problem)
end)

test("new modules in the drills keep the plans of the automatic pole", function()
  local world = planned()
  world.click("pole", "auto")
  world.run()
  local before = session().plan
  world.pick("machine_module", "speed-module", 1)
  world.fire("on_tick")
  world.pick("machine_module", "none", 1)
  assert(not session().job and session().plan.pole == before.pole and #session().plan.entities == #before.entities)
  world.pick("machine_module", "speed-module", 1)
  world.run()
  assert(not session().problem and session().plan.stats.output > before.stats.output)
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0)
