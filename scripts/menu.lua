-- The options menu. It only shows a session and never changes one: each control
-- carries a tag that says what it sets, and scripts/session.lua acts on it.

local shared = require("shared")
local equipment = require("scripts.equipment")

local menu = {}

local NAME = "surveyor-menu"
local BUTTONS_PER_ROW = 8
local STATUS_WIDTH = 360
local HIGHLIGHT = { 1, 0.8, 0.3 }
local START_Y = 120 -- where the menu opens at first
local MIN_VISIBLE = 200 -- how much of the menu has to stay on the screen
local EDGES = 130 -- the height of the title bar, the buttons and the space around them

menu.mix = "mix" -- what the ore row sets for all ores at once
menu.auto_pole = "auto" -- what the pole row sets to let the planner choose

menu.styles = { "auto", "standard", "compact", "sparse", "tight", "woven" }
menu.goals = { "default", "output", "economy" }
menu.directions = { "auto", "north", "east", "south", "west" }
menu.beacons_each = { "none", "one", "two", "four", "most" }

-- The problems that have a text of their own.
local PROBLEMS = {
  ["no-resources"] = true, ["no-layout"] = true, ["style-does-not-fit"] = true, ["needs-small-pole"] = true,
  ["needs-longer-tunnel"] = true, ["needs-odd-drill"] = true, ["no-fluid"] = true, ["internal"] = true,
  ["too-far-apart"] = true,
}

local function tag(option, value, slot)
  return { surveyor = option, value = value, slot = slot }
end

local function find(player)
  local frame = player.gui.screen[NAME]
  if not (frame and frame.valid) then return nil end
  if frame.panel then return frame end
  -- An open menu in a game that was saved with an older version of the mod.
  frame.destroy()
end

local function row(parent, caption)
  local label = parent.add({ type = "label", caption = caption, style = "semibold_label" })
  label.style.minimal_width = 90
  return parent
end

local function fill_icons(icons, option, names, selected)
  for _, name in ipairs(names) do
    icons.add({
      type = "sprite-button", style = "slot_button", sprite = "entity/" .. name,
      toggled = name == selected, elem_tooltip = { type = "entity", name = name }, tags = tag(option, name),
    })
  end
end

local function add_icons(parent, caption, option, names, selected)
  row(parent, caption)
  local icons = parent.add({ type = "table", column_count = BUTTONS_PER_ROW, style = "filter_slot_table" })
  fill_icons(icons, option, names, selected)
  return icons
end

-- One button for each ore, and one to mine them all.
local function add_ores(parent, session)
  if #session.ores < 2 then return end
  local icons = add_icons(parent, { "surveyor-menu.ore" }, "ore", session.ores, not session.allow_mixed and session.target or nil)
  if session.can_mix then
    icons.add({
      type = "sprite-button", style = "slot_button", sprite = shared.mix_sprite,
      toggled = session.allow_mixed, tooltip = { "surveyor-menu.mix-tooltip" }, tags = tag("ore", menu.mix),
    })
  end
end

-- One button for each pole, after one that lets the planner choose.
local function add_poles(parent, session, options)
  row(parent, { "surveyor-menu.pole" })
  local icons = parent.add({ type = "table", column_count = BUTTONS_PER_ROW, style = "filter_slot_table" })
  icons.add({
    type = "sprite-button", style = "slot_button", sprite = "virtual-signal/signal-A",
    toggled = options.pole == menu.auto_pole, tooltip = { "surveyor-menu.auto-pole-tooltip" }, tags = tag("pole", menu.auto_pole),
  })
  fill_icons(icons, "pole", session.poles, options.pole)
end

-- A button for each module slot, next to each other like in the game's own machines. A click opens
-- the game's list of the modules in `names`. label: the name of the caption.
local function add_slots(parent, label, option, names, chosen, count)
  if #names == 0 or count == 0 then return end
  row(parent, { "surveyor-menu." .. label })
  local slots = parent.add({ type = "table", column_count = BUTTONS_PER_ROW, style = "filter_slot_table" })
  for slot = 1, count do
    local name = chosen[slot] ~= equipment.no_module and chosen[slot] or nil
    slots.add({
      type = "choose-elem-button", style = "slot_button", elem_type = "item", item = name,
      elem_filters = { { filter = "name", name = names } }, tooltip = { "surveyor-menu.module-tooltip" },
      elem_tooltip = name and { type = "item", name = name } or nil, tags = tag(option, nil, slot),
    })
  end
end

-- misfits: the values that can't work now, each with the reason, or nil. The game can't turn off
-- a single item of a list, so these are gray and say why.
local function add_choice(parent, caption, option, values, selected, tooltip, misfits)
  row(parent, caption)
  local items, index = {}, 1
  for i, value in ipairs(values) do
    items[i] = { "surveyor-" .. option .. "." .. value }
    if misfits and misfits[value] then
      items[i] = { "surveyor-menu.misfit", items[i], { "surveyor-misfit." .. misfits[value] } }
    end
    if value == selected then index = i end
  end
  local choice = parent.add({
    type = "drop-down", items = items, selected_index = index, tags = tag(option), tooltip = tooltip,
  })
  choice.style.minimal_width = 200
end

local function add_check(parent, option, state)
  parent.add({
    type = "checkbox", state = state or false, tags = tag(option),
    caption = { "surveyor-menu." .. option }, tooltip = { "surveyor-menu." .. option .. "-tooltip" },
  })
end

local function number(value)
  return string.format("%.1f", value)
end

-- A rough amount, such as 340k or 1.2M.
local function rough(value)
  for _, unit in ipairs({ { 1e9, "G" }, { 1e6, "M" }, { 1e3, "k" } }) do
    if value >= unit[1] then
      local count = value / unit[1]
      return string.format(count < 10 and "%.1f%s" or "%.0f%s", count, unit[2])
    end
  end
  return string.format("%.0f", value)
end

-- Shows the same rows before there is a plan, so that the menu doesn't grow later.
local function add_stats(parent, session, options)
  local stats = session.plan and session.plan.stats
  local grid = parent.add({ type = "table", column_count = 2 })
  grid.style.horizontal_spacing = 16
  local function line(name, value, tooltip)
    grid.add({ type = "label", caption = { "surveyor-stats." .. name }, tooltip = tooltip })
    grid.add({ type = "label", caption = stats and value(stats) or "-", tooltip = tooltip })
  end
  local function count(name)
    return function(from) return tostring(from[name] or 0) end
  end
  local function output(from) return { "surveyor-stats.per-second", number(from.output) } end
  -- With a pole that the planner chose, say which.
  local function poles(from)
    local name = options.pole == menu.auto_pole and session.plan.pole
    if not name then return tostring(from.poles or 0) end
    return { "surveyor-stats.poles-of-kind", from.poles, prototypes.entity[name].localised_name }
  end
  if session.plan and session.plan.style == "wells" or not session.plan and session.is_well then
    line("wells", function(from) return { "surveyor-stats.wells-in-use", from.drills, from.wells } end)
    line("pipes", count("pipes"))
    line("poles", poles)
    if #session.beacons > 0 then line("beacons", count("beacons")) end
    line("output", output)
    return
  end
  line("layout", function()
    local plan = session.plan
    if plan.made_from then return { "surveyor-stats.made-from", { "surveyor-style.auto" }, { "surveyor-style." .. plan.made_from } } end
    return { "surveyor-style." .. plan.style }
  end)
  line("drills", count("drills"))
  line("belts", count("belts"))
  line("full-belts", count("full_belts"), { "surveyor-stats.full-belts-tooltip" })
  line("poles", poles)
  if session.needs_fluid then line("pipes", count("pipes")) end
  line("output", output)
  line("belt-use", function(from) return { "surveyor-stats.percent", number(from.belt_use * 100) } end)
  -- Round down, so 100% always means every last tile.
  line("coverage", function(from)
    return { "surveyor-stats.percent", number(math.floor(from.coverage * 1000) / 10) }
  end)
end

function menu.close(player)
  local frame = find(player)
  if frame then frame.destroy() end
end

function menu.location(player)
  local frame = find(player)
  return frame and frame.location
end

local function create_frame(player, location)
  local frame = player.gui.screen.add({ type = "frame", name = NAME, direction = "vertical" })
  local title = frame.add({ type = "flow", direction = "horizontal" })
  title.drag_target = frame
  title.add({ type = "label", caption = { "surveyor-menu.title" }, style = "frame_title", ignored_by_interaction = true })
  local handle = title.add({ type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true })
  handle.style.horizontally_stretchable = true
  handle.style.height = 24
  title.add({
    type = "sprite-button", style = "frame_action_button", sprite = "surveyor-export",
    tooltip = { "surveyor-menu.export-tooltip" }, tags = { surveyor_export = "open" },
  })
  title.add({
    type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = { "surveyor-menu.cancel-tooltip" }, tags = tag("cancel"),
  })
  local panel = frame.add({ type = "frame", name = "panel", direction = "vertical", style = "inside_shallow_frame" })
  local body = panel.add({ type = "scroll-pane", name = "body", direction = "vertical", horizontal_scroll_policy = "never" })
  body.style.padding = 12
  frame.add({ type = "flow", name = "actions", direction = "horizontal", style = "dialog_buttons_horizontal_flow" })
  local scale = player.display_scale
  local place = location or { x = 20 * scale, y = START_Y * scale }
  -- The screen can be smaller than last time. Keep the title bar on it, to drag the menu by.
  local screen = player.display_resolution
  frame.location = {
    x = math.floor(math.max(0, math.min(place.x, screen.width - MIN_VISIBLE * scale))),
    y = math.floor(math.max(0, math.min(place.y, screen.height - MIN_VISIBLE * scale))),
  }
  return frame
end

local function add_separator(parent)
  local line = parent.add({ type = "line" })
  line.style.top_margin = 12
  line.style.bottom_margin = 12
end

-- Is the plan on screen the one for the options in the menu?
local function is_current(session)
  return session.plan ~= nil and not session.is_stale
end

-- What the player should know about the plan on screen, most important first, each with
-- the style for its label.
local function find_notes(session)
  local notes, stats = {}, session.plan and session.plan.stats
  local function note(style, ...) notes[#notes + 1] = { style = style, caption = { ... } } end
  if session.problem then
    note("bold_red_label", "surveyor-problem." .. (PROBLEMS[session.problem] and session.problem or "other"))
  end
  if #(session.missed_wells or {}) > 0 then
    note("bold_label", "surveyor-menu.missed-wells", #session.missed_wells)
    notes[#notes].name, notes[#notes].color = "missed-wells", HIGHLIGHT
    notes[#notes].button = { caption = { "surveyor-menu.add-wells" }, tooltip = { "surveyor-menu.add-wells-tooltip" }, tags = tag("add_wells") }
  end
  if session.needs_research then note("bold_label", "surveyor-menu.needs-research") end
  -- An old plan that can't be approved won't remove anything.
  if (is_current(session) or session.plan and session.job) and (session.old_count or 0) > 0 then
    note("bold_label", "surveyor-menu.removes", session.old_count)
    notes[#notes].name, notes[#notes].color = "removes", HIGHLIGHT
  end
  if stats and session.plan.style == "wells" and stats.drills < stats.wells then
    local without_power = stats.without_power or 0
    if without_power > 0 then note("bold_label", "surveyor-menu.wells-without-power", without_power) end
    local others = stats.wells - stats.drills - without_power
    if others > 0 then note("bold_label", "surveyor-menu.wells-left-out", others) end
  end
  if stats and (stats.short_of_beacons or 0) > 0 then
    note("bold_label", "surveyor-menu.short-of-beacons", stats.short_of_beacons)
  end
  if stats and (stats.missed_ore or 0) > 0 then
    -- Round up, so a small loss never shows as 0%.
    local share = math.ceil((1 - stats.coverage) * 1000 - 1e-6) / 10
    note("bold_label", "surveyor-menu.missed-ore", rough(stats.missed_ore), number(share))
    notes[#notes].name, notes[#notes].color = "missed", HIGHLIGHT
  end
  -- Whole drills rarely add up to exactly one belt, so a small excess is normal.
  if stats and (stats.saturated_belts or 0) > 0 and stats.potential_output > stats.output * 1.05 then
    note("bold_label", "surveyor-stats.saturated", stats.saturated_belts, number(stats.potential_output - stats.output))
  end
  if session.needs_fluid and not session.needs_research then note("label", "surveyor-menu.needs-fluid") end
  return notes
end

-- The status has the same parts and height while planning and after, so that the menu
-- stays still. The notes are about the plan on screen, which stays until the next is done.
local function add_status(parent, session)
  local status = parent.add({ type = "flow", name = "status", direction = "vertical" })
  status.style.minimal_height = 112
  status.style.minimal_width = STATUS_WIDTH
  local is_ready = is_current(session)
  local state = is_ready and "ready" or session.job and "calculating" or "no-plan"
  local label = status.add({ type = "label", name = "heading", caption = { "surveyor-menu." .. state } })
  label.style.font = "heading-1"
  if state == "calculating" then label.style.font_color = HIGHLIGHT end
  local bar = status.add({ type = "progressbar", name = "bar", value = is_ready and 1 or 0 })
  bar.style.horizontally_stretchable = true
  bar.style.top_margin = 4
  bar.style.bottom_margin = 4
  for _, note in ipairs(find_notes(session)) do
    local text = status.add({ type = "label", name = note.name, caption = note.caption, style = note.style })
    text.style.single_line = false
    text.style.maximal_width = STATUS_WIDTH
    if note.color then text.style.font_color = note.color end
    if note.button then
      status.add({ type = "button", caption = note.button.caption, tooltip = note.button.tooltip, tags = note.button.tags })
    end
  end
end

-- Moves the progress bar while a plan is being worked out.
function menu.progress(player, value)
  local frame = find(player)
  local bar = frame and frame.panel.body.status.bar
  if bar then bar.value = value end
end

-- The choices that only make sense for ore, not for wells.
local function add_ore_choices(grid, session, options)
  add_choice(grid, { "surveyor-menu.style" }, "style", menu.styles, options.style, nil, session.misfits)
  add_choice(grid, { "surveyor-menu.goal" }, "goal", menu.goals, options.goal)
  add_choice(grid, { "surveyor-menu.direction" }, "direction", menu.directions, options.direction)
end

local function add_checks(body, session, options)
  local checks = body.add({ type = "flow", direction = "vertical" })
  checks.style.top_margin = 12
  if not session.is_well then add_check(checks, "limit_to_belt", options.limit_to_belt) end
  add_check(checks, "replace", session.replace)
end

function menu.wants_beacons(session, options)
  return #session.beacons > 0 and options.beacons_each ~= "none"
end

local function add_beacon_choices(grid, session, options)
  if #session.beacons == 0 then return end
  add_choice(grid, { "surveyor-menu.beacons_each" }, "beacons_each", menu.beacons_each, options.beacons_each,
    { "surveyor-menu.beacons_each-tooltip" })
  if not menu.wants_beacons(session, options) then return end
  if #session.beacons > 1 then
    add_icons(grid, { "surveyor-menu.beacon" }, "beacon", session.beacons, options.beacon)
  end
  add_slots(grid, "module", "module", session.modules, options.modules, equipment.module_slots(options.beacon))
end

-- Redraws the whole menu from the session, opening it if needed.
function menu.show(player, session, options, location)
  local frame = find(player) or create_frame(player, location)
  local body, actions = frame.panel.body, frame.actions
  -- On a small screen the options scroll, so that Approve always stays in reach.
  body.style.maximal_height = math.max(MIN_VISIBLE, math.floor(player.display_resolution.height / player.display_scale) - START_Y - EDGES)
  body.clear()
  actions.clear()

  local grid = body.add({ type = "table", column_count = 2 })
  grid.style.vertical_spacing = 8
  add_ores(grid, session)
  local machine = session.is_well and "jack" or "drill"
  add_icons(grid, { "surveyor-menu." .. machine }, machine, session.drills, options[machine])
  add_slots(grid, machine .. "_module", "machine_module", session.machine_modules, options[machine .. "_modules"],
    equipment.module_slots(options[machine]))
  if not session.is_well then add_icons(grid, { "surveyor-menu.belt" }, "belt", session.belts, options.belt) end
  if equipment.needs_power(options[machine])
    or menu.wants_beacons(session, options) and equipment.needs_power(options.beacon) then
    add_poles(grid, session, options)
  end
  if session.is_well then
    add_beacon_choices(grid, session, options)
  else
    add_ore_choices(grid, session, options)
  end
  add_checks(body, session, options)

  add_separator(body)
  add_stats(body, session, options)
  add_separator(body)
  add_status(body, session)

  actions.add({ type = "button", style = "red_back_button", caption = { "surveyor-menu.cancel" }, tags = tag("cancel") })
  local gap = actions.add({ type = "empty-widget", style = "draggable_space" })
  gap.style.horizontally_stretchable = true
  gap.style.height = 32
  gap.drag_target = frame
  actions.add({
    type = "button", name = "approve", style = "confirm_button", caption = { "surveyor-menu.approve" },
    tooltip = { "surveyor-menu.approve-tooltip" }, tags = tag("approve"),
    enabled = is_current(session),
  })
end

return menu
