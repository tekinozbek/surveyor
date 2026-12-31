-- The search behind the Auto layout: which rows of drills and belts to use in one direction.
--
-- A row is a straight belt with drills on both sides, on one side, or woven. For every line of
-- tiles, this works out the best drills along it in each of those ways. Then it picks the set
-- of rows that is worth the most together, without two of them overlapping.
--
-- Everything here is in the frame where belts flow east. Values are in ore tiles: reaching one
-- more tile of ore is worth 1. The search is plain data, so it can be kept between ticks.

local geometry = require("planner.geometry")
local existing = require("planner.existing")
local lasting = require("planner.lasting")
local pipes = require("planner.pipes")

local rows = {}

local NORTH, EAST, SOUTH = 0, 4, 8
local floor, ceil, min, max, abs, huge = math.floor, math.ceil, math.min, math.max, math.abs, math.huge

-- Drills share the ore they reach, so a drill only counts for part of it.
local SHARE_OF_ORE = 0.35
-- A drill that is done long before the others loses up to this share of what its output is worth.
local PRICE_OF_RUNNING_OUT = 0.5
-- A drill needs about this share of a pole.
local POLES_PER_DRILL = 0.3
-- Finding a way out for a part of a row that is shut in takes about this many belts and bends.
local LEAD_TILES, LEAD_BENDS = 15, 3
-- Lines of tiles that `step_fit` looks at in one go.
local LINES_PER_STEP = 8

-- job, field: from planner/layout.lua. options: finish, the column where belts may end at the
-- latest; can_lead, may parts of rows look for their own way out?; may_end_early, may belts
-- stop at the shore?; poles, big ones that already have a place.
-- values: what things are worth or cost, in ore tiles, see planner/auto.lua.
function rows.new(job, field, values, options)
  local spec = job.spec
  local search = {
    job = job, field = field, grid = field.grid, spec = spec, size = spec.size, values = values,
    finish = field.ore.x1 + options.margin, poles = options.poles, can_lead = options.can_lead,
    may_end_early = options.may_end_early,
    -- The most tiles that an underground belt can pass.
    longest = (job.belt.underground_distance or 1) - 1,
    rate = values.rate, capacity = spec.side_capacity, spent = 0,
  }
  search.can_weave = spec.size % 2 == 1 and abs(spec.output_x) < 0.5 and search.longest >= spec.size and not job.pipe
  -- How many drills fill one lane of a belt, and what the first k drills on it are worth.
  search.most = ceil(search.capacity / search.rate - 1e-9)
  search.worth = { [0] = 0 }
  for k = 1, search.most do
    search.worth[k] = values.output * min(k, search.capacity / search.rate)
      - k * (values.drill + POLES_PER_DRILL * values.pole)
  end
  return search
end

-- Marks the tiles of the big poles, and where a drill would get power from one of them.
local function read_poles(search)
  local grid, size, pole = search.grid, search.size, search.job.pole
  local taken, lit = {}, {}
  for _, at in ipairs(search.poles) do
    for y = at.y, at.y + pole.size - 1 do
      for x = at.x, at.x + pole.size - 1 do taken[geometry.key(grid, x, y)] = true end
    end
    local cx, cy = at.x + pole.size / 2, at.y + pole.size / 2
    local x0 = max(grid.x0, floor(cx - pole.supply - size + 1e-6) + 1)
    local x1 = min(grid.x1, ceil(cx + pole.supply - 1e-6) - 1)
    for y = max(grid.y0, floor(cy - pole.supply - size + 1e-6) + 1), min(grid.y1, ceil(cy + pole.supply - 1e-6) - 1) do
      local base = geometry.key(grid, 0, y)
      for x = x0, x1 do lit[base + x] = true end
    end
  end
  return taken, lit
end

local function start_fit(search)
  local closed, lit = {}, nil
  search.pole_tiles = {}
  if search.poles then search.pole_tiles, lit = read_poles(search) end
  for key in pairs(search.field.blocked) do closed[key] = 1 end
  for key in pairs(search.pole_tiles) do closed[key] = 1 end
  search.closed, search.fit, search.lines, search.options = closed, {}, {}, {}
  search.weaves, search.halves = {}, {}
  search.fitting = { y = search.grid.y0, sums = geometry.sum_table(search.grid, closed), lit = lit }
  search.spent = search.spent + search.grid.width * search.grid.height / 2
end

-- Would a drill here connect to pipes that are there already?
function rows.touches_pipes(search, x, y, facing)
  local field, job = search.field, search.job
  return job.pipe and next(field.existing.openings)
    and existing.touches(field.existing, search.grid, pipes.ports_of(job.drill.fluid_ports, search.size, x, y, facing)) or false
end

-- Finds where drills fit, and what the ore there counts for, some lines at a time. Returns true
-- once done.
local function step_fit(search)
  local grid, field, spec, size = search.grid, search.field, search.spec, search.size
  local first, last, fitting = spec.reach_first, spec.reach_last, search.fitting
  local share = SHARE_OF_ORE * size * size / (spec.span * spec.span)
  local bottom, stop = grid.y1 - size + 1, fitting.y + LINES_PER_STEP - 1
  for y = fitting.y, min(bottom, stop) do
    for x = grid.x0, grid.x1 - size + 1 do
      local key = geometry.key(grid, x, y)
      if not search.closed[key] and (not fitting.lit or fitting.lit[key])
        and geometry.sum(grid, fitting.sums, x, y, x + size - 1, y + size - 1) == 0 then
        local tiles = geometry.sum(grid, field.wanted_sums, x + first, y + first, x + last, y + last)
        if tiles >= spec.min_tiles
          and geometry.sum(grid, field.foreign_sums, x + first, y + first, x + last, y + last) == 0
          and not rows.touches_pipes(search, x, y, SOUTH) and not rows.touches_pipes(search, x, y, NORTH) then
          -- One that soon runs out is worth less.
          local time = geometry.sum(grid, field.time_sums, x + first, y + first, x + last, y + last)
          local rate = spec.speed * tiles / time
          search.fit[key] = tiles * share - PRICE_OF_RUNNING_OUT * search.values.output * rate / search.rate
            * (1 - lasting.share_of_time(search.job, field, x, y, rate))
        end
      end
    end
  end
  search.spent = search.spent + LINES_PER_STEP * grid.width * 2
  fitting.y = stop + 1
  if stop < bottom then return false end
  search.fitting = nil
  return true
end

-- How many tiles of ore a drill at (x, y) reaches, and what it digs. Ores can take different times.
local function reach_of(search, x, y)
  local field, grid, first, last = search.field, search.grid, search.spec.reach_first, search.spec.reach_last
  local tiles = geometry.sum(grid, field.wanted_sums, x + first, y + first, x + last, y + last)
  local time = geometry.sum(grid, field.time_sums, x + first, y + first, x + last, y + last)
  return tiles, search.spec.speed * tiles / time
end

-- Runs of closed tiles along line r. Two with less than three tiles between them count as one,
-- because a belt can't come up in between.
local function closed_runs(search, base)
  local closed, no_belts = search.closed, search.field.existing.no_belts
  local runs, x = {}, search.grid.x0
  while x <= search.finish do
    if closed[base + x] or no_belts[base + x] then
      local from = x
      while x <= search.finish and (closed[base + x] or no_belts[base + x]) do x = x + 1 end
      local run = runs[#runs]
      if run and from - run[2] <= 2 then run[2] = x - 1 else runs[#runs + 1] = { from, x - 1 } end
    else
      x = x + 1
    end
  end
  return runs
end

-- The parts of line r that one belt can run through, and the tiles it has to pass `under`.
-- `direct` is the part that a belt can leave straight ahead, or just ends on, if it may end early.
function rows.line(search, r)
  local line = search.lines[r]
  if line then return line end
  local grid, ore, finish = search.grid, search.field.ore, search.finish
  local base = geometry.key(grid, 0, r)
  local level = search.field.existing.belt_lines.level
  line = { under = {}, parts = {} }
  search.lines[r] = line
  local a = grid.x0
  for _, run in ipairs(closed_runs(search, base)) do
    local can_pass = run[2] - run[1] + 1 <= search.longest and run[1] > a and run[2] < finish
    for x = run[1] - 1, run[2] + 1 do can_pass = can_pass and not level[base + x] end
    if can_pass then
      for x = run[1], run[2] do line.under[x] = true end
    else
      if run[1] - 1 >= a then line.parts[#line.parts + 1] = { a, run[1] - 1 } end
      a = run[2] + 1
    end
  end
  if a <= finish and not search.closed[base + finish + 1] then
    line.direct = { a, finish }
    line.parts[#line.parts + 1] = line.direct
  end
  if search.may_end_early then
    local longest = 0
    for _, part in ipairs(line.parts) do
      local length = min(part[2], ore.x1 + 4) - max(part[1], ore.x0 - 4)
      if length > longest then line.direct, longest = part, length end
    end
  end
  return line
end

local function is_open(search, x, r)
  local key = geometry.key(search.grid, x, r)
  return x <= search.finish and not search.closed[key] and not search.field.existing.no_belts[key]
end

-- The best drills on one side of line r (1 above, 2 below) that drop their ore from column
-- `low` to `high`. way 1 goes from left to right, and -1 from right to left. Returns the best
-- value of the drills up to each column, and the choices behind that. The third result has, for
-- each column, the most ore with k drills. It is only there if `counted`, or if there can be
-- more drills than one lane has room for.
local function sweep(search, r, side, low, high, way, counted)
  local size, fit, worth, most, grid = search.size, search.fit, search.worth, search.most, search.grid
  local under = rows.line(search, r).under
  local out = side == 1 and search.spec.out_south or search.spec.out_north
  local y = side == 1 and r - size or r + 1
  local best, choices = {}, {}
  if y < grid.y0 or y + size - 1 > grid.y1 then return best, choices end
  local base = geometry.key(grid, 0, y)
  local a, b = max(grid.x0, low - out), min(grid.x1 - size + 1, high - out)
  if a > b then return best, choices end
  local from, to = a, b + size
  if way < 0 then from, to = to, from end
  best.from, best.to = a, b + size
  best[from] = 0

  if (high - low) / size + 1 <= most and not counted then
    best.is_simple = true
    local previous, each = 0, worth[1]
    for column = from + way, to, way do
      local x = way > 0 and column - size or column -- the drill that ends here
      local ore = x >= a and x <= b and not under[x + out] and fit[base + x]
      local before = ore and best[way > 0 and x or x + size]
      if before and before + ore + each > previous then
        previous = before + ore + each
        choices[column] = x
      end
      best[column] = previous
    end
    search.spent = search.spent + b - a
    return best, choices
  end

  local previous, by_count = { [0] = 0 }, {}
  by_count[from] = previous
  for column = from + way, to, way do
    local x = way > 0 and column - size or column
    local ore = x >= a and x <= b and not under[x + out] and fit[base + x]
    local before = ore and by_count[way > 0 and x or x + size]
    local row = previous
    if before then
      row = {}
      local chosen
      for k = 0, most do
        local keep, take = previous[k], k > 0 and before[k - 1]
        if take and (not keep or take + ore > keep) then
          row[k] = take + ore
          chosen = chosen or {}
          chosen[k] = x
        else
          row[k] = keep
        end
        if not row[k] then break end
      end
      choices[column] = chosen
    end
    by_count[column], previous = row, row
    local top = 0
    for k = 0, most do
      if not row[k] then break end
      top = max(top, row[k] + worth[k])
    end
    best[column] = top
    search.spent = search.spent + 2 + #row * 2
  end
  return best, choices, by_count
end

-- The value of the drills left of the column (way 1), or from it on (way -1).
local function value_at(best, column, way)
  if not best.from then return 0 end
  if way > 0 then return column < best.from and 0 or best[min(column, best.to)] end
  return column > best.to and 0 or best[max(column, best.from)]
end

-- The drills behind value_at, as the x of their left side. count: exactly this many.
local function trace(search, r, side, low, high, way, column, count)
  local best, choices, by_count = sweep(search, r, side, low, high, way, count ~= nil)
  local list, size = {}, search.size
  if not best.from then return list end
  if way > 0 then
    if column < best.from then return list end
    column = min(column, best.to)
  else
    if column > best.to then return list end
    column = max(column, best.from)
  end
  if best.is_simple then
    while column >= best.from and column <= best.to and best[column] > 0 do
      local x = choices[column]
      if x then
        list[#list + 1] = x
        column = way > 0 and x or x + size
      else
        column = column - way
      end
    end
    return list
  end
  if not count then
    local top = 0
    count = 0
    for k = 0, search.most do
      local ore = by_count[column][k]
      if not ore then break end
      if ore + search.worth[k] > top + 1e-9 then count, top = k, ore + search.worth[k] end
    end
  end
  while count > 0 do
    local x = choices[column] and choices[column][count]
    if x then
      list[#list + 1] = x
      count, column = count - 1, way > 0 and x or x + size
    else
      column = column - way
    end
  end
  return list
end

-- The most value of drills on both sides whose ore all ends up on one lane, and how many
-- there are on each side. a, b: the most ore with k drills, for each side.
local function share_lane(search, a, b)
  local worth, most = search.worth, search.most
  local top, from_a, from_b = 0, 0, 0
  for i = 0, most do
    local x = a and a[i] or i == 0 and 0
    if not x then break end
    for k = 0, most - i do
      local y = b and b[k] or k == 0 and 0
      if not y then break end
      local value = x + y + worth[i + k]
      if value > top then top, from_a, from_b = value, i, k end
    end
  end
  search.spent = search.spent + 10
  return top, from_a, from_b
end

-- Where a part of a line can take drops if it looks for its own way out. The drills of two parts
-- must not overlap where only a little is between them, so this one leaves room for the next part,
-- and for the direct one.
local function room_of(search, line, index)
  local part, before, after = line.parts[index], line.parts[index - 1], line.parts[index + 1]
  return {
    before and before == line.direct and max(part[1], before[2] + search.size) or part[1],
    after and min(part[2], after[1] - search.size) or part[2],
  }
end

-- Rows with one belt that leaves straight, and the parts of the line that are shut in.
-- Each way to use a line says how far it reaches `up` and `down` from there.
local function plain_options(search, r, state)
  local size, values, line, list = search.size, search.values, rows.line(search, r), state.list
  local direct = line.direct
  if direct then
    for side = 1, 2 do state.east[side] = sweep(search, r, side, direct[1], direct[2], -1) end
    local top, bottom = value_at(state.east[1], -huge, -1), value_at(state.east[2], -huge, -1)
    local cost = values.exit + values.tile * max(0, direct[2] - max(direct[1], search.field.ore.x0))
    local function add(value, up, down, sides)
      list[#list + 1] = { kind = "row", r = r, value = value - cost, up = up, down = down, sides = sides, part = direct }
    end
    if top > 0 then add(top, size, 0, { true, false }) end
    if bottom > 0 then add(bottom, 0, size, { false, true }) end
    if top > 0 and bottom > 0 then add(top + bottom, size, size, { true, true }) end
  end
  if not search.can_lead then return end
  local lead_cost = values.exit + LEAD_TILES * values.tile + LEAD_BENDS * values.bend
  local value, leads, up, down = 0, {}, 0, 0
  for index, own in ipairs(line.parts) do
    local part, top, bottom = room_of(search, line, index), 0, 0
    if own ~= direct then
      top = value_at(sweep(search, r, 1, part[1], part[2], -1), -huge, -1)
      bottom = value_at(sweep(search, r, 2, part[1], part[2], -1), -huge, -1)
    end
    if top + bottom > lead_cost then
      value = value + top + bottom - lead_cost
      leads[#leads + 1] = { part = part, sides = { top > 0, bottom > 0 } }
      if top > 0 then up = size end
      if bottom > 0 then down = size end
    end
  end
  if #leads == 0 then return end
  search.has_leads = true
  for i = 1, #list do
    local row = list[i]
    list[#list + 1] = {
      kind = "row", r = r, value = row.value + value, up = max(row.up, up), down = max(row.down, down),
      sides = row.sides, part = row.part, leads = leads,
    }
  end
  list[#list + 1] = { kind = "leads", r = r, value = value, up = up, down = down, leads = leads }
end

-- Can the west part of a row turn off here, to a belt of its own past the drills?
local function can_turn_off(search, r, way, x, line, express)
  if line.under[x] or line.under[x - 1] or express.under[x] or express.under[x + 1] then return false end
  for i = 0, search.size + 1 do
    if not is_open(search, x, r + way * i) then return false end
  end
  return true
end

-- Rows that are too much for one belt. The west part leaves by a belt of its own, below (way 1)
-- or above (way -1) the drills. Two rows can also share that belt, each on its own lane.
local function split_options(search, r, way, state)
  local size, values, line, grid, ore = search.size, search.values, rows.line(search, r), search.grid, search.field.ore
  -- Drills of one tile leave no room for the turn between them.
  if size == 1 then return end
  local finish = search.finish
  local r2 = r + way * (size + 1)
  if r2 <= grid.y0 or r2 >= grid.y1 then return end
  local express = rows.line(search, r2)
  local leaving = express.direct
  if not leaving then return end
  local direct, east = line.direct, state.east
  local crossed = way == 1 and 2 or 1 -- the side that the belt crosses
  local other = 3 - crossed
  local out = other == 1 and search.spec.out_south or search.spec.out_north -- where drills there drop
  local best, half
  for _, part in ipairs(line.parts) do
    local west, counts = {}, {}
    for side = 1, 2 do
      local _
      west[side], _, counts[side] = sweep(search, r, side, part[1], part[2], 1, true)
    end
    if west[1].from or west[2].from then
      local function count_at(side, column)
        local by_count = west[side]
        if by_count.from and column >= by_count.from then return counts[side][min(column, by_count.to)] end
      end
      local x0 = max(part[1], ore.x0)
      for x = max(part[1] + 1, leaving[1], ore.x0), min(part[2], finish - 1) do
        if can_turn_off(search, r, way, x, line, express) then
          local east_crossed = direct and value_at(east[crossed], x + 1, -1) or 0
          -- On the other side, the drills can meet a little before or after the turn, as long as those
          -- in the west drop before it, and those in the east after it.
          local top, column, east_other = -huge, nil, 0
          for c = x + 1 - out, x + size - 1 - out do
            local from_east = direct and value_at(east[other], c, -1) or 0
            local value = value_at(west[other], c, 1) + from_east
            if value > top then top, column, east_other = value, c, from_east end
          end
          local has_east = east_crossed > 0 or east_other > 0
          local value = value_at(west[crossed], x, 1) + east_crossed + top - values.exit * (has_east and 2 or 1)
            - 2 * values.bend - values.tile * (2 * finish - x - x0 + size)
          if not best or value > best.value then
            best = {
              kind = "split", r = r, value = value, up = way == 1 and size or size + 1, down = way == 1 and size + 1 or size,
              halves = { { r = r, way = way, crossed = crossed, x = x, column = column, part = part, direct = direct } },
            }
          end
          if x - 1 >= leaving[1] and is_open(search, x - 1, r2) then
            local shared, on_crossed, on_other = share_lane(search, count_at(crossed, x), count_at(other, column))
            local alone = shared + east_crossed + east_other - (has_east and values.exit or 0) - values.bend
              - values.tile * (1.5 * (finish - x) + x - x0 + size)
            if on_crossed + on_other > 0 and (not half or alone > half.value) then
              half = {
                value = alone, r = r, way = way, crossed = crossed, x = x, column = column, part = part, direct = direct,
                counts = { [crossed] = on_crossed, [other] = on_other },
              }
            end
          end
        end
      end
      search.spent = search.spent + (part[2] - x0) * 6
    end
  end
  local list = state.list
  list[#list + 1] = best
  search.halves[r * 2 + (way == 1 and 1 or 0)] = half
  local upper = way == -1 and search.halves[(r - 2 * size - 2) * 2 + 1]
  if upper and half then
    local value = upper.value + half.value - values.exit - values.tile * (abs(upper.x - half.x) / 2 + 1)
    list[#list + 1] = { kind = "split", r = r, value = value, up = 3 * size + 2, down = size, halves = { upper, half } }
  end
end

-- The drills of a woven row on line r, and their value. phase: which columns have the pairs.
local function weave(search, r, phase)
  local size, grid, fit, most, worth, spec = search.size, search.grid, search.fit, search.most, search.worth, search.spec
  local line, values = rows.line(search, r), search.values
  local part = line.direct
  if not part then return 0, {} end
  local half, list, value, count = (size - 1) / 2, {}, 0, { 0, 0 }
  local function add(x, y, out, side, inline)
    if x < grid.x0 or x + size - 1 > grid.x1 or y < grid.y0 or y + size - 1 > grid.y1 then return end
    local ore = fit[geometry.key(grid, x, y)]
    if not ore or line.under[out] or out < part[1] or out > part[2] or count[side] >= most then return end
    if inline then
      if x - 1 < part[1] or x + size >= part[2] then return end
      for i = x - 2, x + size + 1 do
        if line.under[i] then return end
      end
    end
    value = value + ore + worth[count[side] + 1] - worth[count[side]]
    count[side] = count[side] + 1
    list[#list + 1] = { x = x, y = y, out = out, side = side, inline = inline }
  end
  for x = part[1] - size - (part[1] - size - phase) % (2 * size), part[2], 2 * size do
    add(x, r - size, x + half, 1)
    add(x, r + 1, x + half, 2)
    -- It stands on the belt, and faces east. Mirrored, it fills the left side.
    add(x + size, r - half, x + 2 * size, spec.can_mirror and count[1] < count[2] and 1 or 2, true)
  end
  search.spent = search.spent + (part[2] - part[1]) / size * 2
  return value - values.exit - values.tile * (part[2] - max(part[1], search.field.ore.x0)), list
end

-- Works out a part of what line r can be used for. Returns true once the line is done.
local function step_line(search, r)
  local state = search.line_state
  if not state then
    state = { list = {}, east = {} }
    search.line_state = state
    plain_options(search, r, state)
    return false
  end
  -- Belts that stop at the shore are never split, and big poles are placed without looking at that.
  if not state.ways and not search.may_end_early and not search.is_quick then
    state.ways = 1
    split_options(search, r, -1, state)
    return false
  elseif state.ways == 1 then
    state.ways = 2
    split_options(search, r, 1, state)
    return false
  end
  search.options[r] = state.list
  search.line_state = nil
  local size, grid = search.size, search.grid
  if search.can_weave and r - size > grid.y0 and r + size < grid.y1 then
    for phase = 0, 2 * size - 1 do search.weaves[r * 2 * size + phase] = (weave(search, r, phase)) end
  end
  return true
end

-- Picks the best set of rows that don't overlap, from the top down. Returns them, and their value.
local function choose(search, with_leads)
  local size, grid = search.size, search.grid
  local top, bottom = grid.y0 + 1, grid.y1 - 1
  local by_end = {} -- the ways to use a line, by the last line that they take up
  for r = top, bottom do
    for _, option in ipairs(search.options[r]) do
      local stop = r + option.down
      if option.value > 0 and (with_leads or not option.leads) and r - option.up >= top and stop <= bottom then
        by_end[stop] = by_end[stop] or {}
        table.insert(by_end[stop], option)
      end
    end
  end
  -- best[y]: what the lines up to y are worth. Woven rows fit into each other, so they stand
  -- closer together than others, if their pairs are in the right columns.
  local best, from = { [top - 1] = 0 }, {}
  local apart, phases = (3 * size + 1) / 2, 2 * size
  local woven, follows = {}, {}
  for y = top, bottom do
    best[y] = best[y - 1]
    local r = y - size
    if search.can_weave and r - size >= top then
      woven[r], follows[r] = {}, {}
      for phase = 0, phases - 1 do
        local alone = best[r - size - 1]
        local after = woven[r - apart] and woven[r - apart][(phase + size) % phases] or -huge
        woven[r][phase] = search.weaves[r * phases + phase] + max(alone, after)
        follows[r][phase] = after > alone
        if woven[r][phase] > best[y] + 1e-9 then
          best[y], from[y] = woven[r][phase], { kind = "woven", r = r, phase = phase }
        end
      end
    end
    for _, option in ipairs(by_end[y] or {}) do
      local value = best[option.r - option.up - 1] + option.value
      if value > best[y] + 1e-9 then best[y], from[y] = value, option end
    end
  end
  search.spent = search.spent + (bottom - top) * (search.can_weave and phases or 1)

  local chosen, y = {}, bottom
  while y >= top do
    local option = best[y] > best[y - 1] and from[y]
    if not option then
      y = y - 1
    elseif option.kind == "woven" then
      local r, phase, is_last = option.r, option.phase, false
      repeat
        local value, list = weave(search, r, phase)
        if value > 0 and #list > 0 then chosen[#chosen + 1] = { kind = "woven", r = r, drills = list } end
        is_last = not follows[r][phase]
        y = r - size - 1
        r, phase = r - apart, (phase + size) % phases
      until is_last
    else
      chosen[#chosen + 1] = option
      y = option.r - option.up - 1
    end
  end
  return chosen, best[bottom]
end

-- Does some of the search. Returns true once `chosen` and `value` are there. If it can be worth
-- more with parts of rows that look for their own way out, `with_leads` has the same for that.
function rows.step(search)
  if not search.stage then
    start_fit(search)
    search.stage = "fit"
  elseif search.stage == "fit" then
    if step_fit(search) then search.stage, search.r = "lines", search.grid.y0 + 1 end
  elseif search.stage == "lines" then
    if step_line(search, search.r) then
      search.r = search.r + 1
      if search.r >= search.grid.y1 then search.stage = "choose" end
    end
  else
    search.chosen, search.value = choose(search)
    if search.has_leads then
      local chosen, value = choose(search, true)
      if value > search.value + 1e-9 then search.with_leads = { chosen = chosen, value = value } end
    end
    -- The rest is only needed to get here.
    search.options, search.weaves, search.halves, search.stage = nil, nil, nil, nil
    return true
  end
  return false
end

-- Turns the chosen rows into { drills, belts, turns }.
-- Rows of the kind "fixed" are from planner/auto_sparse.lua, and have their drills already.
--   drills: each with its row, the column `out` where it drops, the side, and the id of its belt
--   belts: each with id, y, first, last, and the last_drop on it
--   turns: the pieces of belt that go up or down
function rows.build(search)
  local size, spec, finish = search.size, search.spec, search.finish
  local plan = { drills = {}, belts = {}, turns = {} }

  local function add_drill(belt, x, y, out, side, inline)
    local tiles, rate = reach_of(search, x, y)
    plan.drills[#plan.drills + 1] = {
      x = x, y = y, out = out, row = belt.y, side = side, lane = belt.id, inline = inline, tiles = tiles, rate = rate,
      facing = inline and EAST or side == 1 and SOUTH or NORTH, mirror = inline and side == 1 or nil,
    }
    belt.first, belt.last_drop = min(belt.first, out), max(belt.last_drop, out)
  end
  local count = 0
  local function new_belt(y)
    count = count + 1
    return { id = count, y = y, first = huge, last_drop = -huge }
  end
  -- Adds the drills that `trace` finds.
  local function add_side(belt, side, ...)
    for _, x in ipairs(trace(search, belt.y, side, ...)) do
      add_drill(belt, x, side == 1 and belt.y - size or belt.y + 1,
        x + (side == 1 and spec.out_south or spec.out_north), side)
    end
  end
  local function keep(belt, last)
    if belt.first == huge then return false end
    belt.last = last or belt.last_drop
    plan.belts[#plan.belts + 1] = belt
    return true
  end
  local function add_part(r, part, sides, last)
    local belt = new_belt(r)
    for side = 1, 2 do
      if sides[side] then add_side(belt, side, part[1], part[2], -1, -huge) end
    end
    if keep(belt, last) then return belt end
  end

  local function add_split(option)
    local joined = {}
    for _, half in ipairs(option.halves) do
      local west, east, crossed, other = new_belt(half.r), new_belt(half.r), half.crossed, 3 - half.crossed
      local counts = #option.halves == 2 and half.counts or {}
      if counts[crossed] ~= 0 then
        add_side(west, crossed, half.part[1], half.part[2], 1, half.x, counts[crossed])
      end
      if counts[other] ~= 0 then
        add_side(west, other, half.part[1], half.part[2], 1, half.column, counts[other])
      end
      if half.direct then
        add_side(east, crossed, half.direct[1], half.direct[2], -1, half.x + 1)
        add_side(east, other, half.direct[1], half.direct[2], -1, half.column)
      end
      west.is_joining = true
      if keep(west, half.x - 1) then
        for i = 0, size do
          plan.turns[#plan.turns + 1] = {
            x = half.x, y = half.r + half.way * i, kind = "belt", direction = half.way == 1 and SOUTH or NORTH,
          }
        end
        joined[#joined + 1] = { id = west.id, x = half.x, y = half.r + half.way * (size + 1) }
      end
      keep(east, finish)
    end
    if #joined == 0 then return end
    local a, b = joined[1], joined[2] or joined[1]
    local shared = new_belt(a.y)
    -- With a tile behind it, a belt that comes from the side only fills the lane on its side.
    shared.first = min(a.x, b.x) - (a.x ~= b.x and 1 or 0)
    shared.last, shared.joined, shared.least_last = finish, joined, max(a.x, b.x) + 1
    plan.belts[#plan.belts + 1] = shared
  end

  for _, option in ipairs(search.chosen) do
    for _, lead in ipairs(option.leads or {}) do
      local belt = add_part(option.r, lead.part, lead.sides)
      if belt then belt.is_lead = true end
    end
    if option.kind == "row" then
      add_part(option.r, option.part, option.sides, option.part[2])
    elseif option.kind == "split" then
      add_split(option)
    elseif option.kind == "fixed" then
      local by_part = {}
      for _, drill in ipairs(option.drills) do
        local part, side = drill.part, drill.side
        if not by_part[part[1]] then by_part[part[1]] = { part = part, belt = new_belt(option.r) } end
        add_drill(by_part[part[1]].belt, drill.x, side == 1 and option.r - size or option.r + 1,
          drill.x + (side == 1 and spec.out_south or spec.out_north), side)
      end
      local direct = rows.line(search, option.r).direct
      for _, part in ipairs(rows.line(search, option.r).parts) do
        local own = by_part[part[1]]
        if own then
          keep(own.belt, part == direct and part[2] or nil)
          own.belt.is_lead = part ~= direct or nil
        end
      end
    elseif option.kind == "woven" then
      local belt = new_belt(option.r)
      for _, drill in ipairs(option.drills) do add_drill(belt, drill.x, drill.y, drill.out, drill.side, drill.inline) end
      keep(belt, rows.line(search, option.r).direct[2])
    end
  end
  return plan
end

return rows
