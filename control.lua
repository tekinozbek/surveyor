local shared = require("shared")
local session = require("scripts.session")
local export = require("scripts.export")

export.register()

script.on_init(session.init)

script.on_configuration_changed(function()
  session.init()
  -- Equipment may have changed or gone, so open plans can't be trusted.
  session.close_all()
end)

local function on_selected(event)
  if event.item ~= shared.tool then return end
  session.start(game.get_player(event.player_index), event.surface, event.area)
end

script.on_event(defines.events.on_player_selected_area, on_selected)
script.on_event(defines.events.on_player_alt_selected_area, on_selected)

script.on_event(defines.events.on_gui_click, function(event)
  if not export.on_click(event) then session.on_gui(event) end
end)
script.on_event(defines.events.on_gui_elem_changed, session.on_gui)
script.on_event(defines.events.on_gui_selection_state_changed, session.on_gui)
script.on_event(defines.events.on_gui_checked_state_changed, session.on_gui)

script.on_event(defines.events.on_tick, session.tick)

local function close_for_player(event) session.close(event.player_index) end
script.on_event(defines.events.on_player_left_game, close_for_player)
script.on_event(defines.events.on_player_changed_force, close_for_player)
script.on_event(defines.events.on_player_removed, function(event) session.forget(event.player_index) end)

local function close_on_surface(event) session.close_on_surface(event.surface_index) end
script.on_event(defines.events.on_pre_surface_deleted, close_on_surface)
script.on_event(defines.events.on_pre_surface_cleared, close_on_surface)
