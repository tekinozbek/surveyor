local shared = require("shared")

local icon = "__surveyor__/graphics/survey-x64.png"

local selection = {
  border_color = { 0.35, 0.8, 1 },
  mode = { "any-entity" },
  cursor_box_type = "copy",
  entity_type_filters = { "resource" },
  started_sound = { filename = "__core__/sound/blueprint-select.ogg" },
  ended_sound = { filename = "__core__/sound/blueprint-create.ogg" },
}

data:extend({
  {
    type = "selection-tool",
    name = shared.tool,
    icon = icon,
    icon_size = 64,
    flags = { "only-in-cursor", "spawnable", "not-stackable" },
    hidden = true,
    subgroup = "tool",
    stack_size = 1,
    select = selection,
    alt_select = selection,
  },
  {
    type = "shortcut",
    name = shared.shortcut,
    order = "b[blueprints]-z[surveyor]",
    action = "spawn-item",
    item_to_spawn = shared.tool,
    associated_control_input = "surveyor-give-tool",
    icon = icon,
    icon_size = 64,
    small_icon = icon,
    small_icon_size = 64,
  },
  {
    type = "custom-input",
    name = "surveyor-give-tool",
    key_sequence = "ALT + S",
    consuming = "game-only",
    action = "spawn-item",
    item_to_spawn = shared.tool,
  },
  {
    -- The game's export icon is black. Title bar buttons need a white one.
    type = "sprite",
    name = "surveyor-export",
    filename = "__core__/graphics/icons/mip/export.png",
    size = 32,
    mipmap_count = 2,
    scale = 0.5,
    flags = { "gui-icon" },
    invert_colors = true,
  },
  {
    -- For the button that mines all ores at once.
    type = "sprite",
    name = shared.mix_sprite,
    layers = {
      { filename = "__base__/graphics/icons/iron-ore.png", size = 64, scale = 0.33, shift = { 0, -7 } },
      { filename = "__base__/graphics/icons/copper-ore.png", size = 64, scale = 0.33, shift = { -7, 6 } },
      { filename = "__base__/graphics/icons/coal.png", size = 64, scale = 0.33, shift = { 7, 6 } },
    },
  },
  -- One white tile, which the preview colors.
  {
    type = "sprite",
    name = shared.tile_sprite,
    filename = "__core__/graphics/white-square.png", size = 10, scale = 3.2,
  },
})
