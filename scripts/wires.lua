-- Makes sure that the poles of an outpost end up in one electric network.
--
-- The game wires up new poles by itself, but it stops at 5 wires for each pole. Where many
-- poles that reach far stand close together, that can leave them in separate groups.

local wires = {}

local function connector_of(pole)
  return pole.get_wire_connector(defines.wire_connector_id.pole_copper, true)
end

-- Numbers the group of each pole. Poles are in one group if wires join them, also by way of
-- poles that were there before.
local function find_groups(connectors)
  local group_of, count = {}, 0
  for _, first in ipairs(connectors) do
    if not group_of[first.owner.unit_number] then
      count = count + 1
      group_of[first.owner.unit_number] = count
      local queue, head = { first }, 1
      while queue[head] do
        for _, wire in ipairs(queue[head].connections) do
          local id = wire.target.owner.unit_number
          if not group_of[id] then
            group_of[id] = count
            queue[#queue + 1] = wire.target
          end
        end
        head = head + 1
      end
    end
  end
  return group_of, count
end

-- poles: the new poles, or ghosts of them.
function wires.join(poles)
  local connectors = {}
  for i, pole in ipairs(poles) do connectors[i] = connector_of(pole) end
  local group_of, count = find_groups(connectors)
  if count < 2 then return end

  local pairs_apart = {}
  for i, a in ipairs(connectors) do
    for j = i + 1, #connectors do
      local b = connectors[j]
      if group_of[a.owner.unit_number] ~= group_of[b.owner.unit_number] and a.can_wire_reach(b) then
        local dx, dy = poles[i].position.x - poles[j].position.x, poles[i].position.y - poles[j].position.y
        pairs_apart[#pairs_apart + 1] = { i = i, j = j, distance = dx * dx + dy * dy }
      end
    end
  end
  table.sort(pairs_apart, function(a, b)
    if a.distance ~= b.distance then return a.distance < b.distance end
    if a.i ~= b.i then return a.i < b.i end
    return a.j < b.j
  end)

  -- Join the closest poles of different groups until there is one group.
  local joined_to = {}
  local function root(group)
    while joined_to[group] do group = joined_to[group] end
    return group
  end
  for _, pair in ipairs(pairs_apart) do
    local a, b = connectors[pair.i], connectors[pair.j]
    local from, to = root(group_of[a.owner.unit_number]), root(group_of[b.owner.unit_number])
    if from ~= to and a.connect_to(b) then joined_to[from] = to end
  end
end

return wires
