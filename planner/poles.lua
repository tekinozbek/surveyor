-- Places power poles: every drill powered, all poles on one network, and as few
-- poles as a greedy search finds.
--
-- This is the slowest part of planning, so it works in small pieces: call start
-- once, then step until it returns true. The work in between is plain data.

local geometry = require("planner.geometry")

local poles = {}

local EPSILON = 1e-6

-- Offsets between two poles of the same type that a wire can span.
local function wire_offsets(pole)
  local offsets, reach = {}, math.floor(pole.wire)
  for dy = -reach, reach do
    for dx = -reach, reach do
      if (dx ~= 0 or dy ~= 0) and dx * dx + dy * dy <= pole.wire * pole.wire + EPSILON then
        offsets[#offsets + 1] = { dx, dy }
      end
    end
  end
  return offsets
end

local function connected(list, pole, skipped)
  local start = skipped == 1 and 2 or 1
  if not list[start] then return true end
  local seen, queue, limit = { [start] = true }, { start }, pole.wire * pole.wire + EPSILON
  -- Sort them into squares as wide as a wire, so that only the ones around are looked at.
  local squares, stride = {}, 100000
  local function square_of(at) return math.floor(at.x / pole.wire) * stride + math.floor(at.y / pole.wire) end
  for i, at in ipairs(list) do
    if i ~= skipped then
      local square = square_of(at)
      squares[square] = squares[square] or {}
      table.insert(squares[square], i)
    end
  end
  local head = 1
  while queue[head] do
    local from = list[queue[head]]
    local middle = square_of(from)
    head = head + 1
    for near = -1, 1 do
      for square = middle + near * stride - 1, middle + near * stride + 1 do
        for _, i in ipairs(squares[square] or {}) do
          local dx, dy = list[i].x - from.x, list[i].y - from.y
          if not seen[i] and dx * dx + dy * dy <= limit then
            seen[i] = true
            queue[#queue + 1] = i
          end
        end
      end
    end
  end
  return #queue == #list - (skipped and 1 or 0)
end

-- Rough amount of work for one step, in sites or pairs of poles looked at.
local STEP_SIZE = 12000

-- How much a tile, a drill's spot, and a pole to begin with count, next to a site looked at.
local TILE_WORK, SPOT_WORK, FIRST_WORK = 3, 1.3, 2

local function site_at(work, x, y)
  return geometry.contains(work.grid, x, y) and work.by_key[geometry.key(work.grid, x, y)] or nil
end

local function neighbours(work, site, visit)
  for _, offset in ipairs(work.offsets) do
    local other = site_at(work, site.x + offset[1], site.y + offset[2])
    if other then visit(other) end
  end
end

-- Can the belt of a row tunnel under a pole at x? row: what is known about it, see poles.start.
local function has_tunnel(row, x)
  local covered, first, last = row.covered, x, x
  if row.drops[x] then return false end
  -- Covered stretches one tile apart share a tunnel, like in planner/belts.lua.
  while covered[first - 1] or covered[first - 2] do first = first - 1 end
  while covered[last + 1] or covered[last + 2] do last = last + 1 end
  if last - first + 1 > row.longest or first <= row.first or last >= row.last then return false end
  for i = first, last do
    if row.drops[i] then return false end
  end
  for i = first - 1, last + 1 do
    if row.closed[i] then return false end
  end
  return true
end

local function overlaps_placed(work, site)
  local size = work.pole.size
  if size == 1 then
    local row = work.rows and work.rows[site.y]
    return site.used or row and site.x >= row.first and site.x <= row.last and not has_tunnel(row, site.x)
  end
  for _, other in ipairs(work.placed) do
    if math.abs(other.x - site.x) < size and math.abs(other.y - site.y) < size then return true end
  end
  return false
end

local function place(work, site)
  site.used = true
  local row = work.rows and work.rows[site.y]
  if row and site.x >= row.first and site.x <= row.last then row.covered[site.x] = true end
  work.placed[#work.placed + 1] = site
  for _, index in ipairs(site.powers) do
    if not work.powered[index] then
      work.powered[index] = true
      work.remaining = work.remaining - 1
      for _, other in ipairs(work.sites_for[index]) do other.gain = other.gain - 1 end
    end
  end
  neighbours(work, site, function(other) other.reachable = true end)
end

local function best_site(work)
  local best
  for _, site in ipairs(work.useful) do
    if site.gain > 0 and (site.reachable or #work.placed == 0)
      and (not best or site.gain > best.gain) and not overlaps_placed(work, site) then
      best = site
    end
  end
  return best
end

-- Walks straight towards the nearest site that powers something new. Quick, but gives up when
-- obstacles leave no pole spot closer than the last one, and returns nil. The second result is
-- false when no site is left that powers anything new. The first needs find_near to be done.
local function walk_across(work)
  local pole = work.pole
  local from, goal, nearest = nil, nil, math.huge
  for _, site in ipairs(work.useful) do
    if site.gain > 0 and site.near < nearest and not overlaps_placed(work, site) then
      from, goal, nearest = work.placed[site.near_to], site, site.near
    end
  end
  if not goal then return nil, false end
  local chain, limit = {}, pole.wire * pole.wire + EPSILON
  while nearest > limit do
    local closest
    neighbours(work, from, function(other)
      local dx, dy = goal.x - other.x, goal.y - other.y
      local distance = dx * dx + dy * dy
      if distance < nearest and not overlaps_placed(work, other)
        and (math.abs(dx) >= pole.size or math.abs(dy) >= pole.size) then
        closest, nearest = other, distance
      end
    end)
    if not closest then return nil, true end
    chain[#chain + 1] = closest
    from = closest
  end
  chain[#chain + 1] = goal
  return chain, true
end

-- Works out how far each site is from the nearest pole, for the poles that were placed since
-- the last time. Returns true once all are done.
local function find_near(work)
  local budget = STEP_SIZE
  while work.near_count < #work.placed do
    if budget <= 0 then return false end
    budget = budget - #work.useful
    work.near_count = work.near_count + 1
    local pole = work.placed[work.near_count]
    for _, site in ipairs(work.useful) do
      local dx, dy = site.x - pole.x, site.y - pole.y
      local distance = dx * dx + dy * dy
      if distance < (site.near or math.huge) then site.near, site.near_to = distance, work.near_count end
    end
  end
  return true
end

-- Finds the shortest chain of poles by searching every free spot in reach, a part per call.
-- Returns true once done, and the chain if there is one.
local function search_across(work)
  local search = work.search
  if not search then
    -- `from` holds the place in the queue that each site was reached from, and 0 at the start.
    search = { queue = {}, from = {}, seen = {}, head = 1 }
    for i, site in ipairs(work.placed) do
      search.queue[i], search.from[i], search.seen[geometry.key(work.grid, site.x, site.y)] = site, 0, true
    end
    work.search = search
  end
  local queue, from, seen, budget = search.queue, search.from, search.seen, STEP_SIZE
  while queue[search.head] do
    if budget <= 0 then return false end
    budget = budget - #work.offsets
    local head, goal = search.head, nil
    search.head = head + 1
    neighbours(work, queue[head], function(other)
      local key = geometry.key(work.grid, other.x, other.y)
      if seen[key] then return end
      seen[key] = true
      if overlaps_placed(work, other) then return end
      queue[#queue + 1], from[#from + 1] = other, head
      if other.gain > 0 and not goal then goal = #queue end
    end)
    if goal then
      local chain = {}
      while from[goal] > 0 do
        table.insert(chain, 1, queue[goal])
        goal = from[goal]
      end
      work.search = nil
      return true, chain
    end
  end
  work.search = nil
  return true
end

-- Finds poles that lead to a drill without power that is out of reach. Returns true once done,
-- and the poles if there is a way.
local function bridge(work)
  if work.search then return search_across(work) end
  if not find_near(work) then return false end
  local chain, possible = walk_across(work)
  if chain or not possible then return true, chain end
  return search_across(work)
end

-- The stages, in order. Each does some work and returns true once its stage is done.
local stages = {}

-- Lists every free spot, a few rows of tiles at a time.
stages[1] = function(work)
  local grid, size = work.grid, work.pole.size
  local last = grid.y1 - size + 1
  local stop = math.min(last, work.next + math.floor(STEP_SIZE / 6 / grid.width))
  work.spent = work.spent + TILE_WORK * grid.width * (stop - work.next + 1)
  for y = work.next, stop do
    for x = grid.x0, grid.x1 - size + 1 do
      local free = true
      for dy = 0, size - 1 do
        for dx = 0, size - 1 do
          local key = geometry.key(grid, x + dx, y + dy)
          free = free and not work.taken[key] and not work.blocked[key]
        end
      end
      if free then
        local site = { x = x, y = y, powers = {}, gain = 0 }
        work.sites[#work.sites + 1] = site
        work.by_key[geometry.key(grid, x, y)] = site
      end
    end
    work.next = y + 1
  end
  return work.next > last
end

-- Links drills to the spots that can power them. A drill is powered when the supply
-- area overlaps its body.
stages[2] = function(work)
  local pole = work.pole
  local widest = pole.supply + work.widest / 2
  local stop = math.min(#work.drills, work.next + math.floor(STEP_SIZE / 3 / (4 * widest * widest)))
  work.spent = work.spent + SPOT_WORK * 4 * widest * widest * (stop - work.next + 1) + #work.useful / 4
  for index = work.next, stop do
    local list, drill = {}, work.drills[index]
    local size = drill.size or work.drill_size
    local reach, shift = pole.supply + size / 2 - EPSILON, (size - pole.size) / 2
    local cx, cy = drill.x + shift, drill.y + shift
    for y = math.ceil(cy - reach), math.floor(cy + reach) do
      for x = math.ceil(cx - reach), math.floor(cx + reach) do
        local site = site_at(work, x, y)
        if site then
          if site.gain == 0 then work.useful[#work.useful + 1] = site end
          site.powers[#site.powers + 1] = index
          site.gain = site.gain + 1
          list[#list + 1] = site
        end
      end
    end
    work.sites_for[index] = list
  end
  work.next = stop + 1
  if work.next <= #work.drills then return false end
  -- Ties go to the first spot, so the order matters.
  table.sort(work.useful, function(a, b)
    if a.y ~= b.y then return a.y < b.y end
    return a.x < b.x
  end)
  return true
end

-- Puts up the poles to begin with, some at a time. Returns true once all are up.
local function place_first(work)
  local stop = math.min(#work.first, work.first_done + math.ceil(STEP_SIZE / FIRST_WORK / #work.offsets))
  for i = work.first_done + 1, stop do
    local site = site_at(work, work.first[i].x, work.first[i].y)
    if site and not overlaps_placed(work, site) then place(work, site) end
  end
  work.spent = work.spent + (stop - work.first_done) * FIRST_WORK * #work.offsets
  work.first_done = stop
  return stop == #work.first
end

-- Places the pole that powers the most drills, over and over.
local function place_more(work, budget)
  while work.remaining > 0 and budget > 0 do
    budget = budget - #work.useful - #work.offsets
    local site = not work.is_bridging and best_site(work)
    if site then
      place(work, site)
    else
      if #work.placed == 0 then return true, budget end
      local is_done, chain = bridge(work)
      work.is_bridging = not is_done
      if not is_done then return false, budget - STEP_SIZE end
      if not chain then return true, budget end
      for _, link in ipairs(chain) do
        if not overlaps_placed(work, link) then place(work, link) end
      end
      budget = budget - #chain * FIRST_WORK * #work.offsets
      if not connected(work.placed, work.pole) then return true, budget end
      return work.remaining == 0, budget
    end
  end
  return work.remaining == 0, budget
end

stages[3] = function(work)
  if work.first and work.first[1] then
    if place_first(work) then work.first = nil end
    return false
  end
  local is_done, left = place_more(work, STEP_SIZE)
  work.spent = work.spent + STEP_SIZE - left
  return is_done
end

-- Drops poles that later ones made redundant.
stages[4] = function(work)
  local placed, supply_count = work.placed, work.supply_count
  if not supply_count then
    supply_count = {}
    for _, site in ipairs(placed) do
      for _, index in ipairs(site.powers) do supply_count[index] = (supply_count[index] or 0) + 1 end
    end
    work.supply_count, work.next = supply_count, #placed
  end
  local budget = STEP_SIZE
  while work.next >= 1 and budget > 0 do
    local i, needed = work.next, false
    for _, index in ipairs(placed[i].powers) do
      if supply_count[index] == 1 then needed = true break end
    end
    if not needed then
      budget = budget - #placed * 60
      if connected(placed, work.pole, i) then
        for _, index in ipairs(placed[i].powers) do supply_count[index] = supply_count[index] - 1 end
        table.remove(placed, i)
      end
    end
    budget = budget - 10
    work.next = i - 1
  end
  work.spent = work.spent + STEP_SIZE - budget
  return work.next < 1
end

-- drills: list with top-left x, y, and `size` for each that isn't of drill_size. taken,
-- blocked: sets of geometry.key where no pole can stand. first: poles to begin with, which
-- must be connected. Ones that turn out not to be needed are still dropped. rows: the rows of
-- belts that poles of one tile may stand in, by y. Each has the `first` and `last` x of the
-- belt, the x that are `covered`, the `drops` onto it, the `longest` tunnel, and the x that are
-- `closed` to tunnels.
function poles.start(grid, drills, drill_size, pole, taken, blocked, first, rows)
  local widest = drill_size
  for _, drill in ipairs(drills) do widest = math.max(widest, drill.size or 0) end
  return {
    widest = widest, first = first, first_done = 0, rows = rows, spent = 0,
    grid = grid, drills = drills, drill_size = drill_size, pole = pole, taken = taken, blocked = blocked,
    stage = 1, next = grid.y0, sites = {}, by_key = {}, useful = {}, sites_for = {},
    offsets = wire_offsets(pole), placed = {}, near_count = 0, powered = {}, remaining = #drills,
  }
end

-- Does one piece of work, and adds how much that was to `spent`. Returns true once all is done.
function poles.step(work)
  if stages[work.stage](work) then work.stage, work.next = work.stage + 1, 1 end
  return stages[work.stage] == nil
end

-- Returns the poles (top-left x, y), a set of drill indexes left without power, and
-- whether all poles are connected.
function poles.result(work)
  local result, unpowered = {}, {}
  for i, site in ipairs(work.placed) do result[i] = { x = site.x, y = site.y } end
  for index = 1, #work.drills do
    if not work.powered[index] then unpowered[index] = true end
  end
  return result, unpowered, connected(result, work.pole)
end

return poles
