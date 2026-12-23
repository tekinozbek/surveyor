-- Shows the selected patch as text to copy, so that a layout can be looked into outside the
-- game. Opened from the menu's title bar or with the /surveyor-export command.

local session = require("scripts.session")

local export = {}

local NAME = "surveyor-export"

function export.close(player)
  local frame = player.gui.screen[NAME]
  if frame then frame.destroy() end
end

local function open(player)
  export.close(player)
  local text = session.export(player)
  if not text then
    player.print({ "surveyor-message.nothing-to-export" })
    return
  end
  local frame = player.gui.screen.add({
    type = "frame", name = NAME, direction = "vertical", caption = { "surveyor-menu.export" },
  })
  frame.add({ type = "label", caption = { "surveyor-menu.export-hint" } })
  local box = frame.add({ type = "text-box", text = text })
  box.read_only, box.word_wrap = true, true
  box.style.width, box.style.height = 500, 200
  frame.add({ type = "button", caption = { "surveyor-menu.close" }, tags = { surveyor_export = "close" } })
  frame.force_auto_center()
  box.focus()
  box.select_all()
end

local function run(command)
  local player = command.player_index and game.get_player(command.player_index)
  if player then open(player) end
end

function export.register()
  commands.add_command(NAME, { "surveyor-message.export-help" }, run)
end

-- Handles a click. Returns true if it was on the export button or in its window.
function export.on_click(event)
  local element = event.element
  local action = element and element.valid and element.tags.surveyor_export
  if not action then return false end
  local player = game.get_player(event.player_index)
  if action == "open" then open(player) else export.close(player) end
  return true
end

return export
