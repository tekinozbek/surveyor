-- Tile maths shared by the planner. Knows nothing about the running game.
--
-- The planner always works in a "canonical" frame where belts flow east. Input
-- is rotated into that frame and results are rotated back, so the four output
-- directions share one code path.

local geometry = {}

-- Same values as defines.direction.
geometry.directions = { north = 0, east = 4, south = 8, west = 12 }

local EAST = geometry.directions.east

function geometry.to_canonical(flow, x, y)
  if flow == 0 then return -y - 1, x end
  if flow == 8 then return y, -x - 1 end
  if flow == 12 then return -x - 1, -y - 1 end
  return x, y
end

function geometry.from_canonical(flow, x, y)
  if flow == 0 then return y, -x - 1 end
  if flow == 8 then return -y - 1, x end
  if flow == 12 then return -x - 1, -y - 1 end
  return x, y
end

-- Centre, in world coordinates, of a square entity whose top-left tile in the
-- canonical frame is (x, y).
function geometry.world_center(flow, x, y, size)
  local ax, ay = geometry.from_canonical(flow, x, y)
  local bx, by = geometry.from_canonical(flow, x + size - 1, y + size - 1)
  return math.min(ax, bx) + size / 2, math.min(ay, by) + size / 2
end

function geometry.world_direction(flow, direction)
  return (direction + flow - EAST) % 16
end

function geometry.canonical_direction(flow, direction)
  return (direction - flow + EAST) % 16
end

-- First and last tile mined, relative to the drill's top-left tile.
function geometry.mining_span(size, radius)
  local center = size / 2
  return math.ceil(center - radius - 0.5), math.floor(center + radius - 0.5)
end

-- A rectangle of tiles with summed-area tables, so counting the ore or the
-- obstacles under any rectangle takes constant time.
function geometry.new_grid(x0, y0, x1, y1)
  return { x0 = x0, y0 = y0, x1 = x1, y1 = y1, width = x1 - x0 + 1, height = y1 - y0 + 1 }
end

function geometry.contains(grid, x, y)
  return x >= grid.x0 and x <= grid.x1 and y >= grid.y0 and y <= grid.y1
end

function geometry.key(grid, x, y)
  return (y - grid.y0) * grid.width + (x - grid.x0) + 1
end

-- `values` maps geometry.key to a number; missing keys count as zero.
function geometry.sum_table(grid, values)
  local sums, stride = {}, grid.width + 1
  for i = 1, stride do sums[i] = 0 end
  for row = 1, grid.height do
    local running = 0
    sums[row * stride + 1] = 0
    for column = 1, grid.width do
      running = running + (values[(row - 1) * grid.width + column] or 0)
      sums[row * stride + column + 1] = sums[(row - 1) * stride + column + 1] + running
    end
  end
  return sums
end

function geometry.sum(grid, sums, left, top, right, bottom)
  left, top = math.max(left, grid.x0) - grid.x0, math.max(top, grid.y0) - grid.y0
  right, bottom = math.min(right, grid.x1) - grid.x0 + 1, math.min(bottom, grid.y1) - grid.y0 + 1
  if left >= right or top >= bottom then return 0 end
  local stride = grid.width + 1
  return sums[bottom * stride + right + 1] - sums[top * stride + right + 1]
    - sums[bottom * stride + left + 1] + sums[top * stride + left + 1]
end

return geometry
