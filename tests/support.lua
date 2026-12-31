-- Test patches, equipment and an independent checker for finished plans.
--
-- The checker works in world coordinates and shares no code with the planner,
-- so a mistake in the planner's own geometry can't hide itself.

local missed = require("planner.missed")

local support = {}

-- One pipe connection, with its place for each way the machine can face.
local function ports(x, y, direction)
  return { direction = direction, positions = { { x, y }, { -y, x }, { -x, -y }, { y, -x } } }
end

support.drills = {
  electric = {
    name = "electric-mining-drill", size = 3, radius = 2.49, speed = 0.5, electric = true, can_mirror = true,
    fluid_ports = { ports(-1, 0, 12), ports(1, 0, 4), ports(0, 1, 8) },
  },
  big = {
    name = "big-mining-drill", size = 5, radius = 6.49, speed = 2.5, electric = true, can_mirror = true,
    fluid_ports = { ports(-2, -1, 12), ports(2, -1, 4), ports(1, 2, 8), ports(-1, 2, 8) },
  },
  burner = { name = "burner-mining-drill", size = 2, radius = 0.99, speed = 0.25, electric = false, can_mirror = true },
}

support.belts = {
  yellow = { name = "transport-belt", throughput = 15, underground = "underground-belt", underground_distance = 5 },
  turbo = { name = "turbo-transport-belt", throughput = 60, underground = "turbo-underground-belt", underground_distance = 11 },
}

support.jack = {
  name = "pumpjack", size = 3, electric = true, can_mirror = true, fluid_ports = { ports(1, -1, 0) },
}

support.beacon = {
  name = "beacon", size = 3, supply = 3, electric = true, speed = 0.6, profile = { 1, 0.7071, 0.5773, 0.5, 0.4472, 0.4082 },
  modules = { { slot = 1, name = "speed-module" }, { slot = 2, name = "speed-module" } },
}

support.pipe = { name = "pipe", underground = "pipe-to-ground", underground_distance = 10 }

support.poles = {
  small = { name = "small-electric-pole", size = 1, supply = 2.5, wire = 7.5 },
  medium = { name = "medium-electric-pole", size = 1, supply = 3.5, wire = 9 },
  big = { name = "big-electric-pole", size = 2, supply = 2, wire = 32 },
  substation = { name = "substation", size = 2, supply = 9, wire = 18 },
}

local function patch(inside, name)
  local tiles = {}
  for y = -40, 40 do
    for x = -40, 40 do
      if inside(x, y) then
        tiles[#tiles + 1] = { x = x, y = y, name = name or "iron-ore", amount = 1000 + 40 * (80 - math.abs(x) - math.abs(y)) }
      end
    end
  end
  return tiles
end

-- Small repeatable generator, so failures can be reproduced.
local function noise(seed)
  return function()
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed / 2147483648
  end
end

local function disc(x, y, r) return x * x + y * y <= r * r end

function support.patches()
  local random = noise(7)
  local ragged = {}
  for i = 1, 5 do ragged[i] = { random() * 24 - 12, random() * 24 - 12, 3 + random() * 6 } end
  local sparkle = noise(99)
  return {
    single = patch(function(x, y) return x == 0 and y == 0 end),
    tiny = patch(function(x, y) return x >= 0 and x < 3 and y >= 0 and y < 2 end),
    round = patch(function(x, y) return disc(x, y, 14) end),
    strip = patch(function(x, y) return math.abs(x) <= 25 and math.abs(y) <= 1 end),
    ring = patch(function(x, y) return disc(x, y, 16) and not disc(x, y, 9) end),
    crescent = patch(function(x, y) return disc(x, y, 15) and not disc(x - 8, y, 13) end),
    islands = patch(function(x, y) return disc(x + 18, y + 6, 6) or disc(x - 18, y - 8, 7) end),
    ragged = patch(function(x, y)
      for _, blob in ipairs(ragged) do
        if disc(x - blob[1], y - blob[2], blob[3]) then return true end
      end
      return false
    end),
    holes = patch(function(x, y) return disc(x, y, 13) and sparkle() > 0.35 end),
  }
end

support.patch, support.disc, support.noise = patch, disc, noise

function support.scattered_obstacles(seed, share)
  local random, tiles = noise(seed), {}
  for y = -45, 45 do
    for x = -45, 45 do
      if random() < share then tiles[#tiles + 1] = { x = x, y = y } end
    end
  end
  return tiles
end

local STEP = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }
local FLOW = { north = 0, east = 4, south = 8, west = 12 }

local function id(x, y) return x .. "," .. y end

local BELT_KINDS = { belt = true, ["tunnel-in"] = true, ["tunnel-out"] = true }

-- The pipe connections of a machine in a plan, in world coordinates.
local function machine_ports(machine, fluid_ports)
  local list = {}
  for i, port in ipairs(fluid_ports) do
    local x, y, direction = port.positions[1][1], port.positions[1][2], port.direction
    if machine.mirror then x, direction = -x, -direction end
    for _ = 1, machine.direction / 4 do x, y = -y, x end
    list[i] = { x = math.floor(machine.x + x), y = math.floor(machine.y + y), direction = (direction + machine.direction) % 16 }
  end
  return list
end

support.machine_ports = machine_ports

-- Every machine and pipe has to be on one network.
local function check_pipes(machines, tubes, at, fluid_ports, pipe)
  local open, all = {}, {}
  local function add(entity, x, y, direction)
    open[entity] = open[entity] or {}
    table.insert(open[entity], { x = math.floor(x), y = math.floor(y), direction = direction % 16 })
  end
  for _, tube in ipairs(tubes) do
    all[#all + 1] = tube
    if tube.kind == "pipe" then
      for direction = 0, 12, 4 do add(tube, tube.x, tube.y, direction) end
    else
      add(tube, tube.x, tube.y, tube.direction)
    end
  end
  for _, machine in ipairs(machines) do
    all[#all + 1] = machine
    for _, port in ipairs(machine_ports(machine, fluid_ports)) do add(machine, port.x, port.y, port.direction) end
  end

  local function neighbours(entity)
    local found = {}
    for _, own in ipairs(open[entity]) do
      local step = STEP[own.direction]
      local other = at[id(own.x + step[1], own.y + step[2])]
      for _, theirs in ipairs(other and open[other] or {}) do
        if theirs.x == own.x + step[1] and theirs.y == own.y + step[2]
          and (theirs.direction - own.direction) % 16 == 8 then found[#found + 1] = other end
      end
    end
    if entity.kind == "pipe-tunnel" then
      local step = STEP[(entity.direction + 8) % 16]
      for distance = 1, pipe.underground_distance do
        local other = at[id(math.floor(entity.x) + step[1] * distance, math.floor(entity.y) + step[2] * distance)]
        if other and other.kind == "pipe-tunnel" and other.direction % 8 == entity.direction % 8 then
          if other.direction ~= entity.direction then found[#found + 1] = other end
          break
        end
      end
    end
    return found
  end

  if #all == 0 then return nil end
  local queue, seen, head = { all[1] }, { [all[1]] = true }, 1
  while queue[head] do
    for _, other in ipairs(neighbours(queue[head])) do
      if not seen[other] then
        seen[other] = true
        queue[#queue + 1] = other
      end
    end
    head = head + 1
  end
  for _, tube in ipairs(tubes) do
    if tube.kind == "pipe-tunnel" and #neighbours(tube) < 2 then return "an underground pipe leads nowhere" end
    if tube.kind == "pipe" then
      -- The picture has to match what really connects.
      local sides = 0
      for _, other in ipairs(neighbours(tube)) do
        local own = open[other]
        for direction, step in pairs(STEP) do
          for _, theirs in ipairs(own) do
            if theirs.x == math.floor(tube.x) + step[1] and theirs.y == math.floor(tube.y) + step[2]
              and (theirs.direction - direction) % 16 == 8 then sides = sides + 2 ^ (direction / 4) end
          end
        end
      end
      if sides ~= tube.sides then return "a pipe is drawn with the wrong sides" end
    end
  end
  if #queue ~= #all then return "pipes are not all connected" end
end

-- Power: every machine in a supply area, every pole on one network.
local function check_power(machine, pole_type, drills, poles)
  if machine.electric then
    for _, drill in ipairs(drills) do
      local powered = false
      for _, pole in ipairs(poles) do
        local reach = pole_type.supply + drill.size / 2 - 1e-6
        if math.abs(pole.x - drill.x) < reach and math.abs(pole.y - drill.y) < reach then powered = true end
      end
      if not powered then return "drill has no power" end
    end
    local seen, queue = { [1] = true }, { 1 }
    local head = 1
    while queue[head] do
      local from = poles[queue[head]]
      head = head + 1
      for i, to in ipairs(poles) do
        if not seen[i] and (to.x - from.x) ^ 2 + (to.y - from.y) ^ 2 <= pole_type.wire ^ 2 then
          seen[i] = true
          queue[#queue + 1] = i
        end
      end
    end
    if #queue ~= #poles then return "poles are not all connected" end
  elseif #poles > 0 then
    return "poles placed for a drill that needs none"
  end
end

-- Finds a way for a belt from (x, y) out of `box`, over tiles that are not in `used`. Underground
-- belts pass what is in the way, but not along a line in `under`, by axis. Without a direction it
-- may start any way. tunnel_cost: how many tiles of belt a tunnel counts for. tolls: what some tiles
-- cost on top, or nil. Returns the tiles, and the lines that go under, or nil.
local function find_way(box, used, under, start, distance, tunnel_cost, tolls)
  local function is_out(x, y) return x < box.x0 or x > box.x1 or y < box.y0 or y > box.y1 end
  -- The open ends by what they cost so far, the cheapest first.
  local queues, seen, cost, last = { [0] = { { x = start.x, y = start.y, direction = start.direction, tiles = {}, lines = {} } } }, {}, 0, 0
  local function next_node()
    while cost <= last do
      local node = queues[cost] and table.remove(queues[cost], 1)
      if not node then
        cost = cost + 1
      elseif not node.state or not seen[node.state] then
        seen[node.state or ""] = true
        return node
      end
    end
  end
  for from in next_node do
    for direction, step in pairs(STEP) do
      if direction == (from.direction or direction) then
        local x, y = from.x + step[1], from.y + step[2]
        if is_out(x, y) then
          local tiles, lines = {}, {}
          while from do
            for _, tile in ipairs(from.tiles) do tiles[#tiles + 1] = tile end
            for _, line in ipairs(from.lines) do lines[#lines + 1] = line end
            from = from.before
          end
          return tiles, lines
        end
        local function add(node, state, more)
          if not seen[state] then
            node.state, node.before = state, from
            local at = cost + more + (tolls and tolls[id(node.x, node.y)] or 0)
            queues[at], last = queues[at] or {}, math.max(last, at)
            table.insert(queues[at], node)
          end
        end
        if not used[id(x, y)] then
          add({ x = x, y = y, tiles = { id(x, y) }, lines = {} }, id(x, y), 1)
          local lines = { id(x, y) .. "," .. direction % 8 }
          for length = 1, under[lines[1]] and 0 or distance do
            local tx, ty = x + step[1] * length, y + step[2] * length
            lines[#lines + 1] = id(tx, ty) .. "," .. direction % 8
            if under[lines[#lines]] then break end
            if is_out(tx, ty) or not used[id(tx, ty)] then
              if length > 1 then
                add({ x = tx, y = ty, direction = direction, tiles = { id(x, y), id(tx, ty) }, lines = { table.unpack(lines) } },
                  id(tx, ty) .. "," .. direction, tunnel_cost)
              end
              break
            end
          end
        end
      end
    end
  end
end

-- Can the player lead a belt from every belt end out of the patch, for all ends together, without
-- taking away anything? On an island it is enough that the tile after the end is free.
local function check_ways(request, plan, blocked, ends)
  local box = { x0 = math.huge, y0 = math.huge, x1 = -math.huge, y1 = -math.huge }
  local used, under, distance, random = {}, {}, request.belt.underground_distance or 0, support.noise(5)
  local function stretch(left, top, right, bottom)
    box.x0, box.y0 = math.min(box.x0, left), math.min(box.y0, top)
    box.x1, box.y1 = math.max(box.x1, right), math.max(box.y1, bottom)
  end
  for _, tile in ipairs(request.resources) do stretch(tile.x, tile.y, tile.x, tile.y) end
  for _, tile in ipairs(request.blocked or {}) do
    used[id(tile.x, tile.y)] = true
    stretch(tile.x, tile.y, tile.x, tile.y)
  end
  for _, entity in ipairs(plan.entities) do
    local left, top = entity.x - entity.size / 2, entity.y - entity.size / 2
    stretch(left, top, left + entity.size - 1, top + entity.size - 1)
    for y = top, top + entity.size - 1 do
      for x = left, left + entity.size - 1 do used[id(x, y)] = true end
    end
  end
  for _, entity in ipairs(plan.entities) do
    if entity.kind == "tunnel-in" then
      local step, x, y, is_end = STEP[entity.direction], entity.x - 0.5, entity.y - 0.5, false
      while not is_end do
        under[id(x, y) .. "," .. entity.direction % 8] = true
        x, y = x + step[1], y + step[2]
        for _, other in ipairs(plan.entities) do
          is_end = is_end or other.kind == "tunnel-out" and other.direction == entity.direction and other.x - 0.5 == x and other.y - 0.5 == y
        end
      end
      under[id(x, y) .. "," .. entity.direction % 8] = true
    end
  end
  local list = {}
  for _, belt in ipairs(ends) do
    local at, step = { x = belt.x - 0.5, y = belt.y - 0.5, direction = belt.direction }, STEP[belt.direction]
    if find_way(box, blocked, {}, { x = at.x, y = at.y }, distance, 1) then
      list[#list + 1] = at
    elseif used[id(at.x + step[1], at.y + step[2])] then
      return "a belt end on an island is not free"
    end
  end
  -- One after the other. Where that leaves out some, those go first the next time, and now and
  -- then the order is mixed. Every other try stays off some tiles, to get other ways.
  for try = 1, 400 do
    local taken, lines, found, left_out = setmetatable({}, { __index = used }), setmetatable({}, { __index = under }), {}, {}
    for _ = 1, try % 2 == 0 and (box.x1 - box.x0) * (box.y1 - box.y0) / 15 or 0 do
      taken[id(box.x0 + math.floor(random() * (box.x1 - box.x0)), box.y0 + math.floor(random() * (box.y1 - box.y0)))] = true
    end
    -- With few tunnels some fit, and with short ways others. Tolls make the ways take other turns.
    local tunnel_cost, tolls = (try - 1) % 7 + 1, try % 3 == 0 and {} or nil
    if tolls then
      for y = box.y0, box.y1 do
        for x = box.x0, box.x1 do tolls[id(x, y)] = math.floor(random() * 4) end
      end
    end
    for _, at in ipairs(list) do
      local tiles, passed = find_way(box, taken, lines, at, distance, tunnel_cost, tolls)
      for _, tile in ipairs(tiles or {}) do taken[tile] = true end
      for _, line in ipairs(passed or {}) do lines[line] = true end
      table.insert(tiles and found or left_out, at)
    end
    if #left_out == 0 then return end
    for _, at in ipairs(found) do left_out[#left_out + 1] = at end
    list = left_out
    if try % 10 == 0 then
      for i = #list, 2, -1 do
        local k = math.floor(random() * i) + 1
        list[i], list[k] = list[k], list[i]
      end
    end
  end
  return "a belt can't be led out of the patch"
end

-- Is this where the underground belt that starts at `start` comes up? Others can cross it.
local function is_other_end(entity, start)
  return entity ~= nil and entity.kind == "tunnel-out" and entity.direction == start.direction
end

-- Follows the ore along the belts, tile by tile, and compares what comes out with
-- what the plan says. Each side of a belt is followed on its own.
local function check_flow(request, plan, at, drills, belts, ends, feeders)
  local capacity = request.belt.throughput / 2
  local flow, waiting = {}, {}
  for _, belt in ipairs(belts) do flow[belt], waiting[belt] = { 0, 0 }, 0 end
  local function rate(drill)
    return drill.speed * (1 + (drill.productivity or 0))
  end
  for _, drill in ipairs(drills) do
    local vx, vy = request.drill.output_x or drill.size % 2 == 0 and -0.5 or 0, -(drill.size / 2 + 0.35)
    for _ = 1, drill.direction / 4 do vx, vy = -vy, vx end
    local belt = at[id(math.floor(drill.x + vx), math.floor(drill.y + vy))]
    -- A drill to the left of the belt fills its left side.
    local step = STEP[belt.direction]
    local side = step[1] * (drill.y - belt.y) - step[2] * (drill.x - belt.x) < 0 and 1 or 2
    -- One that drops in line with the belt fills its right side, or the left one if mirrored.
    if (drill.direction - belt.direction) % 8 == 0 and drill.mirror then side = 1 end
    if (request.mining_time or 1) == 1 then flow[belt][side] = flow[belt][side] + rate(request.drill) end
  end
  local function following(belt)
    local step = STEP[belt.direction]
    local x, y = belt.x, belt.y
    repeat x, y = x + step[1], y + step[2]
    until belt.kind ~= "tunnel-in" or is_other_end(at[id(math.floor(x), math.floor(y))], belt)
    local next_belt = at[id(math.floor(x), math.floor(y))]
    return flow[next_belt] and next_belt
  end
  for _, belt in ipairs(belts) do
    local next_belt = following(belt)
    if next_belt then waiting[next_belt] = waiting[next_belt] + 1 end
  end
  local queue, head = {}, 1
  for _, belt in ipairs(belts) do
    if waiting[belt] == 0 then queue[#queue + 1] = belt end
  end
  while queue[head] do
    local belt = queue[head]
    head = head + 1
    local next_belt = following(belt)
    for side = 1, 2 do flow[belt][side] = math.min(flow[belt][side], capacity) end
    if next_belt then
      local into = flow[next_belt]
      local turn = (next_belt.direction - belt.direction) % 16
      if turn ~= 0 and feeders[next_belt] > 1 then
        -- From the side: everything lands on the near side of the next belt.
        local side = turn == 4 and 2 or 1
        into[side] = into[side] + math.min(flow[belt][1] + flow[belt][2], capacity)
      else
        for side = 1, 2 do into[side] = into[side] + flow[belt][side] end
      end
    end
    if next_belt then
      waiting[next_belt] = waiting[next_belt] - 1
      if waiting[next_belt] == 0 then queue[#queue + 1] = next_belt end
    end
  end
  if #queue ~= #belts then return "belts run in a circle" end
  local output, full = 0, 0
  for _, belt in ipairs(ends) do
    output = output + flow[belt][1] + flow[belt][2]
    if flow[belt][1] >= capacity - 1e-6 and flow[belt][2] >= capacity - 1e-6 then full = full + 1 end
  end
  if math.abs(output - plan.stats.output) > 1e-6 then
    return "output is " .. output .. ", not " .. plan.stats.output
  end
  if full ~= plan.stats.full_belts then return full .. " full belts, not " .. plan.stats.full_belts end
end

-- What was there before, for tests: a list of { kind, x, y, direction }, with the kinds of a
-- plan and the tile's corner. Returns the `existing` and the `blocked` tiles for a request.
function support.existing(there, belt, pipe)
  local list, blocked = { openings = {}, belts = {}, drops = {}, tunnels = {} }, {}
  for _, entity in ipairs(there) do
    local x, y, direction = entity.x, entity.y, entity.direction
    blocked[#blocked + 1] = { x = x, y = y }
    if entity.kind == "pipe" or entity.kind == "pipe-tunnel" then
      for way = 0, 12, 4 do
        if entity.kind == "pipe" or way == direction then
          list.openings[#list.openings + 1] = { x = x + STEP[way][1], y = y + STEP[way][2], direction = (way + 8) % 16 }
        end
      end
    else
      list.belts[#list.belts + 1] = { x = x, y = y }
      if entity.kind ~= "tunnel-in" then
        list.drops[#list.drops + 1] = { x = x + STEP[direction][1], y = y + STEP[direction][2] }
      end
    end
    if entity.kind:find("tunnel") then
      list.tunnels[#list.tunnels + 1] = {
        x = x, y = y, direction = entity.kind == "tunnel-in" and direction or (direction + 8) % 16,
        is_pipe = entity.kind == "pipe-tunnel" or nil,
        distance = entity.kind == "pipe-tunnel" and pipe.underground_distance or belt.underground_distance,
      }
    end
  end
  return list, blocked
end

-- The way an underground belt or pipe goes from its end, or nil if it isn't one.
local function way_under(entity)
  if entity.kind == "tunnel-in" then return entity.direction end
  if entity.kind == "tunnel-out" or entity.kind == "pipe-tunnel" then return (entity.direction + 8) % 16 end
end

-- Do any belts or pipes of the plan connect to ones that were there before? there: like for
-- support.existing. belt, pipe: what the plan uses, or nil. ports_of: gives the pipe connections of a machine as { x, y, direction }.
local function check_apart(there, at, entities, belt, pipe, ports_of)
  local old = {}
  for _, entity in ipairs(there) do old[id(entity.x, entity.y)] = entity end
  local function corner(entity) return math.floor(entity.x), math.floor(entity.y) end
  local function is_belt(entity) return entity ~= nil and BELT_KINDS[entity.kind] == true end
  -- Is there a pipe at (x, y) that opens the way that `direction` comes from?
  local function opens(list, x, y, direction)
    local entity = list[id(x, y)]
    return entity and (entity.kind == "pipe" or entity.kind == "pipe-tunnel" and (entity.direction - direction) % 16 == 8)
  end
  -- The end that an underground belt or pipe meets first.
  local function first_end(entity, lists)
    local way, x, y = way_under(entity), corner(entity)
    for _ = 1, entity.kind == "pipe-tunnel" and pipe.underground_distance or belt.underground_distance do
      x, y = x + STEP[way][1], y + STEP[way][2]
      for _, list in ipairs(lists) do
        local other = list[id(x, y)]
        local other_way = other and way_under(other)
        if other_way and other_way % 8 == way % 8 and is_belt(other) == is_belt(entity) then return other end
      end
    end
  end
  for _, entity in ipairs(entities) do
    local x, y = corner(entity)
    if is_belt(entity) and entity.kind ~= "tunnel-in" then
      local step = STEP[entity.direction]
      if is_belt(old[id(x + step[1], y + step[2])]) then return "a belt leads into one that was there" end
    end
    if way_under(entity) then
      local other = first_end(entity, { at, old })
      if other == nil or other == old[id(corner(other))] then return entity.kind .. " meets one that was there" end
    end
    for _, port in ipairs(entity.kind == "drill" and ports_of(entity) or {}) do
      local step = STEP[port.direction]
      if opens(old, port.x + step[1], port.y + step[2], port.direction) then return "a machine connects to a pipe that was there" end
    end
    if entity.kind == "pipe" or entity.kind == "pipe-tunnel" then
      for direction = 0, 12, 4 do
        if (entity.kind == "pipe" or direction == entity.direction)
          and opens(old, x + STEP[direction][1], y + STEP[direction][2], direction) then return "a pipe connects to one that was there" end
      end
    end
  end
  for _, entity in ipairs(there) do
    local step = STEP[entity.direction or 0]
    if is_belt(entity) and entity.kind ~= "tunnel-in" and is_belt(at[id(entity.x + step[1], entity.y + step[2])]) then
      return "a belt that was there leads into a new one"
    end
    local is_ours = is_belt(entity) and belt or not is_belt(entity) and pipe
    if is_ours and way_under(entity) and first_end(entity, { at, old }) ~= first_end(entity, { old }) then
      return "a " .. entity.kind .. " that was there meets a new one"
    end
  end
end

-- Does the shade over missed ore cover those tiles, and each only once?
local function check_missed(request, plan, ore, drills)
  local open, count, radius = {}, 0, request.drill.radius
  for tile in pairs(ore) do open[tile] = true end
  for _, drill in ipairs(drills) do
    for y = math.floor(drill.y - radius), math.ceil(drill.y + radius) do
      for x = math.floor(drill.x - radius), math.ceil(drill.x + radius) do
        -- A drill mines the tiles that have their middle in its area.
        if math.abs(x + 0.5 - drill.x) <= radius and math.abs(y + 0.5 - drill.y) <= radius then open[id(x, y)] = nil end
      end
    end
  end
  local names = {}
  for _, tile in pairs(ore) do names[tile.name] = true end
  local ores = {}
  for name in pairs(names) do ores[#ores + 1] = name end
  for _, area in ipairs(missed.find(request.resources, ores, request.drill, plan)) do
    for y = area.y, area.y + area.height - 1 do
      for x = area.x, area.x + area.width - 1 do
        if not open[id(x, y)] then return "ore that isn't missed is marked, or twice" end
        open[id(x, y)], count = nil, count + 1
      end
    end
  end
  if next(open) then return "missed ore isn't marked" end
  if count ~= plan.stats.ore_tiles - plan.stats.covered_tiles then return "missed tiles are misreported" end
end

-- Returns nil when the plan is sound, otherwise a description of the fault.
-- there: what was there before, like for support.existing, or nil.
function support.fault(request, plan, there)
  if request.direction and request.direction ~= "auto" and plan.flow ~= FLOW[request.direction] then
    return "belts flow the wrong way"
  end
  local ore, foreign, blocked = {}, {}, {}
  local target = request.target or request.resources[1].name
  for _, tile in ipairs(request.resources) do
    if not tile.is_foreign and (request.allow_mixed or tile.name == target) then ore[id(tile.x, tile.y)] = tile
    else foreign[id(tile.x, tile.y)] = true end
  end
  for _, tile in ipairs(request.blocked or {}) do blocked[id(tile.x, tile.y)] = true end

  local at, drills, poles, belts, tubes = {}, {}, {}, {}, {}
  for _, entity in ipairs(plan.entities) do
    local left, top = entity.x - entity.size / 2, entity.y - entity.size / 2
    if left % 1 ~= 0 or top % 1 ~= 0 then return entity.name .. " is off the tile grid" end
    for y = top, top + entity.size - 1 do
      for x = left, left + entity.size - 1 do
        if at[id(x, y)] then return entity.name .. " overlaps " .. at[id(x, y)].name end
        if blocked[id(x, y)] then return entity.name .. " is on an obstacle" end
        at[id(x, y)] = entity
      end
    end
    local list = entity.kind == "drill" and drills or entity.kind == "pole" and poles
      or (entity.kind == "pipe" or entity.kind == "pipe-tunnel") and tubes or belts
    list[#list + 1] = entity
  end
  if #drills == 0 then return "no drills" end
  local joined = there and check_apart(there, at, plan.entities, request.belt, request.pipe, function(drill)
    return request.pipe and machine_ports(drill, request.drill.fluid_ports) or {}
  end)
  if joined then return joined end

  -- Drills: on ore, clear of other ores, dropping onto a surface belt.
  -- Only drills that reach ore that needs a fluid have pipe connections.
  local covered, amount, total, wet = {}, 0, 0, {}
  for _, tile in pairs(ore) do total = total + tile.amount end
  local radius = request.drill.radius
  for _, drill in ipairs(drills) do
    local reached, needs_fluid = 0, false
    for y = math.floor(drill.y - radius), math.ceil(drill.y + radius) do
      for x = math.floor(drill.x - radius), math.ceil(drill.x + radius) do
        if math.abs(x + 0.5 - drill.x) < radius and math.abs(y + 0.5 - drill.y) < radius then
          if foreign[id(x, y)] then return "drill reaches another ore" end
          local tile = ore[id(x, y)]
          if tile then
            reached = reached + 1
            needs_fluid = needs_fluid or not request.fluid_ores or request.fluid_ores[tile.name]
            if not covered[id(x, y)] then
              covered[id(x, y)] = true
              amount = amount + tile.amount
            end
          end
        end
      end
    end
    if reached == 0 then return "drill reaches no ore" end
    if needs_fluid then wet[#wet + 1] = drill end

    -- Drop point for a north-facing drill, turned to the drill's direction.
    local vx, vy = request.drill.output_x or drill.size % 2 == 0 and -0.5 or 0, -(drill.size / 2 + 0.35)
    for _ = 1, drill.direction / 4 do vx, vy = -vy, vx end
    local receiver = at[id(math.floor(drill.x + vx), math.floor(drill.y + vy))]
    if not receiver or not BELT_KINDS[receiver.kind] then return "drill does not drop onto a belt" end
    if receiver.from then return "drill drops onto a turn" end
  end
  if math.abs(amount / total - plan.stats.coverage) > 1e-9 then return "coverage is misreported" end

  -- Belts: each piece leads to another, or is an end.
  local may_end_anywhere = plan.style == "auto" or plan.is_shorter
  local ends, feeders = {}, {}
  local function feed(from, x, y)
    local following = at[id(x, y)]
    if not following or not BELT_KINDS[following.kind] then return nil end
    if following.kind == "tunnel-out" then return nil, "belt runs into the end of a tunnel" end
    if (following.direction - from.direction) % 16 == 8 then return nil, "belts meet head-on" end
    if following.kind ~= "belt" and following.direction ~= from.direction then
      return nil, "belt enters a " .. following.kind .. " from the side"
    end
    feeders[following] = (feeders[following] or 0) + 1
    return following
  end
  for _, belt in ipairs(belts) do
    local step = STEP[belt.direction]
    local x, y = belt.x - 0.5 + step[1], belt.y - 0.5 + step[2]
    if belt.kind == "tunnel-in" then
      local length = 1
      while not is_other_end(at[id(x, y)], belt) do
        local other = at[id(x, y)]
        if other and other.kind == "tunnel-in" and other.direction == belt.direction then return "tunnels get mixed up" end
        length = length + 1
        x, y = x + step[1], y + step[2]
        if length > request.belt.underground_distance then return "underground belt is too long" end
      end
    else
      if at[id(x, y)] and not BELT_KINDS[at[id(x, y)].kind] then return "belt runs into a " .. at[id(x, y)].kind end
      local following, fault = feed(belt, x, y)
      if fault then return fault end
      if not following then
        if belt.direction ~= plan.flow and not may_end_anywhere then return "a belt ends in a turn" end
        ends[#ends + 1] = belt
      end
    end
  end
  for belt, count in pairs(feeders) do
    -- From behind and from both sides, and only an open belt can take the sides.
    if count > 3 or count > 1 and belt.kind ~= "belt" then return belt.kind .. " has " .. count .. " belts leading in" end
  end
  -- A belt with one other leading in, from the side, is a turn, and has to be drawn as one.
  local turned = {}
  for _, belt in ipairs(belts) do
    local step = STEP[belt.direction]
    local ahead = belt.kind ~= "tunnel-in" and at[id(belt.x - 0.5 + step[1], belt.y - 0.5 + step[2])]
    if ahead and ahead.kind == "belt" and ahead.direction ~= belt.direction and feeders[ahead] == 1 then
      turned[ahead] = (belt.direction + 8) % 16
    end
  end
  for _, belt in ipairs(belts) do
    if belt.from ~= turned[belt] then return "a turn is not marked, or marked where there is none" end
  end
  local way_fault = check_ways(request, plan, blocked, ends)
  if way_fault then return way_fault end
  -- All belts leave at one line. Ore that needs a fluid may have rows that stop short.
  for _, belt in ipairs(ends) do
    local is_level = plan.flow % 8 == 4
    if not may_end_anywhere and not request.pipe and (is_level and belt.x ~= ends[1].x or not is_level and belt.y ~= ends[1].y) then
      return "a belt ends before the others"
    end
  end
  if #ends ~= plan.stats.belts then return "a belt is broken" end
  local fault = check_flow(request, plan, at, drills, belts, ends, feeders) or check_missed(request, plan, ore, drills)
  if fault then return fault end

  if request.pipe then
    fault = check_pipes(wet, tubes, at, request.drill.fluid_ports, request.pipe)
    if fault then return fault end
    if #tubes ~= plan.stats.pipes then return "pipes are misreported" end
  elseif #tubes > 0 then
    return "pipes placed for an ore that needs none"
  end
  return check_power(request.drill, request.pole, drills, poles)
end

function support.wells_fault(request, plan, there)
  local at, blocked, jacks, poles, tubes, towers, on_well = {}, {}, {}, {}, {}, {}, {}
  for _, tile in ipairs(request.blocked or {}) do blocked[id(tile.x, tile.y)] = true end
  for _, well in ipairs(request.wells) do on_well[id(well.x, well.y)] = well end
  local rate = 0
  for _, entity in ipairs(plan.entities) do
    local left, top = entity.x - entity.size / 2, entity.y - entity.size / 2
    if left % 1 ~= 0 or top % 1 ~= 0 then return entity.name .. " is off the tile grid" end
    for y = top, top + entity.size - 1 do
      for x = left, left + entity.size - 1 do
        if at[id(x, y)] then return entity.name .. " overlaps " .. at[id(x, y)].name end
        if blocked[id(x, y)] then return entity.name .. " is on an obstacle" end
        at[id(x, y)] = entity
      end
    end
    if entity.kind == "drill" then
      local well = on_well[id(entity.x, entity.y)]
      if not well then return "a pumpjack is not on a well" end
    end
    local list = entity.kind == "drill" and jacks or entity.kind == "pole" and poles
      or entity.kind == "beacon" and towers or tubes
    list[#list + 1] = entity
  end
  if #jacks ~= plan.stats.drills or #tubes ~= plan.stats.pipes or #towers ~= plan.stats.beacons then
    return "the numbers are misreported"
  end
  local joined = there and check_apart(there, at, plan.entities, nil, request.pipe, function(jack)
    return machine_ports(jack, request.jack.fluid_ports)
  end)
  if joined then return joined end
  local useless, short = {}, 0
  for _, tower in ipairs(towers) do useless[tower] = true end
  for _, jack in ipairs(jacks) do
    local count, beacon = 0, request.beacon
    for _, tower in ipairs(towers) do
      local reach = beacon.supply + (tower.size + jack.size) / 2
      if math.abs(tower.x - jack.x) < reach and math.abs(tower.y - jack.y) < reach then
        count, useless[tower] = count + 1, nil
      end
    end
    if request.beacon and count < (request.beacons_each or 0) then short = short + 1 end
    local boost = count > 0 and count * beacon.speed * beacon.profile[math.min(count, #beacon.profile)] or 0
    rate = rate + on_well[id(jack.x, jack.y)].rate * (1 + boost)
  end
  if short ~= plan.stats.short_of_beacons then return "pumpjacks short of beacons are misreported" end
  if next(useless) then return "a beacon reaches no pumpjack" end
  if math.abs(rate - plan.stats.output) > 1e-6 then return "output is misreported" end
  return check_pipes(jacks, tubes, at, request.jack.fluid_ports, request.pipe)
    or request.pole and (request.jack.electric or #towers == 0) and check_power(request.jack, request.pole, jacks, poles)
    or #towers > 0 and check_power(request.beacon, request.pole, towers, poles) or nil
end

function support.draw(plan)
  local cells, x0, y0, x1, y1 = {}, math.huge, math.huge, -math.huge, -math.huge
  local arrows = { [0] = "^", [4] = ">", [8] = "v", [12] = "<" }
  for _, e in ipairs(plan.entities) do
    for y = e.y - e.size / 2, e.y + e.size / 2 - 1 do
      for x = e.x - e.size / 2, e.x + e.size / 2 - 1 do
        local edge = x == e.x - e.size / 2
        cells[id(x, y)] = e.kind == "drill" and (edge and "[" or x == e.x + e.size / 2 - 1 and "]" or "#")
          or e.kind == "pole" and "P" or e.kind == "beacon" and "B" or e.kind == "pipe" and "o" or e.kind == "pipe-tunnel" and "u" or e.kind == "belt" and arrows[e.direction] or "U"
        x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x), math.max(y1, y)
      end
    end
  end
  local lines = {}
  for y = y0, y1 do
    local line = {}
    for x = x0, x1 do line[#line + 1] = cells[id(x, y)] or "." end
    lines[#lines + 1] = table.concat(line)
  end
  return table.concat(lines, "\n")
end

return support
