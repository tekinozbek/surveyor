-- Names used by both the data stage and the running game.

local shared = {}

shared.tool = "surveyor-tool"
shared.shortcut = "surveyor-shortcut"
shared.mix_sprite = "surveyor-mix"
shared.tile_sprite = "surveyor-tile"

shared.direction_names = { [0] = "north", [4] = "east", [8] = "south", [12] = "west" }

-- `part` is "in" or "out" for underground belts, "from-<direction>" for a belt that
-- turns, "sides-<number>" for a pipe, "mirrored" for a machine that is, and nil for
-- everything else. The number adds up 1, 2, 4 and 8 for the sides that connect: north,
-- east, south and west.
function shared.preview_sprite(entity_name, direction_name, part)
  return "surveyor-preview-" .. entity_name .. "-" .. (part and part .. "-" or "") .. direction_name
end

return shared
