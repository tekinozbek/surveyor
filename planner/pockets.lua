-- Reaches ore that the pattern of straight rows leaves out, such as a pocket behind a lake.
--
-- It adds one drill at a time, wherever that gains the most ore for the belts it takes, and
-- finds a way for its belt: to a belt that is there already, or to an exit of its own. Belts
-- only join from the side or from behind, so it needs no splitters. It also leads rows around
-- what blocks their way out, and joins rows with only a drill or two to another belt.
--
-- Call start once, then step until it returns true. The work in between is plain data.

local geometry = require("planner.geometry")

local pockets = {}

local NORTH, EAST = 0, geometry.directions.east
local STEPS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }

-- All costs are in tiles of ore of average richness.
local DRILL_COST = { default = 3, output = 2, economy = 6 }
local PRICES = { belt = 0.25, turn = 0.05, tunnel = 0.5, exit = 2.5 }
local ORE_COST = 0.3 -- for a belt on ore that a drill could still use
local CROWDED_COST = 3 -- for a belt that has no room for the ore
local JOIN_GAIN = 3 -- how much longer a way may be if it saves an exit
local ORE_OF_LEAD = 0.3 -- what a tile of ore that a drill of a lead reaches is worth to it
local ROW_MOST = 15 -- the longest way around for a row
local MAX_DRILLS = 60
local LEAST_GAIN = 1e-3 -- anything less is not worth looking for
local COSTS_PER_STEP = 500
local TILES_PER_SCAN = 2000
local PLACES_PER_STEP = 200
-- For each of those, and for each step of a way or of one out of the patch, see `aside` in
-- planner/effort.lua.
local VALUE_WORK, WAY_WORK, LEAD_WORK = 40, 6, 25
local NODES_PER_STEP = 200
local NEAR_PER_STEP = 400
local MANY_SEARCHED = 5000 -- tiles that the searches for rows may look at before they get help
local FEW_DRILLS = 2 -- rows with no more than this try to join another belt

local function key_of(work, x, y) return geometry.key(work.grid, x, y) end

-- The tile a drill at (x, y) drops onto.
local function drop_tile(work, x, y, facing)
  local half = work.size / 2
  local vx, vy = work.output_x, -(half + 0.35)
  for _ = 1, facing / 4 do vx, vy = -vy, vx end
  return math.floor(x + half + vx), math.floor(y + half + vy)
end

-- This runs so often that it does without the functions of planner/geometry.lua.
local function is_free(work, x, y)
  local grid = work.grid
  if x < grid.x0 or x > grid.x1 or y < grid.y0 or y > grid.y1 then return false end
  local key = (y - grid.y0) * grid.width + x - grid.x0 + 1
  return not work.taken[key] and not work.blocked[key], key
end

-- Can a belt lie here?
local function is_open_to_belts(work, x, y)
  local is_fine, key = is_free(work, x, y)
  return is_fine and not work.existing.no_belts[key], key
end

-- Marks a tile as in use, for good.
local function close(work, x, y)
  work.taken[key_of(work, x, y)] = true
  if not work.place_at then return end
  for py = math.max(work.grid.y0, y - work.size + 1), y do
    for px = math.max(work.grid.x0, x - work.size + 1), x do
      local place = work.place_at[key_of(work, px, py)]
      if place then place.value = 0 end
    end
  end
end

local function next_key(work, piece)
  if piece.kind == "tunnel-in" then return piece.exit end
  local step = STEPS[piece.direction]
  local x, y = piece.x + step[1], piece.y + step[2]
  return geometry.contains(work.grid, x, y) and key_of(work, x, y) or nil
end

-- Can the way that a belt can go on end before this piece? Only if nothing else leads onto it.
local function is_unused(piece)
  return not piece or not piece.drops and piece.sides + (piece.has_rear and 1 or 0) <= 1
end

-- The side of a belt that a drill fills: 1 is the left one.
local function side_of(drill, piece)
  return ((drill.facing - piece.direction) % 16 == 4 or drill.mirror) and 1 or 2
end

-- Works out how much ore runs on each side of each piece, the left side first.
local function find_flow(work)
  local net, capacity = work.net, work.capacity
  local keys, waiting = {}, {}
  for key, piece in pairs(net) do
    keys[#keys + 1] = key
    piece.load, piece.wanted, piece.has_rear, piece.sides, piece.drops = { 0, 0 }, 0, false, 0, false
    waiting[key] = 0
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local piece = net[key]
    local ahead = net[next_key(work, piece)]
    if ahead then
      waiting[next_key(work, piece)] = waiting[next_key(work, piece)] + 1
      if ahead.direction == piece.direction then ahead.has_rear = true else ahead.sides = ahead.sides + 1 end
    end
  end
  for _, drill in ipairs(work.drills) do
    local x, y = drop_tile(work, drill.x, drill.y, drill.facing)
    local piece = net[key_of(work, x, y)]
    local side = side_of(drill, piece)
    piece.load[side], piece.wanted, piece.drops = piece.load[side] + drill.rate, piece.wanted + drill.rate, true
  end
  local queue, head = {}, 1
  for _, key in ipairs(keys) do
    if waiting[key] == 0 then queue[#queue + 1] = key end
  end
  while queue[head] do
    local piece = net[queue[head]]
    head = head + 1
    for side = 1, 2 do piece.load[side] = math.min(piece.load[side], capacity) end
    local key = next_key(work, piece)
    local ahead = net[key]
    if ahead then
      ahead.wanted = ahead.wanted + piece.wanted
      if ahead.direction ~= piece.direction and (ahead.has_rear or ahead.sides > 1) then
        -- Everything that comes in from the side lands on the near side.
        local side = (ahead.direction - piece.direction) % 16 == 4 and 2 or 1
        ahead.load[side] = ahead.load[side] + math.min(piece.load[1] + piece.load[2], capacity)
      else
        for side = 1, 2 do ahead.load[side] = ahead.load[side] + piece.load[side] end
      end
      waiting[key] = waiting[key] - 1
      if waiting[key] == 0 then queue[#queue + 1] = key end
    end
  end
  work.keys, work.rooms = keys, {} -- see room_on
  -- What it costs to use more of the ways that belts can go on: they have to be laid up to there.
  for _, way in ipairs(work.ways or {}) do
    local used = #way
    while used > 0 and is_unused(net[way[used]]) do used = used - 1 end
    way.used = used
    for i, way_key in ipairs(way) do
      if net[way_key] then net[way_key].extra = math.max(0, i - used) * work.prices.belt end
    end
  end
  work.spent = work.spent + #keys
end

-- How much more ore fits on one side of a piece, all the way to the exit. avoid: a key that
-- the way must not lead over. Returns nil if it does, or if there is no way out.
local function room_on(work, key, side, avoid)
  local rooms, way, spare = not avoid and work.rooms or {}, {}, {}
  local room = math.huge
  while key do
    if key == avoid then return nil end
    local known = rooms[key * 2 + side]
    if known ~= nil then
      room = known
      break
    end
    local piece = work.net[key]
    if piece.is_waiting then
      room = false -- the end of a lead, which will still move
      break
    end
    way[#way + 1], spare[#spare + 1] = key * 2 + side, work.capacity - piece.load[side]
    local after = next_key(work, piece)
    local ahead = work.net[after]
    if ahead and ahead.direction ~= piece.direction and (ahead.has_rear or ahead.sides > 1) then
      side = (ahead.direction - piece.direction) % 16 == 4 and 2 or 1
    end
    if not ahead and piece.x ~= work.finish and not piece.is_out then room = false end
    key = ahead and after
  end
  -- Remember it for every piece on the way, until the flow changes. `false` is no way out.
  for i = #way, 1, -1 do
    room = room and math.min(room, spare[i])
    rooms[way[i]] = room
  end
  return room or nil
end

-- What it costs to lead `rate` onto a side of a piece, or nil if that can't be.
-- row: see start_way.
local function crowding(work, key, side, rate, row)
  local room = room_on(work, key, side, row and row.start)
  if not room then return nil end
  local extra = work.net[key].extra or 0
  if room >= rate - 1e-9 then return extra end
  if work.limit_to_belt or row and row.has_exit then return nil end
  if work.output_value then return extra + work.output_value * (rate - math.max(0, room)) / work.mean_rate end
  return CROWDED_COST
end

-- What it costs to lead a belt that points in `direction` into the piece at `key`.
local function joining(work, key, direction, rate, row)
  local piece = work.net[key]
  if piece.kind ~= "belt" then return nil end
  if piece.direction == direction then
    if piece.has_rear or piece.sides > 0 then return nil end
    return crowding(work, key, 1, rate, row)
  end
  if (piece.direction - direction) % 16 == 8 or not piece.has_rear then return nil end
  return crowding(work, key, (piece.direction - direction) % 16 == 4 and 2 or 1, rate, row)
end

-- Can a tunnel run here? Two that run along the same line would get mixed up, also with one
-- that was there before.
local function is_tunnel_clear(work, x, y, direction, length)
  local step = STEPS[direction]
  local is_level = step[2] == 0
  local line, from = is_level and y or x, is_level and x or y
  local to = from + (step[1] + step[2]) * length
  if from > to then from, to = to, from end
  for _, tunnel in ipairs(work.tunnels) do
    if tunnel.is_level == is_level and tunnel.line == line and tunnel.from <= to and tunnel.to >= from then return false end
  end
  local closed = is_level and work.existing.belt_lines.level or work.existing.belt_lines.upright
  if next(closed) then
    for i = 0, length do
      if closed[key_of(work, x + step[1] * i, y + step[2] * i)] then return false end
    end
  end
  return true
end

local function push(heap, node)
  local i = #heap + 1
  while i > 1 do
    local parent = math.floor(i / 2)
    if heap[parent].cost <= node.cost then break end
    heap[i], i = heap[parent], parent
  end
  heap[i] = node
end

local function pop(heap)
  local top, last = heap[1], table.remove(heap)
  local count, i = #heap, 1
  if count == 0 then return top end
  while true do
    local child = i * 2
    if child > count then break end
    if child < count and heap[child + 1].cost < heap[child].cost then child = child + 1 end
    if heap[child].cost >= last.cost then break end
    heap[i], i = heap[child], child
  end
  heap[i] = last
  return top
end

-- Does the way to a node use a tile twice? That can happen where it would have to turn back.
local function crosses_itself(work, node)
  local used, nodes = {}, work.way.nodes
  while node do
    local key = key_of(work, node.x, node.y)
    if used[key] then return true end
    used[key] = true
    if node.kind == "tunnel-out" then
      local step, from = STEPS[node.direction], nodes[node.from]
      key = key_of(work, from.x + step[1], from.y + step[2])
      if used[key] then return true end
      used[key] = true
    end
    node = nodes[node.from]
  end
  return false
end

-- What a belt on a tile costs, for the ore under it that no drill reaches yet: it takes up
-- room that a drill could use.
local function ore_cost(work, x, y)
  local key = key_of(work, x, y)
  return not work.covered[key] and work.weights[key] and work.weights[key] * ORE_COST or 0
end

-- Can the player carry on a belt that leaves at this tile?
local function is_exit_clear(work, x, y)
  return not geometry.contains(work.grid, x + 1, y) or is_free(work, x + 1, y)
end

-- Starts working out what it costs at least to get out from every tile, going backwards from
-- the exits and the belts. That tells start_way where to look, and which places aren't worth
-- a search. It leaves out what depends on the drill, so the real cost can be higher.
--
-- Once it is known, only what got cheaper is worked out again: new drills are in the way of
-- others, which makes other ways out cost more, but their belts can be joined. If a belt has
-- got too full to join, all of it is worked out again.
local function start_costs(work)
  local joins = {}
  for _, key in ipairs(work.keys) do
    local piece = work.net[key]
    for direction = 0, 12, 4 do
      local step = STEPS[direction]
      if is_open_to_belts(work, piece.x - step[1], piece.y - step[2]) then
        joins[key * 16 + direction] = joining(work, key, direction, work.least_rate)
      end
    end
  end
  for state, cost in pairs(work.costs and work.costs.joins or {}) do
    local direction = state % 16
    local piece, step = work.net[(state - direction) / 16], STEPS[direction]
    if not piece or (joins[state] or math.huge) > cost and is_open_to_belts(work, piece.x - step[1], piece.y - step[2]) then
      work.costs = nil
      break
    end
  end
  local is_new = not work.costs
  work.costs = work.costs or { heap = {}, by_state = {} }
  work.costs.joins = joins
  local heap, by_state = work.costs.heap, work.costs.by_state
  local function offer(x, y, direction, cost)
    if x <= work.finish and is_open_to_belts(work, x, y)
      and cost < (by_state[key_of(work, x, y) * 16 + direction] or math.huge) then
      push(heap, { x = x, y = y, direction = direction, cost = cost })
    end
  end
  for y = work.grid.y0, is_new and work.grid.y1 or work.grid.y0 - 1 do
    if is_exit_clear(work, work.finish, y) then offer(work.finish, y, EAST, work.prices.exit) end
  end
  for _, key in ipairs(work.keys) do
    local piece = work.net[key]
    for direction = 0, 12, 4 do
      local extra = joins[key * 16 + direction]
      local step = STEPS[direction]
      if extra then offer(piece.x - step[1], piece.y - step[2], direction, extra) end
    end
  end
  for state, value in pairs(work.values) do
    if by_state[state] then work.promised = math.max(work.promised, value - by_state[state] - work.prices.belt) end
  end
end

-- Does some of that work. It stops once no place could gain more than what is promised, by a
-- place whose way out is known. Returns true then.
local function step_costs(work)
  local heap, by_state = work.costs.heap, work.costs.by_state
  for _ = 1, COSTS_PER_STEP do
    if #heap == 0 or work.places[1].value - heap[1].cost - work.prices.belt <= work.promised then return true end
    local node = pop(heap)
    work.spent = work.spent + 1
    local state = key_of(work, node.x, node.y) * 16 + node.direction
    if node.cost < (by_state[state] or math.huge) and is_open_to_belts(work, node.x, node.y) then
      by_state[state] = node.cost
      local value = work.values[state]
      if value then work.promised = math.max(work.promised, value - node.cost - work.prices.belt) end
      local cost = node.cost + work.prices.belt + ore_cost(work, node.x, node.y)
      local function offer(x, y, direction, total)
        if is_open_to_belts(work, x, y) and x <= work.finish and total < (by_state[key_of(work, x, y) * 16 + direction] or math.huge) then
          push(heap, { x = x, y = y, direction = direction, cost = total })
        end
      end
      for direction = 0, 12, 4 do
        if (direction - node.direction) % 16 ~= 8 then
          local step = STEPS[direction]
          offer(node.x - step[1], node.y - step[2], direction, cost + (direction ~= node.direction and work.prices.turn or 0))
        end
      end
      local step = STEPS[node.direction]
      for length = 2, work.tunnel_distance or 0 do
        local x, y = node.x - step[1] * length, node.y - step[2] * length
        -- step_way comes up as soon as it can, so there is no open tile on the way.
        if length > 2 and is_open_to_belts(work, x + 2 * step[1], y + 2 * step[2]) then break end
        if is_open_to_belts(work, x, y) and is_tunnel_clear(work, x, y, node.direction, length) then
          offer(x - step[1], y - step[2], node.direction, cost + work.prices.belt + work.prices.tunnel + ore_cost(work, x, y))
        end
      end
    end
  end
  return false
end

-- Adds a node to a search. `spent` is what a way cost up to here, `cost` what the whole way
-- costs at least.
local function add_node(work, way, node)
  local left = 0
  if way.costs and not node.goal then
    local key = key_of(work, node.x, node.y)
    left = way.costs[key * 16 + node.direction] or work.freed and work.freed[key] and 0
  end
  if not left or node.spent + left > way.most then return end
  node.cost = node.spent + left - node.spent * 1e-6 -- of two that cost the same, the one further along
  push(way.heap, node)
end

-- Starts looking for the cheapest way for a belt. starts: the first tiles, each with x, y and direction.
-- rate: how much ore it carries. most: the highest cost that is any use. is_body: tiles that
-- the way can't use, by key. row: when it is for a row, with `start`, the key of the first
-- tile, and `has_exit` if it could leave by itself. It then needs a belt with enough room. With
-- `can_leave` it may leave the patch on any side.
-- costs: from step_costs, if it is known what is left from each tile.
local function start_way(work, starts, rate, most, is_body, row, costs)
  -- `nodes` are the ones that the search has gone on from. Each knows the one before it by its
  -- number, and not itself, because long chains of tables don't belong in a save.
  local way = { heap = {}, done = {}, nodes = {}, rate = rate, most = most, is_body = is_body, row = row, costs = costs }
  work.way = way
  for _, start in ipairs(starts) do
    add_node(work, way, {
      x = start.x, y = start.y, direction = start.direction, kind = "belt", spent = work.prices.belt, turned = 0, least = 0, most = 0,
    })
  end
end

-- Does some of that search. Returns true once done. Then it also returns the nodes of the way
-- from the last to the first, and its cost, or nil if there is none.
local function step_way(work)
  local way = work.way
  local heap, done, nodes, is_body, row = way.heap, way.done, way.nodes, way.is_body, way.row
  local node_work = row and row.can_leave and LEAD_WORK or WAY_WORK
  for _ = 1, NODES_PER_STEP do
    if #heap == 0 then break end
    local node = pop(heap)
    work.aside = work.aside + node_work
    if node.goal then
      work.way = nil
      local list, cost = {}, node.spent
      while node do
        list[#list + 1] = node
        node = nodes[node.from]
      end
      return true, list, cost
    end
    local key = key_of(work, node.x, node.y)
    local state = key * 16 + node.direction
    -- A way has to turn three quarters around, all told, before it can meet itself.
    if not done[state] and not (node.most - node.least >= 3 and crosses_itself(work, node)) then
      done[state] = true
      work.spent = work.spent + 1
      nodes[#nodes + 1] = node
      local number, step = #nodes, STEPS[node.direction]
      local function offer(x, y, direction, kind, cost, goal)
        if not goal and done[key_of(work, x, y) * 16 + direction] then return end
        local turned = node.turned + ((direction - node.direction + 4) % 16 - 4) / 4
        add_node(work, way, {
          x = x, y = y, direction = direction, kind = kind, spent = cost, from = number, goal = goal,
          turned = turned, least = math.min(node.least, turned), most = math.max(node.most, turned),
        })
      end
      local x, y = node.x + step[1], node.y + step[2]
      local ahead = geometry.contains(work.grid, x, y) and work.net[key_of(work, x, y)]
      if ahead then
        local extra = joining(work, key_of(work, x, y), node.direction, way.rate, row)
        if extra then offer(x, y, node.direction, "join", node.spent + extra, true) end
      elseif row and row.can_leave then
        if not geometry.contains(work.grid, x, y) then offer(x, y, node.direction, "out", node.spent + work.prices.exit, true) end
      elseif node.x == work.finish and node.direction == EAST and not (row and row.has_exit) then
        if is_exit_clear(work, node.x, y) then offer(x, y, node.direction, "exit", node.spent + work.prices.exit, true) end
      end
      local function is_open(tx, ty)
        return (tx <= work.finish or row and row.can_leave) and is_open_to_belts(work, tx, ty) and not is_body[key_of(work, tx, ty)]
      end
      if is_open(x, y) then
        for direction = 0, 12, 4 do
          if (direction - node.direction) % 16 ~= 8 then
            offer(x, y, direction, "belt", node.spent + work.prices.belt + ore_cost(work, x, y) + (direction ~= node.direction and work.prices.turn or 0))
          end
        end
        for length = 2, work.tunnel_distance or 0 do
          local tx, ty = x + step[1] * length, y + step[2] * length
          if is_open(tx, ty) and is_tunnel_clear(work, x, y, node.direction, length) then
            offer(tx, ty, node.direction, "tunnel-out", node.spent + 2 * work.prices.belt + work.prices.tunnel + ore_cost(work, x, y) + ore_cost(work, tx, ty))
            break
          end
        end
      end
    end
  end
  if #heap > 0 then return false end
  work.way = nil
  return true
end

local function add_piece(work, x, y, kind, direction, exit)
  local key = key_of(work, x, y)
  work.net[key] = { x = x, y = y, kind = kind, direction = direction, exit = exit, is_new = true }
  close(work, x, y)
end

-- Lays the belt that step_way found.
local function lay(work, list)
  if list[1].kind == "exit" and geometry.contains(work.grid, list[1].x, list[1].y) then
    close(work, list[1].x, list[1].y)
  end
  for i = 2, #list do
    local node = list[i]
    local there = work.net[key_of(work, node.x, node.y)]
    -- A row can start its new way where a tunnel of the old one comes up.
    if not (there and there.kind == "tunnel-out") then add_piece(work, node.x, node.y, node.kind, node.direction) end
    if node.kind == "tunnel-out" then
      local step, from = STEPS[node.direction], list[i + 1]
      local x, y = from.x + step[1], from.y + step[2]
      add_piece(work, x, y, "tunnel-in", node.direction, key_of(work, node.x, node.y))
      local is_level = step[2] == 0
      work.tunnels[#work.tunnels + 1] = {
        is_level = is_level, line = is_level and y or x,
        from = is_level and math.min(x, node.x) or math.min(y, node.y),
        to = is_level and math.max(x, node.x) or math.max(y, node.y),
      }
    end
  end
end

-- Marks the ore that a drill reaches.
local function cover(work, drill)
  local first, last, width = work.reach_first, work.reach_last, work.grid.width
  local base = key_of(work, drill.x, drill.y)
  for dy = first, last do
    for dx = first, last do
      local key = base + dy * width + dx
      local weight = not work.covered[key] and work.place_at and work.weights[key]
      work.covered[key] = true
      -- It is worth nothing to the other places that reach it any more.
      for py = weight and key - last * width or 1, weight and key - first * width or 0, width do
        for near = py - last, py - first do
          local place = work.place_at[near]
          if place then place.value = place.value - weight end
        end
      end
    end
  end
end

-- Takes up the belt past a tile. Returns what put_back needs, or nil if others use that belt.
local function take_up(work, row, start)
  local removed = { keys = {}, pieces = {}, tunnels = work.tunnels }
  local key = next_key(work, work.net[start])
  while key and work.net[key] do
    local piece = work.net[key]
    if piece.is_new or piece.sides > 0 then return nil end
    removed.keys[#removed.keys + 1], removed.pieces[#removed.pieces + 1] = key, piece
    key = next_key(work, piece)
  end
  for _, piece_key in ipairs(removed.keys) do
    work.net[piece_key], work.taken[piece_key], work.freed[piece_key] = nil, nil, true
  end
  work.tunnels = {}
  for _, tunnel in ipairs(removed.tunnels) do
    if not (tunnel.is_level and tunnel.line == row.y and tunnel.from >= row.last) then
      work.tunnels[#work.tunnels + 1] = tunnel
    end
  end
  return removed
end

local function put_back(work, removed)
  work.tunnels = removed.tunnels
  for i, key in ipairs(removed.keys) do work.net[key], work.taken[key] = removed.pieces[i], true end
end

-- Starts looking for a new way for a row from its last drill on.
local function lead_row(work, row, start, most)
  local starts = { { x = row.last, y = row.y, direction = EAST } }
  if row.first == row.last then starts[2] = { x = row.last, y = row.y, direction = 12 } end
  work.freed[start] = true
  start_way(work, starts, row.rate, most, {}, { start = start, has_exit = row.has_exit }, work.costs and work.costs.by_state)
end

-- Takes out the drills that drop onto the last tile of a row, and what else they used.
local function drop_last(work, row)
  local kept, size = {}, work.size
  local last = -math.huge
  for _, drill in ipairs(row.drills) do
    if drill.out == row.last then
      for y = drill.y, drill.y + size - 1 do
        for x = drill.x, drill.x + size - 1 do
          local key = key_of(work, x, y)
          work.taken[key], work.freed[key] = nil, true
          if work.opened then work.opened[#work.opened + 1] = { x, y } end
        end
      end
      row.dropped[drill], row.rate = true, row.rate - drill.rate
    else
      kept[#kept + 1] = drill
      last = math.max(last, drill.out)
    end
  end
  row.drills = kept
  -- Take up the belt back to the drill before.
  local tunnels = {}
  for _, tunnel in ipairs(work.tunnels) do
    if not (tunnel.is_level and tunnel.line == row.y and tunnel.from >= last) then tunnels[#tunnels + 1] = tunnel end
  end
  work.tunnels = tunnels
  for x = math.max(last + 1, row.first), row.last do
    local key = key_of(work, x, row.y)
    local piece = work.net[key]
    if piece and not piece.is_new then
      work.net[key], work.taken[key], work.freed[key] = nil, nil, true
      if work.opened then work.opened[#work.opened + 1] = { x, row.y } end
    end
  end
  row.last = last
end

local function list_rows(work)
  local rows, by_y = {}, {}
  for _, drill in ipairs(work.drills) do
    local x, y = drop_tile(work, drill.x, drill.y, drill.facing)
    local row = by_y[y]
    if not row then
      row = { y = y, first = x, last = x, rate = 0, drills = {}, dropped = {} }
      by_y[y], rows[#rows + 1] = row, row
    end
    row.first, row.last, row.rate = math.min(row.first, x), math.max(row.last, x), row.rate + drill.rate
    row.drills[#row.drills + 1] = drill
    drill.out = x
  end
  for _, row in ipairs(rows) do
    local piece = work.net[key_of(work, row.last, row.y)]
    while work.net[next_key(work, piece)] do piece = work.net[next_key(work, piece)] end
    row.has_exit = piece.x == work.finish
  end
  table.sort(rows, function(a, b) return a.y < b.y end)
  return rows
end

local function start_rows(work)
  local rows = list_rows(work)
  work.freed = {}
  for _, row in ipairs(rows) do
    if not row.has_exit then take_up(work, row, key_of(work, row.last, row.y)) end
  end
  work.rows, work.row_index, work.are_costs_known = rows, 1, true
end

-- Puts the drills that were taken out of a row out of the list, once it has a way out.
local function finish_lead(work, row)
  local kept = {}
  for _, drill in ipairs(work.drills) do
    if not row.dropped[drill] then kept[#kept + 1] = drill end
  end
  work.drills = kept
  find_flow(work)
end

-- Works out the ways out from every tile, for any amount of ore, up to the longest way that a
-- row may take. Only worth it if the searches for them take long without it.
local function find_ways(work, row)
  -- Tiles that get free after this. Nothing is known about those.
  work.freed = {}
  work.places, work.values, work.promised, work.least_rate = { { value = ROW_MOST + work.prices.belt } }, {}, 0, 0
  finish_lead(work, row)
  start_costs(work)
  work.are_costs_known = false
end

-- A row has a new belt, which others can join.
local function update_ways(work)
  if not work.costs then return end
  start_costs(work)
  work.are_costs_known = false
end

-- Starts looking for a way to join a row with only a drill or two to another belt. Returns
-- false if that can't be.
local function start_join(work, row)
  local start = key_of(work, row.last, row.y)
  local removed = take_up(work, row, start)
  if not removed then return false end
  if #removed.keys == 0 then
    put_back(work, removed)
    return false
  end
  work.removed = removed
  lead_row(work, row, start, (#removed.keys + 1) * work.prices.belt + JOIN_GAIN)
  return true
end

-- Works on one row. First come the rows that end before the exits, which are led around what
-- is in the way. Where there is no way from the last drill, that is taken out. Then come the
-- ones to join, if that is worth it. Returns true once all are done.
local function step_rows(work)
  if not work.are_costs_known then
    work.are_costs_known = step_costs(work)
    return false
  end
  local count = #work.rows
  local row, is_leading = work.rows[(work.row_index - 1) % count + 1], work.row_index <= count
  if work.way then
    local is_done, list = step_way(work)
    if not is_done then return false end
    if list then lay(work, list) end
    if not is_leading then
      if not list then put_back(work, work.removed) end
      work.removed = nil
      find_flow(work)
      if list then update_ways(work) end
    elseif list then
      finish_lead(work, row)
      update_ways(work)
    else
      drop_last(work, row)
      if not work.costs and work.spent > MANY_SEARCHED then find_ways(work, row) end
      return false
    end
  elseif is_leading and not row.has_exit then
    if #row.drills > 0 then
      lead_row(work, row, key_of(work, row.last, row.y), ROW_MOST)
      return false
    end
    finish_lead(work, row)
  elseif not is_leading and row.has_exit and #row.drills <= FEW_DRILLS and start_join(work, row) then
    return false
  end
  work.row_index = work.row_index + 1
  if work.row_index <= 2 * count then return false end
  work.rows, work.freed, work.places, work.values, work.costs, work.covered = nil, nil, nil, nil, nil, {}
  for _, drill in ipairs(work.drills) do cover(work, drill) end
  return true
end

-- Where a drill at a place would drop its ore. Returns the key of the tile, what it
-- costs to drop onto the belt there if that can be, and whether a new belt could start there.
local function find_drop(work, place, facing)
  local x, y = drop_tile(work, place.x, place.y, facing)
  if x > work.finish or not geometry.contains(work.grid, x, y) then return nil end
  local key = key_of(work, x, y)
  local piece = work.net[key]
  if not piece then return key, nil, is_open_to_belts(work, x, y) end
  if work.output_value and piece.kind == "belt" and piece.direction == facing and not piece.has_rear and piece.sides == 0 then
    return key, crowding(work, key, 2, place.rate) -- from behind, onto the start of a belt
  end
  if piece.kind ~= "belt" or (piece.direction - facing) % 8 ~= 4 or not piece.has_rear and piece.sides > 0 then return nil end
  return key, crowding(work, key, (facing - piece.direction) % 16 == 4 and 1 or 2, place.rate)
end

-- Looks for places where a drill would reach new ore, a few rows of tiles at a time. Returns
-- true once all are found. From then on, `close` and `cover` keep them up to date: more belts
-- and drills only ever make a place worse.
local function step_scan(work)
  local grid, size, first, last = work.grid, work.size, work.reach_first, work.reach_last
  local scan = work.scan
  if not scan then
    local open = {}
    for key, weight in pairs(work.weights) do
      if not work.covered[key] then open[key] = weight end
    end
    work.scan = { y = grid.y0, open_sums = geometry.sum_table(grid, open) }
    work.spent = work.spent + math.floor(grid.width * grid.height / 8)
    return false
  end
  if not scan.taken_sums then
    local taken = {}
    for key in pairs(work.taken) do taken[key] = 1 end
    for key in pairs(work.blocked) do taken[key] = 1 end
    scan.taken_sums = geometry.sum_table(grid, taken)
    work.spent = work.spent + math.floor(grid.width * grid.height / 8)
    return false
  end
  local bottom = grid.y1 - size + 1
  for y = scan.y, math.min(bottom, scan.y + math.floor(TILES_PER_SCAN / grid.width)) do
    for x = grid.x0, math.min(work.finish, grid.x1) - size + 1 do
      local value = geometry.sum(grid, scan.open_sums, x + first, y + first, x + last, y + last) - work.drill_cost + (work.output_value or 0)
      if value > 0 and geometry.sum(grid, scan.taken_sums, x, y, x + size - 1, y + size - 1) == 0
        and geometry.sum(grid, work.foreign_sums, x + first, y + first, x + last, y + last) == 0 then
        local tiles = geometry.sum(grid, work.wanted_sums, x + first, y + first, x + last, y + last)
        if tiles >= work.min_tiles then
          local time = geometry.sum(grid, work.time_sums, x + first, y + first, x + last, y + last) / tiles
          local place = { x = x, y = y, value = value, tiles = tiles, time = time, rate = work.speed / time }
          work.all_places[#work.all_places + 1], work.place_at[key_of(work, x, y)] = place, place
        end
      end
    end
    scan.y = y + 1
  end
  work.spent = work.spent + math.floor(TILES_PER_SCAN / 4)
  if scan.y <= bottom then return false end
  work.scan = nil
  return true
end

-- Puts the places that are still any use in order, the best first.
local function sort_places(work)
  local list, longest = {}, 0
  for _, place in ipairs(work.all_places) do
    if place.value > 0 then
      list[#list + 1] = place
      longest = math.max(longest, place.time)
    end
  end
  table.sort(list, function(a, b)
    if a.value ~= b.value then return a.value > b.value end
    if a.y ~= b.y then return a.y < b.y end
    return a.x < b.x
  end)
  work.all_places = {}
  for i, place in ipairs(list) do work.all_places[i] = place end
  work.places, work.index, work.best, work.are_costs_known = list, 1, nil, false
  work.least_rate = work.speed / longest
  -- The value of the best place that could start a belt, by the state it starts in.
  work.values, work.promised, work.valued = {}, 0, 0
  work.spent = work.spent + #list
end

-- Works out `values` for some of the places. Returns true once done.
local function step_values(work)
  local stop = math.min(#work.places, work.valued + PLACES_PER_STEP)
  for i = work.valued + 1, stop do
    local place = work.places[i]
    for facing = NORTH, 12, 4 do
      local key, cost, can_start = find_drop(work, place, facing)
      if cost then work.promised = math.max(work.promised, place.value - cost) end
      if can_start then
        for side = 4, 12, 8 do
          local state = key * 16 + (facing + side) % 16
          work.values[state] = math.max(work.values[state] or 0, place.value)
        end
      end
    end
  end
  work.aside = work.aside + VALUE_WORK * (stop - work.valued)
  work.valued, work.spent = stop, work.spent + PLACES_PER_STEP
  return stop == #work.places
end

-- Starts looking for the best way to serve one place.
local function start_trial(work, place)
  local size, body = work.size, {}
  for y = place.y, place.y + size - 1 do
    for x = place.x, place.x + size - 1 do body[key_of(work, x, y)] = true end
  end
  work.trial = { place = place, body = body, facing = NORTH }
end

-- Does some of that. Returns true once all ways to turn the drill are tried.
local function step_trial(work)
  local trial = work.trial
  local place, body = trial.place, trial.body
  while trial.facing <= 12 do
    local facing, gain = trial.facing, work.best and work.best.gain or 0
    local _, cost, list
    if not work.way then
      local can_start
      _, cost, can_start = find_drop(work, place, facing)
      if can_start then
        local x, y = drop_tile(work, place.x, place.y, facing)
        local starts = {
          { x = x, y = y, direction = (facing + 4) % 16 }, { x = x, y = y, direction = (facing + 12) % 16 },
        }
        start_way(work, starts, place.rate, place.value - gain - LEAST_GAIN, body, nil, work.costs.by_state)
      end
    end
    if work.way then
      local is_done
      is_done, list, cost = step_way(work)
      if not is_done then return false end
    end
    if cost and place.value - cost > gain + LEAST_GAIN then
      work.best = {
        gain = place.value - cost, way = list, body = body,
        drill = {
          x = place.x, y = place.y, facing = facing, rate = place.rate, tiles = place.tiles, is_new = true,
          lane = 0, side = 1, -- in no row of the pattern
        },
      }
    end
    trial.facing = facing + 4
  end
  work.trial = nil
  return true
end

-- Lays belts along the ways that the player can lead them on, so that others can join them there.
-- pockets.result leaves out what nothing needed.
local function lay_ways(work)
  local lists = {}
  for _, way in ipairs(work.ways) do
    local list, before = {}, work.net[key_of(work, way.x, way.y)]
    local function add(x, y, kind, direction, exit)
      local key = key_of(work, x, y)
      work.net[key] = { x = x, y = y, kind = kind, direction = direction, exit = exit }
      work.taken[key], list[#list + 1] = true, key
    end
    for i, tile in ipairs(way) do
      if tile.passed then
        local step = STEPS[tile.direction]
        local x, y = tile.x - step[1] * (tile.passed + 1), tile.y - step[2] * (tile.passed + 1)
        add(x, y, "tunnel-in", tile.direction, key_of(work, tile.x, tile.y))
        local is_level = step[2] == 0
        work.tunnels[#work.tunnels + 1] = {
          is_level = is_level, line = is_level and y or x,
          from = is_level and math.min(x, tile.x) or math.min(y, tile.y),
          to = is_level and math.max(x, tile.x) or math.max(y, tile.y),
        }
        add(tile.x, tile.y, "tunnel-out", tile.direction)
      else
        local after, direction = way[i + 1], tile.direction
        if after then
          local dx, dy = after.x - tile.x, after.y - tile.y
          direction = dx > 0 and EAST or dx < 0 and 12 or dy > 0 and 8 or NORTH
        end
        add(tile.x, tile.y, "belt", direction)
      end
    end
    if #list > 0 then work.net[list[#list]].is_out = true else before.is_out = true end
    lists[#lists + 1] = list
  end
  work.ways = lists
end

-- options: size, output_x, reach_first, reach_last, min_tiles, speed, capacity (of one side of
-- a belt), tunnel_distance, limit_to_belt, goal. field: see new_field in planner/layout.lua.
-- drills: each with x, y, facing and rate. pieces: the belts, which flow east if they have no
-- direction. taken: the tiles in use, by key; this changes it.
--
-- The Auto layout has more options. output_value: what the output of a drill is worth, so that
-- drills also get added for that. prices: like PRICES. drill_cost. are_rows_led: leave the rows
-- as they are. leads: the belts that have no way out yet, each with its row y, and the `id` that
-- its drills have as `lane`. has_only_leads: stop after those. mean_rate: of a drill.
-- finish: the first column where belts may leave. ways: how the player can lead the belts on, a
-- list of tiles for each, see planner/ways.lua, with the x and y of the belt end.
function pockets.start(options, field, drills, pieces, taken)
  local work = {
    grid = field.grid, blocked = field.blocked, existing = field.existing, wanted_sums = field.wanted_sums,
    foreign_sums = field.foreign_sums, time_sums = field.time_sums, taken = taken,
    net = {}, tunnels = {}, drills = {}, covered = {}, weights = {}, spent = 0, aside = 0, added = 0,
    drill_cost = DRILL_COST[options.goal], prices = PRICES,
  }
  for name, value in pairs(options) do work[name] = value end
  work.finish = work.finish or -math.huge
  local entrance
  for _, piece in ipairs(pieces) do
    local key = key_of(work, piece.x, piece.y)
    work.net[key] = { x = piece.x, y = piece.y, kind = piece.kind, direction = piece.direction or EAST }
    work.finish = math.max(work.finish, piece.x)
    if piece.kind == "tunnel-in" then
      entrance = work.net[key]
    elseif piece.kind == "tunnel-out" then
      entrance.exit = key
      work.tunnels[#work.tunnels + 1] = { is_level = true, line = piece.y, from = entrance.x, to = piece.x }
    end
  end
  if work.ways then lay_ways(work) end
  local total, count = 0, 0
  for _, amount in pairs(field.amounts) do total, count = total + amount, count + 1 end
  for key, amount in pairs(field.amounts) do work.weights[key] = 0.5 + 0.5 * amount * count / total end
  for i, drill in ipairs(drills) do
    work.drills[i] = drill
    cover(work, drill)
  end
  find_flow(work)
  return work
end

-- The drills on the belt of one of the `leads`, like a row in list_rows.
local function row_of_lead(work, lead)
  local row = { y = lead.y, first = math.huge, last = -math.huge, rate = 0, drills = {}, dropped = {} }
  for _, drill in ipairs(work.drills) do
    if drill.lane == lead.id then
      row.drills[#row.drills + 1] = drill
      drill.out = drop_tile(work, drill.x, drill.y, drill.facing)
      row.first, row.last, row.rate = math.min(row.first, drill.out), math.max(row.last, drill.out), row.rate + drill.rate
    end
  end
  return row
end

-- Where the way of a lead can start.
local function starts_of(row)
  local starts = { { x = row.last, y = row.y, direction = EAST } }
  if row.first == row.last then starts[2] = { x = row.last, y = row.y, direction = 12 } end
  return starts
end

local function start_lead(work, row)
  local most = 0
  for _, drill in ipairs(row.drills) do
    most = most + work.output_value * drill.rate / work.mean_rate + ORE_OF_LEAD * drill.tiles
  end
  start_way(work, starts_of(row), row.rate, most, {}, { start = key_of(work, row.last, row.y), can_leave = true })
end

-- Finds the tiles that a way out can lead over, going backwards from the edge and from the belts
-- that have one. It is quick and allows too much: it tells which leads have no way for sure.
-- When it starts again, it goes on from the tiles that got free. Returns true once done.
local function spread(work)
  local grid, reach = work.grid, work.tunnel_distance or 1
  local seen, queue, is_new = work.is_near, work.near_queue or {}, not work.near_queue
  local function add(x, y)
    local is_open, key = is_open_to_belts(work, x, y)
    if is_open and not seen[key] then
      seen[key] = true
      queue[#queue + 1] = { x, y }
    end
    return is_open
  end
  if not seen then
    seen = {}
    work.is_near = seen
    for x = grid.x0, grid.x1 do
      add(x, grid.y0)
      add(x, grid.y1)
    end
    for y = grid.y0, grid.y1 do
      add(grid.x0, y)
      add(grid.x1, y)
    end
  end
  for _, key in ipairs(is_new and work.keys or {}) do
    local piece = work.net[key]
    if piece.kind == "belt" and not work.is_joinable[key] and room_on(work, key, 1) then
      work.is_joinable[key] = true
      for _, step in pairs(STEPS) do add(piece.x + step[1], piece.y + step[2]) end
    end
  end
  for _, tile in ipairs(work.opened) do
    for _, step in pairs(STEPS) do
      for length = 1, reach do
        local x, y = tile[1] + step[1] * length, tile[2] + step[2] * length
        if geometry.contains(grid, x, y) and seen[key_of(work, x, y)] then add(tile[1], tile[2]) end
      end
    end
    if tile[1] == grid.x0 or tile[1] == grid.x1 or tile[2] == grid.y0 or tile[2] == grid.y1 then add(tile[1], tile[2]) end
    for _, step in pairs(STEPS) do
      local x, y = tile[1] + step[1], tile[2] + step[2]
      if geometry.contains(grid, x, y) and work.is_joinable[key_of(work, x, y)] then add(tile[1], tile[2]) end
    end
  end
  work.opened, work.near_queue = {}, queue
  local head = work.near_head or 1
  local stop = head + NEAR_PER_STEP
  work.spent = work.spent + NEAR_PER_STEP
  while queue[head] and head < stop do
    local x, y = queue[head][1], queue[head][2]
    head = head + 1
    for _, step in pairs(STEPS) do
      -- What is past an open tile gets found from there.
      for length = 1, reach do
        if add(x + step[1] * length, y + step[2] * length) then break end
      end
    end
  end
  work.near_head = head
  if queue[head] then return false end
  work.near_queue, work.near_head, work.is_near_known = nil, nil, true
  return true
end

-- Could there be a way out for a lead?
local function has_hope(work, row)
  for _, start in ipairs(starts_of(row)) do
    local step = STEPS[start.direction]
    local x, y = start.x + step[1], start.y + step[2]
    if not geometry.contains(work.grid, x, y) then return true end
    local key = key_of(work, x, y)
    if work.is_near[key] or work.is_joinable[key] then return true end
  end
  return false
end

-- Lays the way that was found for a lead. If it leaves the patch, the player lays the rest, from
-- where nothing joins it any more.
local function lay_lead(work, row, list)
  work.net[key_of(work, row.last, row.y)].is_waiting = nil
  lay(work, list)
  if list[1].kind ~= "out" then return end
  local way, start = {}, key_of(work, row.last, row.y)
  local key = next_key(work, work.net[start])
  while key and work.net[key] do
    way[#way + 1] = key
    key = next_key(work, work.net[key])
  end
  work.net[way[#way] or start].is_out = true
  work.ways[#work.ways + 1] = way
end

-- Marks where the belts of the `leads` end for now, so that no other belt counts on them.
local function mark_ends(work)
  for _, lead in ipairs(work.leads) do work.net[key_of(work, lead.row.last, lead.row.y)].is_waiting = true end
end

-- Finds ways out for the `leads`, one after the other. Each new belt can help the others, which
-- can join it. If none of them finds a way any more, each loses its last drill, to make room.
-- Returns true once no belt is left.
local function step_leads(work)
  local leads = work.leads
  if #leads == 0 then return true end
  if not work.lead_index then
    work.lead_index, work.freed, work.opened, work.is_joinable = 1, {}, {}, {}
    for _, lead in ipairs(leads) do lead.row = row_of_lead(work, lead) end
    mark_ends(work)
  end
  if not work.is_near_known then
    spread(work)
    return false
  end
  local lead = leads[work.lead_index]
  if lead then
    if not work.way then
      if not has_hope(work, lead.row) then
        work.lead_index = work.lead_index + 1
        return false
      end
      start_lead(work, lead.row)
    end
    local is_done, list = step_way(work)
    if not is_done then return false end
    if list then
      lay_lead(work, lead.row, list)
      table.remove(leads, work.lead_index)
      work.has_led = true
      find_flow(work)
      work.is_near_known = false
    else
      work.lead_index = work.lead_index + 1
    end
    return false
  end
  if not work.has_led then
    local dropped = {}
    for i = #leads, 1, -1 do
      local row = leads[i].row
      drop_last(work, row)
      for drill in pairs(row.dropped) do dropped[drill] = true end
      if #row.drills == 0 then table.remove(leads, i) end
    end
    pockets.remove(work, dropped)
    mark_ends(work)
    work.is_shorter, work.is_near_known = true, false
  end
  work.lead_index, work.has_led = 1, false
  return false
end

-- Does one piece of work. Returns true once all is done.
function pockets.step(work)
  if work.leads then
    if step_leads(work) then
      work.leads, work.covered = nil, {}
      for _, drill in ipairs(work.drills) do cover(work, drill) end
    end
    return #work.drills == 0 or not work.leads and work.has_only_leads or false
  end
  if not work.are_rows_led then
    if not work.rows then start_rows(work) else work.are_rows_led = step_rows(work) end
    return false
  end
  if not work.place_at then
    work.all_places, work.place_at = {}, {}
    work.is_scanning = true
  end
  if work.is_scanning then
    work.is_scanning = not step_scan(work)
    return false
  end
  if not work.places then
    sort_places(work)
    return #work.places == 0
  end
  if work.valued < #work.places then
    if step_values(work) then start_costs(work) end
    return false
  end
  if not work.are_costs_known then
    work.are_costs_known = step_costs(work)
    return false
  end
  if work.trial then
    step_trial(work)
    return false
  end
  local place = work.places[work.index]
  if place and place.value > (work.best and work.best.gain or 0) then
    work.index = work.index + 1
    start_trial(work, place)
    step_trial(work)
    return false
  end
  local best = work.best
  if work.promised > (best and best.gain or 0) + LEAST_GAIN and #work.costs.heap > 0 then
    -- The place that promised the most can't keep it, so look further out.
    work.promised, work.index, work.are_costs_known = best and best.gain or 0, 1, false
    work.values = {}
    return false
  end
  if not best or work.added >= MAX_DRILLS then return true end
  local size = work.size
  for y = best.drill.y, best.drill.y + size - 1 do
    for x = best.drill.x, best.drill.x + size - 1 do close(work, x, y) end
  end
  if best.way then lay(work, best.way) end
  work.drills[#work.drills + 1] = best.drill
  work.added = work.added + 1
  cover(work, best.drill)
  find_flow(work)
  work.places = nil
  return false
end

-- Takes out new drills, and the belts that carry nothing without them. lost: a set of drills.
function pockets.remove(work, lost)
  local kept = {}
  for _, drill in ipairs(work.drills) do
    if not lost[drill] then kept[#kept + 1] = drill end
  end
  work.drills = kept
  find_flow(work)
  for _, key in ipairs(work.keys) do
    if work.net[key].wanted == 0 then work.net[key] = nil end
  end
  find_flow(work)
end

-- Takes out the drills whose ore leaves at some of the belt ends. ends: a set of geometry.key.
function pockets.remove_ends(work, ends)
  local lost, leads_there = {}, {}
  for _, drill in ipairs(work.drills) do
    local key, passed, is_lost = key_of(work, drop_tile(work, drill.x, drill.y, drill.facing)), {}, false
    while key and work.net[key] do
      if leads_there[key] ~= nil then
        is_lost = leads_there[key]
        break
      end
      passed[#passed + 1] = key
      is_lost = is_lost or ends[key] or false
      key = next_key(work, work.net[key])
    end
    for _, before in ipairs(passed) do leads_there[before] = is_lost end
    lost[drill] = is_lost or nil
  end
  pockets.remove(work, lost)
end

-- Marks each drill with the `exit` where its ore leaves: the same number for the same side of the
-- same belt end.
local function mark_exits(work)
  local net, exits = work.net, {}
  for _, drill in ipairs(work.drills) do
    local key = key_of(work, drop_tile(work, drill.x, drill.y, drill.facing))
    local id = key * 2 + side_of(drill, net[key]) - 1
    local way = {}
    while not exits[id] do
      way[#way + 1] = id
      local side = id % 2
      local piece = net[(id - side) / 2]
      local after = next_key(work, piece)
      local ahead = net[after]
      if not ahead then break end
      if ahead.direction ~= piece.direction and (ahead.has_rear or ahead.sides > 1) then
        side = (ahead.direction - piece.direction) % 16 == 4 and 1 or 0
      end
      id = after * 2 + side
    end
    id = exits[id] or id
    for _, before in ipairs(way) do exits[before] = id end
    drill.exit = id
  end
end

-- Returns the drills, the pieces of belt, and the numbers about the belts. Returns nil if no
-- drill is left, or if one would drop onto a turn.
function pockets.result(work)
  if #work.drills == 0 then return nil end
  local unused = {}
  for _, way in ipairs(work.ways or {}) do
    for i = way.used + 1, #way do unused[way[i]] = true end
  end
  mark_exits(work)
  local pieces, stats = {}, { belts = 0, full_belts = 0, saturated_belts = 0, output = 0, potential_output = 0 }
  for _, key in ipairs(work.keys) do
    local piece = work.net[key]
    if piece and not unused[key] then
      if piece.drops and piece.sides > 0 and not piece.has_rear then return nil end
      local from -- the side that a turn comes from
      if piece.kind == "belt" and not piece.has_rear and piece.sides == 1 then
        for direction = 0, 12, 4 do
          local step = STEPS[direction]
          local behind = work.net[key_of(work, piece.x - step[1], piece.y - step[2])]
          if behind and behind.direction == direction and next_key(work, behind) == key then from = (direction + 8) % 16 end
        end
      end
      pieces[#pieces + 1] = { x = piece.x, y = piece.y, kind = piece.kind, direction = piece.direction, from = from }
      local after = next_key(work, piece)
      if not work.net[after] or unused[after] then
        local output = piece.load[1] + piece.load[2]
        stats.belts, stats.output = stats.belts + 1, stats.output + output
        stats.potential_output = stats.potential_output + piece.wanted
        if output >= 2 * work.capacity - 1e-9 then stats.full_belts = stats.full_belts + 1 end
        if piece.wanted > output + 1e-9 then stats.saturated_belts = stats.saturated_belts + 1 end
      end
    end
  end
  stats.belt_use = stats.output / (stats.belts * work.capacity * 2)
  return work.drills, pieces, stats
end

return pockets
