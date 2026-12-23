-- Finds the ore that no drill of a plan reaches, to show it in the preview.

local geometry = require("planner.geometry")

local missed = {}

local WIDTH = 4194304 -- the map is at most 2,000,000 tiles wide

-- resources: as in a request. ores: the names of the ores to mine. drill: { size, radius }.
-- Returns areas that cover the missed tiles and nothing else, as { x, y, width, height }.
-- There are far fewer of those than tiles, so they are quicker to draw.
function missed.find(resources, ores, drill, plan)
  local is_mined, open, left = {}, {}, {}
  for _, name in ipairs(ores) do is_mined[name] = true end
  for _, ore in ipairs(resources) do
    if is_mined[ore.name] then open[ore.x * WIDTH + ore.y] = true end
  end
  local first, last = geometry.mining_span(drill.size, drill.radius)
  for _, entity in ipairs(plan.entities) do
    if entity.kind == "drill" then
      local left_x, top = math.floor(entity.x - drill.size / 2 + 0.5), math.floor(entity.y - drill.size / 2 + 0.5)
      for x = left_x + first, left_x + last do
        for y = top + first, top + last do open[x * WIDTH + y] = nil end
      end
    end
  end

  for _, ore in ipairs(resources) do
    if open[ore.x * WIDTH + ore.y] then
      open[ore.x * WIDTH + ore.y] = nil
      left[#left + 1] = ore
    end
  end
  table.sort(left, function(a, b)
    if a.y ~= b.y then return a.y < b.y end
    return a.x < b.x
  end)
  -- Join tiles next to each other, and then rows of them that are just as wide.
  local rows, areas, above = {}, {}, {}
  for _, tile in ipairs(left) do
    local row = rows[#rows]
    if row and row.y == tile.y and row.x + row.width == tile.x then
      row.width = row.width + 1
    else
      rows[#rows + 1] = { x = tile.x, y = tile.y, width = 1, height = 1 }
    end
  end
  for _, row in ipairs(rows) do
    local id = row.x .. "," .. row.width
    local area = above[id]
    if area and area.y + area.height == row.y then
      area.height = area.height + 1
    else
      above[id], areas[#areas + 1] = row, row
    end
  end
  return areas
end

return missed
