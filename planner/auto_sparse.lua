-- The search for rows when the goal is to use few drills: reaches all the ore it can, with the
-- fewest drills.
--
-- It works like planner/auto_rows.lua, but here a drill only counts for the ore that no other one
-- reaches. Rows and drills stand as far apart as they can, and closer where ore would be left out.
-- After the rows are picked, each side of each row is worked out again, now that it is known
-- what the others reach, until that changes nothing any more.
--
-- Everything here is in the frame where belts flow east. Values are in ore tiles.

local geometry = require("planner.geometry")
local rows = require("planner.auto_rows")

local sparse = {}

local max, min = math.max, math.min

-- What the ore counts for that a drill shares with others, so that of two spots that are as good
-- otherwise, it takes the one with more ore.
local SHARED_ORE = 0.002
-- How often all the rows are worked out again.
local MOST_ROUNDS = 6

local SIDES = { { true, true }, { true, false }, { false, true } }

-- The columns where a drill on one side of line r (1 above, 2 below) can stand, and the part of
-- the line that it drops onto, by its left side.
local function find_spots(search, r, side)
  local grid, spec, size = search.grid, search.spec, search.size
  local line, out = rows.line(search, r), side == 1 and spec.out_south or spec.out_north
  local y, spots = side == 1 and r - size or r + 1, {}
  if y < grid.y0 or y + size - 1 > grid.y1 then return spots end
  local base = geometry.key(grid, 0, y)
  for _, part in ipairs(search.can_lead and line.parts or { line.direct }) do
    for x = max(grid.x0, part[1] - out), min(grid.x1 - size + 1, part[2] - out) do
      if search.fit[base + x] and not line.under[x + out] then spots[x] = part end
    end
  end
  return spots
end

-- The best drills in a row. gain(x): how many tiles of a column count. Returns their value, and
-- the left side of each.
local function cover(search, r, side, gain)
  local grid, spec, size = search.grid, search.spec, search.size
  local first, last, cost = spec.reach_first, spec.reach_last, search.drill_cost
  local spots = find_spots(search, r, side)
  if not next(spots) then return 0, {} end
  local base = geometry.key(grid, 0, side == 1 and r - size or r + 1)
  local sums = { [grid.x0 - 1] = 0 }
  for x = grid.x0, grid.x1 do sums[x] = sums[x - 1] + gain(x) end
  local x0, x1, span = grid.x0 - first, grid.x1 - last, last - first + 1
  -- values[x]: the most with x as the last drill. best[x], top[x]: the most of all up to there.
  local values, before, best, top = {}, {}, {}, {}
  best[x0 - 1] = 0
  for x = x0, x1 do
    best[x], top[x] = best[x - 1], top[x - 1]
    if spots[x] then
      local value, from = (best[x - span] or 0) + sums[x + last] - sums[x + first - 1], top[x - span]
      for other = max(x0, x - span + 1), x - size do
        local sum = values[other] and values[other] + sums[x + last] - sums[other + last]
        if sum and sum > value then value, from = sum, other end
      end
      value = value - cost + SHARED_ORE * search.fit[base + x]
      values[x], before[x] = value, from
      if value > best[x] then best[x], top[x] = value, x end
    end
  end
  search.spent = search.spent + (x1 - x0) * (span - size + 4)
  local list, x = {}, top[x1]
  while x do
    list[#list + 1] = x
    x = before[x]
  end
  return max(0, best[x1] or 0), list
end

-- What the lines from `low` to `high` have in a column.
local function count_lines(search, low, high)
  local grid, wanted = search.grid, search.field.wanted_sums
  low, high = max(low, grid.y0), min(high, grid.y1)
  return function(x) return low <= high and geometry.sum(grid, wanted, x, low, x, high) or 0 end
end

-- What line r is worth, with drills above it, below it, or both. `overlap` is how many of the
-- first lines they reach another row has already.
local function rate_line(search, r)
  local spec, size, list = search.spec, search.size, {}
  local first, last = spec.reach_first, spec.reach_last
  local above, below = r - size, r + 1
  for number, sides in ipairs(SIDES) do
    -- A row starts and stops with what it reaches, or with what it takes up if that is more.
    local up, down, reached = sides[1] and size or 0, sides[2] and size or 0, (sides[1] and above or below) + first
    local start = min(reached, r - up)
    local values = {}
    for overlap = 0, max(0, last + 1 - size - first - (sides[1] and 0 or 1)) do
      local value = 0
      if sides[1] then value = cover(search, r, 1, count_lines(search, max(reached, start + overlap), above + last)) end
      if sides[2] then
        local from = sides[1] and max(below + first, above + last + 1) or max(reached, start + overlap)
        value = value + cover(search, r, 2, count_lines(search, from, below + last))
      end
      values[overlap] = value - search.row_cost
    end
    if values[0] > 0 then
      list[#list + 1] = {
        r = r, number = number, values = values, start = start, up = up, down = down,
        stop = max((sides[2] and below or above) + last, r + down),
      }
    end
  end
  return list
end

-- Picks the best rows that don't overlap, from the top down.
local function choose(search)
  local grid = search.grid
  -- best[y]: the best rows that reach no further than line y. by_stop: all by the last line that they reach.
  local best, by_stop = { [grid.y0 - 1] = { value = 0 } }, {}
  local function best_at(y) return best[max(grid.y0 - 1, min(y, grid.y1))] end
  -- A row only counts on ones above it, so the order of the lines is enough, but not all that stop
  -- at a line are there yet when the next one is looked at. `ready` is how far `best` goes.
  local ready = grid.y0 - 1
  local function get_ready(y)
    while ready < min(y, grid.y1) do
      ready = ready + 1
      best[ready] = best[ready - 1]
      for _, state in ipairs(by_stop[ready] or {}) do
        if state.value > best[ready].value then best[ready] = state end
      end
    end
  end
  local size, most = search.size, search.spec.reach_last + 1
  for r = grid.y0 + 1, grid.y1 - 1 do
    for _, option in ipairs(search.options[r]) do
      if r - option.up > grid.y0 and r + option.down < grid.y1 then
        -- Whatever stops before this row starts to reach is below `start`, and its line is above r.
        get_ready(option.start - 1)
        local from = best_at(option.start - 1)
        local value = from.value + option.values[0]
        for overlap, own in pairs(option.values) do
          for _, state in ipairs(overlap > 0 and by_stop[option.start + overlap - 1] or {}) do
            if state.option.r + state.option.down < r - option.up and state.value + own > value then
              value, from = state.value + own, state
            end
          end
        end
        local stop = min(option.stop, grid.y1)
        by_stop[stop] = by_stop[stop] or {}
        table.insert(by_stop[stop], { value = value, option = option, from = from })
      end
    end
  end
  search.spent = search.spent + (grid.y1 - grid.y0) * size * most
  get_ready(grid.y1)
  local list, state = {}, best[grid.y1]
  while state.option do
    local sides = SIDES[state.option.number]
    for side = 1, 2 do
      if sides[side] then list[#list + 1] = { r = state.option.r, side = side, drills = {} } end
    end
    state = state.from
  end
  return list
end

-- Adds to the count of drills that reach each tile.
local function mark(search, strip, change)
  local offsets, reached = search.field.reach_offsets, search.reached
  local base = geometry.key(search.grid, 0, strip.side == 1 and strip.r - search.size or strip.r + 1)
  for _, x in ipairs(strip.drills) do
    for i = 1, #offsets do reached[base + x + offsets[i]] = (reached[base + x + offsets[i]] or 0) + change end
  end
  search.spent = search.spent + #strip.drills * #offsets
end

-- Works out one side of a row again, for the ore that no other one reaches.
local function improve(search, strip)
  mark(search, strip, -1)
  local grid, spec, amounts, reached = search.grid, search.spec, search.field.amounts, search.reached
  local y = strip.side == 1 and strip.r - search.size or strip.r + 1
  local low, high = max(grid.y0, y + spec.reach_first), min(grid.y1, y + spec.reach_last)
  local value, drills = cover(search, strip.r, strip.side, function(x)
    local count = 0
    for line = low, high do
      local key = geometry.key(grid, x, line)
      if amounts[key] and (reached[key] or 0) == 0 then count = count + 1 end
    end
    return count
  end)
  search.spent = search.spent + grid.width * (high - low + 1)
  local is_same = #drills == #strip.drills
  for i, x in ipairs(drills) do is_same = is_same and x == strip.drills[i] end
  strip.drills, strip.value = drills, value
  mark(search, strip, 1)
  return not is_same
end

-- Turns the sides of the rows into what rows.build takes.
local function finish(search)
  local by_line, count = {}, 0
  search.chosen = {}
  for _, strip in ipairs(search.strips) do
    local row = by_line[strip.r]
    if not row and #strip.drills > 0 then
      row = { kind = "fixed", r = strip.r, drills = {} }
      by_line[strip.r], search.chosen[#search.chosen + 1] = row, row
    end
    local spots = #strip.drills > 0 and find_spots(search, strip.r, strip.side)
    for _, x in ipairs(strip.drills) do
      row.drills[#row.drills + 1] = { x = x, side = strip.side, part = spots[x] }
      count = count + 1
    end
  end
  local tiles = 0
  for key in pairs(search.field.amounts) do
    if (search.reached[key] or 0) > 0 then tiles = tiles + 1 end
  end
  search.value = tiles - count * search.drill_cost - #search.chosen * search.row_cost
end

-- Like rows.step, for a search from rows.new.
function sparse.step(search)
  if search.stage == "lines" then
    search.drill_cost = search.values.drill
    search.row_cost = search.values.exit + search.values.tile * (search.finish - search.field.ore.x0)
    search.options[search.r] = rate_line(search, search.r)
    search.r = search.r + 1
    if search.r >= search.grid.y1 then search.stage = "pick" end
  elseif search.stage == "pick" then
    search.strips, search.reached, search.index, search.round = choose(search), {}, 1, 1
    search.stage = "improve"
  elseif search.stage == "improve" then
    local strip = search.strips[search.index]
    if strip then
      if improve(search, strip) then search.has_changed = true end
      search.index = search.index + 1
    elseif search.has_changed and search.round < MOST_ROUNDS then
      search.has_changed, search.index, search.round = false, 1, search.round + 1
    else
      finish(search)
      search.options, search.strips, search.reached, search.stage = nil, nil, nil, nil
      return true
    end
  else
    return rows.step(search)
  end
  return false
end

return sparse
