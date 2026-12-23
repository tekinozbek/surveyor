-- Joins drills or pumpjacks into one network of pipes. Every network carries a single
-- fluid, so it never matters which pipes touch.
--
-- A group is anything already joined: { ports = { { x, y, dir }, ... }, size, single }.
-- (x, y) is the tile outside the machine where a pipe would connect, and `dir` points
-- from the machine to that tile. A `single` group is one machine that can be turned to
-- use any one of its ports, but only one.
--
-- Call start once, then step until it returns true. The work in between is plain data.

local geometry = require("planner.geometry")

local pipes = {}

-- Directions 1 to 4 are north, east, south and west, going clockwise.
local STEP_X, STEP_Y = { 0, 1, 0, -1 }, { -1, 0, 1, 0 }

pipes.step_x, pipes.step_y = STEP_X, STEP_Y

-- A way costs as many pieces as it takes. Going underground takes two.
local PIPE_COST, PAIR_COST = 1, 2

local function opposite(dir) return (dir + 1) % 4 + 1 end
pipes.opposite = opposite

local function root(work, group)
  while work.joined[group] do group = work.joined[group] end
  return group
end

local function join(work, a, b)
  a, b = root(work, a), root(work, b)
  if a == b then return a end
  -- Move the smaller list into the longer one.
  if #work.members[a] < #work.members[b] then a, b = b, a end
  work.joined[b] = a
  for _, group in ipairs(work.members[b]) do table.insert(work.members[a], group) end
  for _, key in ipairs(work.laid[b]) do table.insert(work.laid[a], key) end
  work.members[b], work.laid[b] = {}, {}
  return a
end

-- Puts down two underground pipes that connect to each other.
local function add_pair(work, group, from, to)
  local grid, kind = work.grid, to.dir
  table.insert(work.tunnels, { x = from.x, y = from.y, dir = from.dir, group = group })
  table.insert(work.tunnels, { x = to.x, y = to.y, dir = to.dir, group = group })
  work.taken[geometry.key(grid, from.x, from.y)], work.taken[geometry.key(grid, to.x, to.y)] = true, true
  local under, x, y = work.under[kind % 2 + 1], from.x, from.y
  while x ~= to.x or y ~= to.y do
    under[geometry.key(grid, x, y)] = true
    x, y = x + STEP_X[kind], y + STEP_Y[kind]
  end
  under[geometry.key(grid, x, y)] = true
end

-- taken: set of geometry.key where nothing can be placed. max_distance: how far apart
-- two underground pipes can be, or nil if there are none.
-- lines: `level` and `upright`, sets of geometry.key that no underground pipe along such a
-- line may use or pass, because it would connect to one that is there.
-- Small groups are joined to their nearest neighbour first, which looks at fewer tiles.
function pipes.start(grid, groups, taken, max_distance, lines)
  local work = {
    grid = grid, groups = groups, taken = {}, max_distance = max_distance, lines = { lines.level, lines.upright },
    joined = {}, members = {}, laid = {}, pipe = {}, ports = {}, tunnels = {}, used = {},
    under = { {}, {} }, cut_off = {}, looked = 0,
  }
  for key in pairs(taken) do work.taken[key] = true end
  for i, group in ipairs(groups) do
    work.members[i], work.laid[i] = { i }, {}
    for p, port in ipairs(group.ports) do
      if geometry.contains(grid, port.x, port.y) then
        local key = geometry.key(grid, port.x, port.y)
        if not work.taken[key] then
          work.ports[key] = work.ports[key] or {}
          table.insert(work.ports[key], { group = i, port = p, dir = port.dir })
        end
      end
    end
  end
  return work
end

-- Starts again from a network that has lost some of its pieces.
--
-- work: anything this file made for the same machines. parts: the groups that are still
-- joined, { groups = { index, ... }, pipes, tunnels }, with every group in exactly one of
-- them. A part without groups is a pipe that the network should go through. used: the
-- port each `single` group in use has. taken: like for pipes.start, and not changed.
-- first: the group to grow the network from, if it should not start with the smallest.
function pipes.resume(work, parts, used, taken, first)
  local again = {
    grid = work.grid, groups = work.groups, taken = {}, closed = taken, max_distance = work.max_distance,
    lines = work.lines, first = first, joined = {}, members = {}, laid = {}, pipe = {}, ports = work.ports, tunnels = {}, used = {},
    under = { {}, {} }, cut_off = {}, looked = 0,
  }
  local count = #work.groups
  for group, port in pairs(used) do again.used[group] = port end
  for _, part in ipairs(parts) do
    local own = part.groups[1]
    if not own then
      count = count + 1
      own = count
      again.extra = own
    end
    again.members[own], again.laid[own] = {}, {}
    for i, group in ipairs(part.groups) do
      again.members[own][i] = group
      if group ~= own then
        again.joined[group], again.members[group], again.laid[group] = own, {}, {}
      end
    end
    for _, pipe in ipairs(part.pipes) do
      local key = geometry.key(work.grid, pipe.x, pipe.y)
      again.pipe[key], again.taken[key] = own, true
      table.insert(again.laid[own], key)
    end
    for i = 1, #part.tunnels, 2 do add_pair(again, own, part.tunnels[i], part.tunnels[i + 1]) end
  end
  return again
end

-- May the pipe network still connect at this port?
local function is_open(work, group, port)
  return not work.groups[group].single or work.used[group] == nil or work.used[group] == port
end

-- The group to look for a neighbour for, or nil if everything is joined or cut off.
local function next_group(work)
  if work.first then
    local own, others = root(work, work.first), 0
    for i = 1, work.extra or #work.groups do
      if root(work, i) ~= own and not work.cut_off[root(work, i)] then others = others + 1 end
    end
    return others > 0 and not work.cut_off[own] and own or nil
  end
  local best, others = nil, 0
  for i = 1, work.extra or #work.groups do
    if not work.joined[i] and not work.cut_off[i] then
      others = others + 1
      if not best or #work.members[i] < #work.members[best] then best = i end
    end
  end
  return others > 1 and best or nil
end

-- Can more groups still be joined once `from` is joined to `target` by this way? Not if
-- both are turned machines and the way is only underground pipes, which leaves no pipe
-- to connect to. That is fine for the last two.
local function stays_open(work, from, target, state, before)
  local other = root(work, target.group)
  for _, group in ipairs({ from, other }) do
    if #work.laid[group] > 0 then return true end
    for _, member in ipairs(work.members[group]) do
      if not work.groups[member].single then return true end
    end
  end
  while type(state) == "number" do
    if state % 5 == 0 then return true end
    state = before[state]
  end
  for i = 1, work.extra or #work.groups do
    local own = root(work, i)
    if own ~= from and own ~= other and not work.cut_off[own] then return false end
  end
  return true
end

-- How many states of a search to look at in one step.
local STEP_SIZE = 500

-- Goes on looking for the cheapest way from a group to any other one. A state is a tile and what is on
-- it: 0 for a pipe, or 1 to 4 for an underground pipe that comes up facing that way.
-- Returns true once done. Then found.target is what the way ends at, or nil if there is
-- none, and found.state is the state it ends in, or nil if no pipe is needed.
local function search(work, found)
  local grid, taken, closed, ports = work.grid, work.taken, work.closed or {}, work.ports
  local width, from = grid.width, found.from
  local costs, before, buckets = found.costs, found.before, found.buckets

  -- This runs for thousands of tiles, so it works with keys: a state is five times the
  -- key of its tile, and what is on it.
  local key_step = { -width, 1, width, -1 }
  local max_distance, last = work.max_distance or 0, found.last

  local function reach(state, cost, previous)
    local known = costs[state]
    if known and known <= cost then return end
    costs[state], before[state] = cost, previous
    local bucket = buckets[cost]
    if not bucket then
      bucket = {}
      buckets[cost] = bucket
      if cost > last then last = cost end
    end
    bucket[#bucket + 1] = state
  end

  -- Goes on to tile (x, y), moving in direction dir.
  local function go(x, y, dir, cost, previous)
    if not geometry.contains(grid, x, y) then return end
    local first = geometry.key(grid, x, y)
    if taken[first] or closed[first] then return end
    -- Is there already something on this tile, a few steps back on the same way?
    local state = previous
    for _ = 1, 4 do
      if type(state) ~= "number" then break end
      if state >= first * 5 and state < first * 5 + 5 then return end
      state = before[state]
    end
    reach(first * 5, cost + PIPE_COST, previous)
    local under, lines = work.under[dir % 2 + 1], work.lines[dir % 2 + 1]
    if under[first] or lines[first] then return end
    local room = dir == 1 and y - grid.y0 or dir == 2 and grid.x1 - x or dir == 3 and grid.y1 - y or x - grid.x0
    local step = key_step[dir]
    for distance = 1, math.min(max_distance, room) do
      local key = first + step * distance
      -- Another underground pipe along the same line would connect instead.
      if under[key] or lines[key] then return end
      if distance > 1 and not taken[key] and not closed[key] then reach(key * 5 + dir, cost + PAIR_COST, previous) end
    end
  end

  -- What a pipe or underground pipe on this tile would connect to.
  local function target_at(x, y, key, kind)
    for _, port in ipairs(ports[key] or {}) do
      if (kind == 0 or port.dir == opposite(kind)) and root(work, port.group) ~= from
        and is_open(work, port.group, port.port) then return { group = port.group, port = port.port } end
    end
    for dir = 1, 4 do
      if kind == 0 or kind == dir then
        local other = work.pipe[key + key_step[dir]]
        -- The next key at the edge of the grid is on another row.
        if other and root(work, other) ~= from and geometry.contains(grid, x + STEP_X[dir], y + STEP_Y[dir]) then
          return { group = other }
        end
      end
    end
  end

  if not found.cost then
    found.cost, found.next = 0, 1
    for _, key in ipairs(work.laid[from]) do
      reach(key * 5, 0, nil)
    end
    for _, member in ipairs(work.members[from]) do
      for p, port in ipairs(work.groups[member].ports) do
        if is_open(work, member, p) and geometry.contains(grid, port.x, port.y) then
          local other = work.pipe[geometry.key(grid, port.x, port.y)]
          if other and root(work, other) ~= from then
            found.target, found.from_group, found.from_port = { group = other }, member, p
            return true
          end
          go(port.x, port.y, port.dir, 0, { group = member, port = p })
        end
      end
    end
  end

  local left = STEP_SIZE
  while found.cost <= last do
    local cost, bucket = found.cost, buckets[found.cost] or {}
    while bucket[found.next] do
      if left == 0 then
        found.last = last
        return false
      end
      left = left - 1
      work.looked = work.looked + 1
      local state = bucket[found.next]
      found.next = found.next + 1
      if costs[state] == cost then
        local kind, key = state % 5, math.floor(state / 5)
        local x, y = (key - 1) % width + grid.x0, math.floor((key - 1) / width) + grid.y0
        local target = target_at(x, y, key, kind)
        if target and stays_open(work, from, target, state, before) then
          found.state, found.target = state, target
          return true
        end
        for dir = 1, 4 do
          if kind == 0 or kind == dir then go(x + STEP_X[dir], y + STEP_Y[dir], dir, cost, state) end
        end
      end
    end
    found.cost, found.next = cost + 1, 1
  end
  return true
end

local function use(work, group, port)
  if port and work.groups[group].single then work.used[group] = port end
end

-- Lays the pipes for the states that lead to `state`.
local function lay(work, group, state, before)
  local grid, width = work.grid, work.grid.width
  while state do
    local kind, key, previous = state % 5, math.floor(state / 5), before[state]
    if not work.pipe[key] then
      work.taken[key] = true
      if kind == 0 then
        work.pipe[key] = group
        table.insert(work.laid[group], key)
      else
        -- The other end is on the tile after the previous one.
        local px, py
        if type(previous) == "table" then
          local port = work.groups[previous.group].ports[previous.port]
          px, py = port.x, port.y
        else
          local before_key, before_kind = math.floor(previous / 5), previous % 5
          assert(before_kind == 0 or before_kind == kind)
          px = (before_key - 1) % width + grid.x0 + STEP_X[kind]
          py = math.floor((before_key - 1) / width) + grid.y0 + STEP_Y[kind]
        end
        local x, y = (key - 1) % width + grid.x0, math.floor((key - 1) / width) + grid.y0
        add_pair(work, group, { x = px, y = py, dir = opposite(kind) }, { x = x, y = y, dir = kind })
      end
    end
    if type(previous) == "table" then
      use(work, previous.group, previous.port)
      return
    end
    state = previous
  end
end

-- Does one piece of work: some of the search for a group's nearest neighbour, and joining
-- the two once it is found. Returns true once all is done.
function pipes.step(work)
  local found = work.found
  if not found then
    local from = next_group(work)
    if not from then return true end
    found = { from = from, costs = {}, before = {}, buckets = {}, last = 0 }
    work.found = found
  end
  if not search(work, found) then return false end
  work.found = nil
  local group, target = found.from, found.target
  if not target then
    -- Nothing else can be reached from here.
    work.cut_off[group] = true
    return false
  end
  if found.state then
    lay(work, group, found.state, found.before)
  else
    use(work, found.from_group, found.from_port)
  end
  use(work, target.group, target.port)
  local own = join(work, group, target.group)
  -- New pipes can touch other groups as well.
  for i = 1, #work.laid[own] do
    local key = work.laid[own][i]
    for _, port in ipairs(work.ports[key] or {}) do
      if not work.groups[port.group].single then own = join(work, own, port.group) end
    end
  end
  return false
end

-- Returns { pipes, tunnels, used, lost }: the tiles of the pipes; the underground pipes,
-- two by two, each with the direction its open end faces; the port each `single` group uses; and
-- the set of groups that aren't on the network, which is the biggest one there is.
function pipes.result(work)
  local main, size
  for i in ipairs(work.groups) do
    if not work.joined[i] then
      local own = 0
      for _, member in ipairs(work.members[i]) do own = own + (work.groups[member].size or 1) end
      if not main or own > size then main, size = i, own end
    end
  end
  local grid, list, lost = work.grid, {}, {}
  for _, key in ipairs(main and work.laid[main] or {}) do
    list[#list + 1] = { x = (key - 1) % grid.width + grid.x0, y = math.floor((key - 1) / grid.width) + grid.y0 }
  end
  local tunnels = {}
  for _, tunnel in ipairs(work.tunnels) do
    if root(work, tunnel.group) == main then
      tunnels[#tunnels + 1] = { x = tunnel.x, y = tunnel.y, dir = tunnel.dir }
    end
  end
  for i in ipairs(work.groups) do
    if root(work, i) ~= main then lost[i] = true end
  end
  return { pipes = list, tunnels = tunnels, used = work.used, lost = lost }
end

-- Where a machine's pipes connect. fluid_ports: { { direction, positions }, ... } as the
-- game gives them, with one position for each way the machine can face, measured from
-- its centre. x, y: its top-left tile. facing: 0, 4, 8 or 12. Returns ports as above.
function pipes.ports_of(fluid_ports, size, x, y, facing, is_mirrored)
  local ports = {}
  for _, port in ipairs(fluid_ports) do
    local direction, position = port.direction, port.positions[facing / 4 + 1]
    local px, py = position.x or position[1], position.y or position[2]
    if is_mirrored then
      -- Mirrored left to right before it is turned.
      direction = (16 - direction) % 16
      if facing % 8 == 0 then px = -px else py = -py end
    end
    local dir = (direction + facing) % 16 / 4 + 1
    ports[#ports + 1] = {
      x = math.floor(x + size / 2 + px) + STEP_X[dir], y = math.floor(y + size / 2 + py) + STEP_Y[dir], dir = dir,
    }
  end
  return ports
end

-- The groups that machines make by touching each other. ports: a list for each machine.
-- Returns the groups and the machines in each one.
function pipes.group(grid, ports)
  local at, parent = {}, {}
  local function find(i)
    while parent[i] do i = parent[i] end
    return i
  end
  -- A port by the tile inside its machine and its direction.
  for i, list in ipairs(ports) do
    for _, port in ipairs(list) do
      at[geometry.key(grid, port.x - STEP_X[port.dir], port.y - STEP_Y[port.dir]) * 5 + port.dir] = i
    end
  end
  for i, list in ipairs(ports) do
    for _, port in ipairs(list) do
      local other = at[geometry.key(grid, port.x, port.y) * 5 + opposite(port.dir)]
      if other then
        local a, b = find(i), find(other)
        if a ~= b then parent[math.max(a, b)] = math.min(a, b) end
      end
    end
  end
  local groups, machines, index = {}, {}, {}
  for i, list in ipairs(ports) do
    local first = find(i)
    if not index[first] then
      index[first] = #groups + 1
      groups[#groups + 1], machines[#machines + 1] = { ports = {}, size = 0 }, {}
    end
    local group = groups[index[first]]
    group.size = group.size + 1
    table.insert(machines[index[first]], i)
    for _, port in ipairs(list) do table.insert(group.ports, port) end
  end
  return groups, machines
end

-- Which sides of each pipe connect to something, for drawing it: a list for each pipe,
-- of true or false for north, east, south and west.
function pipes.links(result, ports)
  local at = {}
  local function id(x, y) return x .. "," .. y end
  for _, pipe in ipairs(result.pipes) do at[id(pipe.x, pipe.y)] = { true, true, true, true } end
  for _, tunnel in ipairs(result.tunnels) do
    local open = { false, false, false, false }
    open[tunnel.dir] = true
    at[id(tunnel.x, tunnel.y)] = open
  end
  local machine = {}
  for _, port in ipairs(ports) do machine[id(port.x, port.y) .. opposite(port.dir)] = true end
  local links = {}
  for i, pipe in ipairs(result.pipes) do
    links[i] = {}
    for dir = 1, 4 do
      local other = at[id(pipe.x + STEP_X[dir], pipe.y + STEP_Y[dir])]
      links[i][dir] = other and other[opposite(dir)] or machine[id(pipe.x, pipe.y) .. dir] or false
    end
  end
  return links
end

-- Adds the pipes to a plan's entities, in world coordinates. pipe: { name, underground }.
-- ports: of all machines that are on the network. Returns how many pipes there are.
function pipes.add_to_plan(entities, pipe, result, ports, flow)
  local function add(kind, name, tile, direction)
    local x, y = geometry.world_center(flow, tile.x, tile.y, 1)
    local entity = { kind = kind, name = name, x = x, y = y, size = 1, direction = direction }
    entities[#entities + 1] = entity
    return entity
  end
  local links = pipes.links(result, ports)
  for i, tile in ipairs(result.pipes) do
    -- The sides that connect, as bits 1, 2, 4 and 8 for north, east, south and west.
    local sides = 0
    for dir = 1, 4 do
      if links[i][dir] then sides = sides + 2 ^ (geometry.world_direction(flow, (dir - 1) * 4) / 4) end
    end
    add("pipe", pipe.name, tile, 0).sides = sides
  end
  for _, tile in ipairs(result.tunnels) do
    add("pipe-tunnel", pipe.underground, tile, geometry.world_direction(flow, (tile.dir - 1) * 4))
  end
  return #result.pipes + #result.tunnels
end

return pipes
