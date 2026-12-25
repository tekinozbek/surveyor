-- Draws a plan as pictures only its player can see. It never places ghosts,
-- because robots would start building them.

local shared = require("shared")

local preview = {}

local TINT = { r = 0.5, g = 0.65, b = 0.75, a = 0.7 }
local ICON_TILES = 1 -- how wide an entity icon is drawn at scale 1

local MARK_SCALE = 0.5
local MISSED_COLOR, MISSED_RADIUS = { 1, 0.8, 0.3 }, 1.8
-- Red, over the ore and under everything that gets built. The colors already count the alpha.
local MISSED_ORE_TINT = { r = 0.45, g = 0.03, b = 0.03, a = 0.45 }
local MISSED_ORE_LAYER = "building-smoke" -- the one right above "resource"

local ORDER = {
  pipe = 1, belt = 1, ["pipe-tunnel"] = 2, ["tunnel-in"] = 2, ["tunnel-out"] = 2, drill = 3, beacon = 3, pole = 4,
}
local LAYERS = {
  pipe = "object", ["pipe-tunnel"] = "object",
  belt = "transport-belt", ["tunnel-in"] = "object", ["tunnel-out"] = "object",
  drill = "object", beacon = "object", pole = "higher-object-above",
}
local PARTS = { ["tunnel-in"] = "in", ["tunnel-out"] = "out" }

local function draw_entity(entity, surface, player)
  local direction = shared.direction_names[entity.direction or 0]
  local part = PARTS[entity.kind] or entity.from and "from-" .. shared.direction_names[entity.from]
    or entity.sides and "sides-" .. entity.sides or entity.mirror and "mirrored" or nil
  local sprite, scale = shared.preview_sprite(entity.name, direction, part), 1
  if entity.mirror and not helpers.is_valid_sprite_path(sprite) then
    sprite = shared.preview_sprite(entity.name, direction) -- it looks the same as one that isn't
  end
  if not helpers.is_valid_sprite_path(sprite) then
    sprite, scale = "entity/" .. entity.name, entity.size / ICON_TILES
  end
  return rendering.draw_sprite({
    sprite = sprite, x_scale = scale, y_scale = scale, tint = TINT, render_layer = LAYERS[entity.kind],
    target = { entity.x, entity.y }, surface = surface, players = { player },
  })
end

local function draw_mark(entity, surface, player)
  local position = entity.position
  return rendering.draw_sprite({
    sprite = "utility/deconstruction_mark", x_scale = MARK_SCALE, y_scale = MARK_SCALE,
    render_layer = "entity-info-icon-above", target = { position.x, position.y }, surface = surface, players = { player },
  })
end

-- A circle around a well that the player may have missed.
local function draw_missed(well, surface, player)
  return rendering.draw_circle({
    color = MISSED_COLOR, radius = MISSED_RADIUS, width = 4, filled = false,
    target = { well.x, well.y }, surface = surface, players = { player },
  })
end

-- A red shade over ore that no drill reaches.
local function draw_missed_ore(area, surface, player)
  return rendering.draw_sprite({
    sprite = shared.tile_sprite, x_scale = area.width, y_scale = area.height, tint = MISSED_ORE_TINT,
    render_layer = MISSED_ORE_LAYER, target = { area.x + area.width / 2, area.y + area.height / 2 },
    surface = surface, players = { player },
  })
end

function preview.clear(objects)
  for _, object in ipairs(objects or {}) do
    if object.valid then object.destroy() end
  end
end

-- old: buildings that will be taken down, which get a mark. missed: wells nearby that aren't in
-- the plan, which get a circle. missed_ore: areas of ore that no drill reaches, which get a red
-- shade. Returns the drawn objects, or nil if anything went wrong. In that case nothing new is
-- left on screen.
function preview.draw(plan, surface, player, old, missed, missed_ore)
  local entities = {}
  for i, entity in ipairs(plan.entities) do entities[i] = entity end
  table.sort(entities, function(a, b)
    if ORDER[a.kind] ~= ORDER[b.kind] then return ORDER[a.kind] < ORDER[b.kind] end
    if a.y ~= b.y then return a.y < b.y end
    return a.x < b.x
  end)
  local objects = {}
  local ok, problem = pcall(function()
    for _, entity in ipairs(entities) do objects[#objects + 1] = draw_entity(entity, surface, player) end
    for _, entity in ipairs(old or {}) do objects[#objects + 1] = draw_mark(entity, surface, player) end
    for _, area in ipairs(missed_ore or {}) do objects[#objects + 1] = draw_missed_ore(area, surface, player) end
    for _, well in ipairs(missed or {}) do objects[#objects + 1] = draw_missed(well, surface, player) end
  end)
  if ok then return objects end
  log("Could not draw the preview: " .. tostring(problem))
  preview.clear(objects)
end

return preview
