-- Makes a still picture of every drill, belt, pipe, beacon and pole, for drawing the preview.
-- Anything with graphics this can't read gets no picture, and the preview shows
-- its icon instead.

local shared = require("shared")

local DIRECTIONS = { "north", "east", "south", "west" }

local function xy(vector)
  if not vector then return 0, 0 end
  return vector[1] or vector.x or 0, vector[2] or vector.y or 0
end

-- Adds the first frame of `source`, and of all its layers, to `into`.
-- `skip` is how many frames come before the wanted one in each picture file.
local function add_frame(into, source, skip, offset)
  if type(source) ~= "table" then return end
  if source.layers then
    for _, layer in ipairs(source.layers) do add_frame(into, layer, skip, offset) end
    return
  end
  if source.draw_as_shadow or source.draw_as_light or source.draw_as_glow then return end

  local width, height = source.width, source.height
  if source.size then
    if type(source.size) == "table" then width, height = source.size[1], source.size[2]
    else width, height = source.size, source.size end
  end
  local x, y = source.x or 0, source.y or 0
  if source.position then x, y = xy(source.position) end
  local filename = source.filename
  if not filename and skip == 0 then
    if source.filenames then
      filename = source.filenames[1]
    elseif source.stripes and source.stripes[1] then
      filename, x, y = source.stripes[1].filename, source.stripes[1].x or 0, source.stripes[1].y or 0
    end
  end
  if not (filename and width and height) then return end

  if skip > 0 then
    local per_line = source.line_length
    if not per_line or per_line == 0 then per_line = source.frame_count or 1 end
    x, y = x + skip % per_line * width, y + math.floor(skip / per_line) * height
  end
  local shift_x, shift_y = xy(source.shift)
  local offset_x, offset_y = xy(offset)
  into[#into + 1] = {
    filename = filename, priority = "low", width = width, height = height, x = x, y = y,
    shift = { shift_x + offset_x, shift_y + offset_y }, scale = source.scale, tint = source.tint,
  }
end

local function add_sprite(name, layers)
  if #layers > 0 then data:extend({ { type = "sprite", name = name, layers = layers } }) end
end

-- Graphics can hold one picture per direction, or one for all of them.
local function facing(graphics, direction)
  return graphics and (graphics[direction] or graphics.north or graphics)
end

local function add_drill(name, graphics, part_name)
  for _, direction in ipairs(DIRECTIONS) do
    local layers = {}
    -- Some machines, such as the big drill and the pumpjack, keep most of their body in
    -- these. A negative order is drawn under the rest.
    local function add_parts(is_under)
      for _, part in ipairs(graphics.working_visualisations or {}) do
        if part.always_draw and not part.apply_tint and ((part.secondary_draw_order or 0) < 0) == is_under then
          add_frame(layers, part[direction .. "_animation"] or part.animation, 0, part[direction .. "_position"])
        end
      end
    end
    add_parts(true)
    add_frame(layers, facing(graphics.animation, direction), 0)
    add_parts(false)
    add_sprite(shared.preview_sprite(name, direction, part_name), layers)
  end
end

for name, drill in pairs(data.raw["mining-drill"] or {}) do
  add_drill(name, drill.graphics_set or {})
  if drill.graphics_set_flipped then add_drill(name, drill.graphics_set_flipped, "mirrored") end
end

-- By the sides that connect: 1, 2, 4 and 8 for north, east, south and west.
local PIPE_PICTURES = {
  [0] = "straight_vertical_single", "ending_up", "ending_right", "corner_up_right", "ending_down",
  "straight_vertical", "corner_down_right", "t_right", "ending_left", "corner_up_left", "straight_horizontal",
  "t_up", "corner_down_left", "t_left", "t_down", "cross",
}

for name, pipe in pairs(data.raw["pipe"] or {}) do
  for sides = 0, 15 do
    local layers = {}
    add_frame(layers, (pipe.pictures or {})[PIPE_PICTURES[sides]], 0)
    add_sprite(shared.preview_sprite(name, "north", "sides-" .. sides), layers)
  end
end

for name, tunnel in pairs(data.raw["pipe-to-ground"] or {}) do
  for _, direction in ipairs(DIRECTIONS) do
    local layers = {}
    add_frame(layers, facing(tunnel.pictures, direction), 0)
    add_sprite(shared.preview_sprite(name, direction), layers)
  end
end

local BELT_ROWS = { north = 3, east = 1, south = 4, west = 2 }
local TURN_ROWS = {
  east_to_north = 5, north_to_east = 6, west_to_north = 7, north_to_west = 8,
  south_to_east = 9, east_to_south = 10, south_to_west = 11, west_to_south = 12,
}

for name, belt in pairs(data.raw["transport-belt"] or {}) do
  local set = belt.belt_animation_set
  local animation = set and set.animation_set
  local function add_row(direction, part, row)
    local layers = {}
    for _, layer in ipairs(animation.layers or { animation }) do
      add_frame(layers, layer, (row - 1) * (layer.frame_count or 1))
    end
    add_sprite(shared.preview_sprite(name, direction, part), layers)
  end
  if animation then
    for _, direction in ipairs(DIRECTIONS) do
      add_row(direction, nil, set[direction .. "_index"] or BELT_ROWS[direction])
      for _, from in ipairs(DIRECTIONS) do
        local turn = from .. "_to_" .. direction
        if TURN_ROWS[turn] then add_row(direction, "from-" .. from, set[turn .. "_index"] or TURN_ROWS[turn]) end
      end
    end
  end
end

-- The pictures of an exit are named after the way its closed side faces, which is the opposite
-- of the way its belt runs.
for name, underground in pairs(data.raw["underground-belt"] or {}) do
  local structure = underground.structure or {}
  for part, graphics in pairs({ ["in"] = structure.direction_in, out = structure.direction_out }) do
    for i, direction in ipairs(DIRECTIONS) do
      local layers = {}
      local sheets = graphics.sheets or (graphics.sheet and { graphics.sheet })
      if sheets then
        -- A sheet holds the four directions side by side.
        local column = (part == "out" and i + 1 or i - 1) % 4
        for _, sheet in ipairs(sheets) do
          local first = #layers + 1
          add_frame(layers, sheet, 0)
          for index = first, #layers do
            layers[index].x = layers[index].x + column * layers[index].width
          end
        end
      else
        add_frame(layers, facing(graphics, DIRECTIONS[(part == "out" and i + 1 or i - 1) % 4 + 1]), 0)
      end
      add_sprite(shared.preview_sprite(name, direction, part), layers)
    end
  end
end

for name, beacon in pairs(data.raw["beacon"] or {}) do
  local layers, graphics = {}, beacon.graphics_set or {}
  for _, part in ipairs(graphics.animation_list or {}) do
    if part.always_draw and not part.apply_tint then add_frame(layers, part.animation, 0) end
  end
  if #layers == 0 then
    add_frame(layers, beacon.base_picture, 0)
    add_frame(layers, beacon.animation, 0)
  end
  add_sprite(shared.preview_sprite(name, "north"), layers)
end

for name, pole in pairs(data.raw["electric-pole"] or {}) do
  local layers = {}
  add_frame(layers, pole.pictures, 0)
  add_sprite(shared.preview_sprite(name, "north"), layers)
end
