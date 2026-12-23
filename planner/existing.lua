-- What new belts and pipes must stay away from, so that they don't connect to the ones that
-- are already there.
--
-- list = {
--   openings = { { x, y, direction }, ... }   tiles where a pipe would connect to something
--                                             there, and the way from the tile to that
--   belts    = { { x, y }, ... }              tiles with a belt, splitter or the like
--   drops    = { { x, y }, ... }              tiles that something there puts items on
--   tunnels  = { { x, y, direction, distance, is_pipe }, ... }   ends of underground belts and
--              pipes, with the way they go underground, and how far apart two can be
-- }

local geometry = require("planner.geometry")

local existing = {}

local STEPS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }

-- Marks where an underground belt or pipe can reach another end, up to the next one there is.
local function mark_line(grid, zone, tunnel, is_end)
  local step = STEPS[tunnel.direction]
  local lines = tunnel.direction % 8 == 4 and zone.level or zone.upright
  for distance = 0, tunnel.distance do
    local x, y = tunnel.x + step[1] * distance, tunnel.y + step[2] * distance
    if geometry.contains(grid, x, y) then lines[geometry.key(grid, x, y)] = true end
    if distance > 0 and is_end[x .. "," .. y .. "," .. tunnel.direction % 8] then return end
  end
end

-- Returns sets of geometry.key, for a frame where belts flow east:
--   openings: the ways from each tile to what a pipe there would connect to, as a set
--   belts: tiles with a belt. no_belts: tiles where no belt may lie, though it can pass below
--   belt_lines, pipe_lines: tiles that no underground belt or pipe may use or pass, along
--   `level` lines and along `upright` ones
function existing.read(list, grid, flow)
  local result = {
    openings = {}, belts = {}, no_belts = {},
    belt_lines = { level = {}, upright = {} }, pipe_lines = { level = {}, upright = {} },
  }
  if not list then return result end
  local function key_of(tile)
    local x, y = geometry.to_canonical(flow, tile.x, tile.y)
    return geometry.contains(grid, x, y) and geometry.key(grid, x, y) or nil, x, y
  end
  for _, opening in ipairs(list.openings or {}) do
    local key = key_of(opening)
    if key then
      result.openings[key] = result.openings[key] or {}
      result.openings[key][geometry.canonical_direction(flow, opening.direction)] = true
    end
  end
  for _, tile in ipairs(list.belts or {}) do
    local key = key_of(tile)
    if key then result.belts[key] = true end
  end
  for _, tile in ipairs(list.drops or {}) do
    local key = key_of(tile)
    if key then result.no_belts[key] = true end
  end
  local ends = { { tunnels = {}, is_end = {} }, { tunnels = {}, is_end = {} } }
  for _, tunnel in ipairs(list.tunnels or {}) do
    local _, x, y = key_of(tunnel)
    local direction = geometry.canonical_direction(flow, tunnel.direction)
    local kind = ends[tunnel.is_pipe and 2 or 1]
    kind.tunnels[#kind.tunnels + 1] = { x = x, y = y, direction = direction, distance = tunnel.distance }
    kind.is_end[x .. "," .. y .. "," .. direction % 8] = true
  end
  for i, zone in ipairs({ result.belt_lines, result.pipe_lines }) do
    for _, tunnel in ipairs(ends[i].tunnels) do mark_line(grid, zone, tunnel, ends[i].is_end) end
  end
  return result
end

-- Would any of a machine's ports connect to something that is there? ports: from pipes.ports_of.
function existing.touches(found, grid, ports)
  for _, port in ipairs(ports) do
    local step = STEPS[(port.dir - 1) * 4]
    -- The tile of the machine that the port is on, and the way out of it.
    local x, y = port.x - step[1], port.y - step[2]
    local ways = geometry.contains(grid, x, y) and found.openings[geometry.key(grid, x, y)]
    if ways and ways[(port.dir - 1) * 4] then return true end
  end
  return false
end

return existing
