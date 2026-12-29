-- Checks that the player can carry on every belt of a plan: that a belt, underground ones
-- included, can be led from each end out of the patch, for all ends together, without taking
-- away anything.
--
-- It looks for the shortest way for one end after the other, each around the ways before it. If
-- an end finds none, that one goes first the next time. An end that finds none even without the
-- others has no way.
--
-- Call start once, then step until it returns true. The work in between is plain data.

local geometry = require("planner.geometry")

local ways = {}

local STEPS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }

local EAST = 4
local TUNNEL_COST = 4 -- in tiles of belt
local DRILL_COST = 15 -- for each tile of a drill that has to go
local MOST_TRIES, MOST_TRIES_THROUGH = 12, 2 -- the second one is for ways that may go through drills
local NODES_PER_STEP = 200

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

-- grid: from planner/geometry.lua. ends: the belt ends, each with x, y and direction. Without a
-- direction, the way may go anywhere from there. closed:
-- a list of sets of tiles that no belt may lie on, by geometry.key. lines: a list of
-- { level, upright }, the tiles that no underground belt may pass along that line. longest:
-- how many tiles an underground belt can pass, 0 if there is none. in_drills: tiles that a way may
-- take too, but only if there is no short one without them. nil for none.
function ways.start(grid, ends, closed, lines, longest, in_drills)
  local work = {
    grid = grid, ends = ends, closed = closed, lines = lines, longest = longest, spent = 0, tries = 1,
    in_drills = in_drills or {},
    order = {}, index = 1, found = {}, used = {}, used_level = {}, used_upright = {}, lost = {}, is_shut = {}, count = 0, length = 0,
  }
  local away = {}
  for i, belt in ipairs(ends) do
    work.order[i] = i
    away[i] = math.min(belt.x - grid.x0, grid.x1 - belt.x, belt.y - grid.y0, grid.y1 - belt.y)
  end
  table.sort(work.order, function(a, b)
    if away[a] ~= away[b] then return away[a] < away[b] end
    return a < b
  end)
  return work
end

-- What finished pieces of belt mean for the ways: `ends`, the belt ends, and `lines`, the tiles
-- that their underground belts pass. A piece without a direction flows east.
function ways.read(grid, pieces)
  local there, ends, lines = {}, {}, { level = {}, upright = {} }
  for _, piece in ipairs(pieces) do there[geometry.key(grid, piece.x, piece.y)] = piece end
  for _, piece in ipairs(pieces) do
    local direction = piece.direction or EAST
    local step, x, y = STEPS[direction], piece.x, piece.y
    if piece.kind == "tunnel-in" then
      local line = step[2] == 0 and lines.level or lines.upright
      line[geometry.key(grid, x, y)] = true
      local other
      repeat
        x, y = x + step[1], y + step[2]
        if not geometry.contains(grid, x, y) then error("an underground belt has no exit") end
        local key = geometry.key(grid, x, y)
        line[key], other = true, there[key]
      until other and other.kind == "tunnel-out" and (other.direction or EAST) == direction
    else
      x, y = x + step[1], y + step[2]
      if not geometry.contains(grid, x, y) or not there[geometry.key(grid, x, y)] then
        ends[#ends + 1] = { x = piece.x, y = piece.y, direction = direction }
      end
    end
  end
  return ends, lines
end

-- These run so often that they do without the functions of planner/geometry.lua.
local function is_open(work, x, y)
  local grid = work.grid
  if x < grid.x0 or x > grid.x1 or y < grid.y0 or y > grid.y1 then return false end
  local key, closed = (y - grid.y0) * grid.width + x - grid.x0 + 1, work.closed
  if work.used[key] then return false end
  for i = 1, #closed do
    if closed[i][key] then return false end
  end
  return true
end

local function is_line_open(work, x, y, direction)
  local grid = work.grid
  if x < grid.x0 or x > grid.x1 or y < grid.y0 or y > grid.y1 then return false end
  local key, is_level, lines = (y - grid.y0) * grid.width + x - grid.x0 + 1, direction % 8 == 4, work.lines
  if (is_level and work.used_level or work.used_upright)[key] then return false end
  for i = 1, #lines do
    if (is_level and lines[i].level or lines[i].upright)[key] then return false end
  end
  return true
end

local function add_node(work, search, x, y, direction, spent, from, passed)
  local grid = work.grid
  local state = geometry.key(grid, x, y) * 5 + (direction and direction / 4 + 1 or 0)
  if search.done[state] then return end
  -- Many ways lead to the same tile. Only the first of the cheapest is of use.
  local before = search.least[state]
  if before and before <= spent then return end
  search.least[state] = spent
  local left = math.min(x - grid.x0, grid.x1 - x, y - grid.y0, grid.y1 - y)
  push(search.heap, {
    x = x, y = y, direction = direction, spent = spent, from = from, passed = passed, state = state,
    cost = spent + left - spent * 1e-6, -- of two that cost the same, the one further along
  })
end

-- Starts looking for the way of one end.
local function start_search(work, number)
  local belt = work.ends[number]
  work.search = { heap = {}, done = {}, least = {}, nodes = {}, number = number }
  add_node(work, work.search, belt.x, belt.y, belt.direction, 0)
end

-- Takes up the tiles of the way that ends at `node` and leaves in the direction `out`. Returns
-- false if it meets itself.
local function take_way(work, search, node, out)
  local tiles, level, upright, list = {}, {}, {}, {}
  while node.from do
    local before = search.nodes[node.from]
    local function add(set, x, y)
      local key = geometry.key(work.grid, x, y)
      if set[key] then return false end
      set[key] = true
      return true
    end
    if not add(tiles, node.x, node.y) then return false end
    list[#list + 1] = { x = node.x, y = node.y, passed = node.passed, direction = node.passed and node.direction }
    if node.passed then
      local step = STEPS[node.direction]
      if not add(tiles, before.x + step[1], before.y + step[2]) then return false end
      for i = 1, node.passed + 2 do
        if not add(step[2] == 0 and level or upright, before.x + step[1] * i, before.y + step[2] * i) then return false end
      end
    end
    node = before
  end
  for key in pairs(tiles) do work.used[key], work.length = true, work.length + 1 end
  for key in pairs(level) do work.used_level[key] = true end
  for key in pairs(upright) do work.used_upright[key] = true end
  local way = {}
  for i = #list, 1, -1 do way[#way + 1] = list[i] end
  if way[1] then way[#way].direction = way[#way].direction or out end
  return true, way
end

-- Does some of that search. Returns true once done, and the way if there is one: its tiles from
-- the first to the last. `passed` is how many tiles an underground belt passes to get there from
-- the tile after the one before, going in `direction`. The last one has a `direction`, too.
local function step_search(work)
  local search = work.search
  local heap, nodes = search.heap, search.nodes
  for _ = 1, NODES_PER_STEP do
    if #heap == 0 then return true end
    local node = pop(heap)
    if not search.done[node.state] then
      search.done[node.state] = true
      work.spent = work.spent + 1
      nodes[#nodes + 1] = node
      local number = #nodes
      for direction = node.direction or 0, node.direction or 12, 4 do
        local step = STEPS[direction]
        local x, y = node.x + step[1], node.y + step[2]
        if not geometry.contains(work.grid, x, y) then
          local is_fine, way = take_way(work, search, node, direction)
          if is_fine then return true, way end
        elseif is_open(work, x, y) then
          local in_drills = work.in_drills
          local spent = node.spent + 1 + (in_drills[geometry.key(work.grid, x, y)] and DRILL_COST or 0)
          add_node(work, search, x, y, nil, spent, number)
          local ahead = geometry.key(work.grid, x + step[1], y + step[2])
          if (in_drills[ahead] or not is_open(work, x + step[1], y + step[2])) and is_line_open(work, x, y, direction) then
            for length = 1, work.longest + 1 do
              local tx, ty = x + step[1] * length, y + step[2] * length
              if not is_line_open(work, tx, ty, direction) then break end
              if is_open(work, tx, ty) then
                local is_in_drill = in_drills[geometry.key(work.grid, tx, ty)]
                add_node(work, search, tx, ty, direction, spent + TUNNEL_COST + (is_in_drill and DRILL_COST or 0), number, length - 1)
                if not is_in_drill then break end
              end
            end
          end
        end
      end
    end
  end
  return false
end

-- Does one piece of work. Returns true once all is done. Then `found` has the way of each end by
-- its number, `used` the tiles of all of them, `length` how many those are, and `lost` the numbers
-- of the ends without one, as a set.
function ways.step(work)
  local number = work.order[work.index]
  if not number then
    if not next(work.lost) then return true end
    -- Not all fit. Those that are left out go first now, if there is still time.
    if not work.best or work.count > work.best.count then
      work.best = { count = work.count, found = work.found, lost = work.lost, used = work.used, length = work.length }
    end
    if work.tries >= math.min(next(work.in_drills) and MOST_TRIES_THROUGH or MOST_TRIES, #work.ends) or not work.can_change then
      work.found, work.lost, work.used, work.length = work.best.found, work.best.lost, work.best.used, work.best.length
      return true
    end
    local order = {}
    for _, i in ipairs(work.order) do
      if work.lost[i] and not work.is_shut[i] then order[#order + 1] = i end
    end
    for _, i in ipairs(work.order) do
      if not work.lost[i] or work.is_shut[i] then order[#order + 1] = i end
    end
    work.order, work.index, work.tries, work.count = order, 1, work.tries + 1, 0
    work.found, work.lost, work.used, work.used_level, work.used_upright, work.length = {}, {}, {}, {}, {}, 0
    work.can_change = false
    return false
  end
  if not work.search then start_search(work, number) end
  local is_done, way = step_search(work)
  if not is_done then return false end
  work.search = nil
  if way then
    work.found[number], work.count = way, work.count + 1
  else
    work.lost[number] = true
    -- With nothing before it, more tries are no use.
    if work.count == 0 then work.is_shut[number] = true end
    if not work.is_shut[number] then work.can_change = true end
  end
  work.index = work.index + 1
  return false
end

-- Starts the whole check of some pieces of belt. field: from planner/layout.lua. taken: the
-- tiles that the plan uses. leads: ends that will get a way later, as { x, y }. Those only get
-- checked for being on an island.
--
-- Step it with step_check until that returns true. Then each of `ends` has its `state`:
--   nil: it has a way
--   "island": there is no way to it even without the plan, but the tile after it is free
--   "shut": there is no way
-- and is_island says so also for those that are shut, and for the leads.
function ways.start_check(field, pieces, taken, longest, leads)
  local old, is_lead, list = field.existing, {}, {}
  local ends, lines = ways.read(field.grid, pieces)
  for _, lead in ipairs(leads or {}) do is_lead[geometry.key(field.grid, lead.x, lead.y)] = lead end
  for _, belt in ipairs(ends) do
    if not is_lead[geometry.key(field.grid, belt.x, belt.y)] then list[#list + 1] = belt end
  end
  local waiting = {}
  for i, lead in ipairs(leads or {}) do waiting[i] = lead end
  return {
    ends = list, waiting = waiting, closed = { taken, field.blocked, old.no_belts }, lines = old.belt_lines, grid = field.grid,
    longest = longest, spent = 0, all = ways.start(field.grid, list, { taken, field.blocked, old.no_belts }, { lines, old.belt_lines }, longest),
  }
end

-- Steps one of the searches of a check, and counts its work.
local function step_part(check, part)
  local before = part.spent
  local is_done = ways.step(part)
  check.spent = check.spent + part.spent - before
  return is_done
end

function ways.step_check(check)
  if not check.is_routed then
    if step_part(check, check.all) then
      check.is_routed = true
      for i, belt in ipairs(check.ends) do
        if check.all.lost[i] then
          belt.state = "shut"
          check.waiting[#check.waiting + 1] = belt
        end
      end
    end
    return false
  end
  local belt = check.waiting[1]
  if not belt then return true end
  -- Would there be a way without the plan?
  check.alone = check.alone or ways.start(check.grid, { { x = belt.x, y = belt.y } }, { check.closed[2], check.closed[3] },
    { check.lines }, check.longest)
  if not step_part(check, check.alone) then return false end
  if check.alone.lost[1] then
    belt.is_island = true
    if belt.state then
      local step = STEPS[belt.direction]
      local x, y = belt.x + step[1], belt.y + step[2]
      local key, is_free = geometry.key(check.grid, x, y), true
      for _, set in ipairs(check.closed) do is_free = is_free and not set[key] end
      if is_free then belt.state = "island" end
    end
  end
  check.alone = nil
  table.remove(check.waiting, 1)
  return false
end

local BELTS = { belt = true, ["tunnel-in"] = true, ["tunnel-out"] = true }

-- Starts the check of a finished plan. field: the one that it was made in.
function ways.check_plan(field, plan, longest)
  local pieces, taken = {}, {}
  for _, entity in ipairs(plan.entities) do
    local left, top = entity.x - entity.size / 2, entity.y - entity.size / 2
    for wy = top, top + entity.size - 1 do
      for wx = left, left + entity.size - 1 do
        local x, y = geometry.to_canonical(field.flow, wx, wy)
        taken[geometry.key(field.grid, x, y)] = true
        if BELTS[entity.kind] then
          pieces[#pieces + 1] = { x = x, y = y, kind = entity.kind, direction = geometry.canonical_direction(field.flow, entity.direction) }
        end
      end
    end
  end
  return ways.start_check(field, pieces, taken, longest)
end

return ways
