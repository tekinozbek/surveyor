-- Turns an ore patch and a set of options into mining layouts.
--
-- This file never touches the game world. It takes plain tables and returns
-- plain tables, so it runs under a normal Lua 5.2 interpreter for testing.
--
-- request = {
--   resources = { { x, y, name, amount, is_foreign }, ... }   tile coordinates (top-left corner).
--           No drill reaches a tile with is_foreign, also if ores may be mixed
--   blocked   = { { x, y }, ... }                 tiles nothing may be built on
--   existing  = what new belts and pipes must not connect to, see planner/existing.lua
--   target    = "iron-ore"                        default: the most common ore
--   allow_mixed = false                           may drills also reach other ores?
--   drill = { name, size, radius, speed, electric, output_x, productivity, can_mirror,
--           modules }. A mirrored drill that drops in line with a belt fills its left side.
--           speed and productivity count its modules, which only get passed on to the plan
--   belt  = { name, throughput, underground, underground_distance }
--   pole  = { name, size, supply, wire }          supply: centre to edge, in tiles
--   pipe  = { name, underground, underground_distance }   only if the ore needs a fluid.
--           The drill then needs `fluid_ports`, see pipes.ports_of.
--   fluid_ores = { ["uranium-ore"] = true }       the ores that need the fluid. Default: all.
--           A drill that reaches none of them has no pipe connections in the game.
--   mining_time = 1                               number, or a table by ore name
--   direction = "north" | "east" | "south" | "west" | "auto"
--   style     = one of layout.styles               default: all of them
--   goal      = "default" | "output" | "economy"
--   limit_to_belt = false                         leave out drills the belt has no room for
-- }
--
-- layout.plan(request) returns { best = plan, plans = { plan, ... } }, or nil and
-- an error code. `plans` holds the best plan of each style, best first. `unfit` says why, as
-- an error code, for each style that can't work with this equipment. If the plan of the Auto
-- style is the one of another style, `made_from` says which.
--
-- To spread the work over several ticks, call layout.start once and layout.step
-- until it returns true. layout.partial gives the plan of one style before the others are
-- done. A job is plain data, so it can live in `storage`.

local geometry = require("planner.geometry")
local belts = require("planner.belts")
local poles = require("planner.poles")
local pipes = require("planner.pipes")
local pockets = require("planner.pockets")
local effort = require("planner.effort")
local existing = require("planner.existing")
local auto = require("planner.auto")
local shorten = require("planner.shorten")
local lasting = require("planner.lasting")

local layout = {}

-- Auto mixes the others, see planner/auto.lua. It is never worse than the best of them.
layout.styles = { "compact", "standard", "sparse", "tight", "woven", "auto" }
layout.goals = { "default", "output", "economy" }

local NORTH, EAST, SOUTH, WEST = 0, 4, 8, 12

-- In these styles poles stand in the rows of belts, which tunnel under them.
local HAS_POLES_IN_ROWS = { tight = true, woven = true }

local WEIGHTS = {
  default = { output = 1.0, coverage = 1.5, drills = 0.35, belts = 0.05 },
  output = { output = 3.0, coverage = 1.0, drills = 0.10, belts = 0.02 },
  economy = { output = 0.2, coverage = 3.0, drills = 1.00, belts = 0.10 },
}

-- What Auto goes by. lasting: see auto.output_of.
local AUTO_WEIGHTS = {
  default = { output = 1.0, coverage = 1.5, drills = 0.35, belts = 0.05, lasting = 0.75 },
  output = { output = 3.0, coverage = 1.0, drills = 0.10, belts = 0.02, lasting = 0.5 },
  economy = { lasting = 1, output = 0.2, drills = 1.00, belts = 0.01, exit = 0.5, small = 0.3, island = 0.01, by_tiles = true },
}

-- With few drills Auto should still reach all the ore, so there a single tile is worth this many
-- drills. The price of a drill, in tiles, grows with its size.
local DRILLS_FOR_TILE = 1.5

-- A drill must reach ore on at least this share of its mining area.
local MIN_ORE_SHARE = 0.12

-- How many candidates of each style and direction can get belts and poles before the final
-- choice. With several directions, the best candidate of each comes first, and only this many
-- directions get to finish the others.
local FINALISTS, BEST_DIRECTIONS = 3, 2

-- A direction gets no finalists if its best candidate scores less than this share of the best
-- one of all. Those rarely win, and take the longest, because so much ore is left to reach.
local WORTH_FINISHING = 0.75

-- The same for the result of a direction, to get more than one finalist.
local WORTH_MORE = 0.95

-- If the pockets of a finalist took more work than this, others like it aren't worth the wait.
local TOO_SLOW_FOR_MORE = 100000

-- A finalist is given up if its pockets took this many times the work of the best one so far,
-- and it still scores less than this share of that one.
local TOO_MUCH_WORK, TOO_FAR_BEHIND = 3, 0.9

-- How much work things are, see planner/effort.lua.
-- For each tile and each ore of a new field:
local FIELD_WORK, ORE_WORK = 0.3, 2
-- For a candidate, each place it tries for a drill, and each tile that its drills reach:
local CANDIDATE_WORK, TRY_WORK, REACH_WORK = 200, 0.8, 0.8
-- For a piece of a finalist that looks at all of it, for each tile that its drills reach:
local FINISH_WORK, FINISH_REACH_WORK = 1000, 1.5

-- With pipes, making room for a belt means to finish the candidate again. This is how often. The last
-- time, all drills of that belt go.
local MOST_RETRIES = 4

-- Trying every position of a style in one direction may take this much work. For more, see
-- thin_out.
local MOST_WORK = 100000

local function contains(list, value)
  for _, item in ipairs(list) do
    if item == value then return true end
  end
  return false
end

local function is_positive(value)
  return type(value) == "number" and value > 0 and value < math.huge
end

local function is_size(value)
  return is_positive(value) and value % 1 == 0
end

local function check(request)
  if type(request.resources) ~= "table" or #request.resources == 0 then return "no-resources" end
  local drill, belt, pole = request.drill, request.belt, request.pole
  if not drill or not is_size(drill.size) or not is_positive(drill.radius)
    or not is_positive(drill.speed) then return "bad-drill" end
  if not belt or not is_positive(belt.throughput) then return "bad-belt" end
  if drill.electric ~= false and (not pole or not is_size(pole.size)
    or not is_positive(pole.supply) or not is_positive(pole.wire)) then return "bad-pole" end
  if request.pipe and (not drill.fluid_ports or #drill.fluid_ports == 0) then return "bad-drill" end
  if request.style and not contains(layout.styles, request.style) then return "bad-style" end
  if request.goal and not WEIGHTS[request.goal] then return "bad-goal" end
  if request.direction and request.direction ~= "auto"
    and not geometry.directions[request.direction] then return "bad-direction" end
end

-- Returns why a style can't work with the equipment, as an error code, or nil if it can.
local function find_misfit(request, style)
  if not HAS_POLES_IN_ROWS[style] then return nil end
  local size, is_electric = request.drill.size, request.drill.electric ~= false
  local longest = request.belt.underground and request.belt.underground_distance - 1 or 0
  if style == "woven" then
    -- One drill in three stands on top of the belt, and gets no fluid from the others.
    -- It also has to drop in line with the belt that it stands on.
    if size % 2 == 0 or math.abs(request.drill.output_x or 0) >= 0.5 then return "needs-odd-drill" end
    if request.pipe then return "no-fluid" end
    if longest < size then return "needs-longer-tunnel" end
  end
  if is_electric and request.pole.size > 1 then return "needs-small-pole" end
  if is_electric and longest < 1 then return "needs-longer-tunnel" end
end

-- The styles that can't work with the equipment, each with the reason. This is quick, and says
-- nothing about the patch.
function layout.misfits(request)
  local misfits = {}
  if check(request) then return misfits end
  for _, style in ipairs(layout.styles) do misfits[style] = find_misfit(request, style) end
  return misfits
end

local function most_common_ore(resources)
  local counts, best = {}, nil
  for _, ore in ipairs(resources) do
    local count = (counts[ore.name] or 0) + 1
    counts[ore.name] = count
    if not best or count > counts[best] then best = ore.name end
  end
  return best
end

-- How many tiles around the ore a plan can use. That is wide enough for a drill that reaches
-- any of it to have its whole mining area inside.
local function margin_of(size, reach_last, pole_size)
  return size + reach_last + pole_size + 1
end

function layout.margin(drill, pole)
  local _, last = geometry.mining_span(drill.size, drill.radius)
  return margin_of(drill.size, last, pole and pole.size or 0)
end

-- Everything about the patch that depends on which way the belts flow. The sums are added
-- by step_field.
local function new_field(job, flow)
  local spec = job.spec
  local ores, x0, y0, x1, y1 = {}, math.huge, math.huge, -math.huge, -math.huge
  for i, ore in ipairs(job.ores) do
    local x, y = geometry.to_canonical(flow, ore.x, ore.y)
    ores[i] = { x = x, y = y, ore = ore }
    if ore.wanted then
      x0, y0 = math.min(x0, x), math.min(y0, y)
      x1, y1 = math.max(x1, x), math.max(y1, y)
    end
  end

  local pad = margin_of(spec.size, spec.reach_last, spec.pole_size)
  local grid = geometry.new_grid(x0 - pad, y0 - pad, x1 + pad, y1 + pad)
  local wanted, amounts, times, foreign, blocked, wet = {}, {}, {}, {}, {}, {}
  for _, tile in ipairs(ores) do
    if geometry.contains(grid, tile.x, tile.y) then
      local key = geometry.key(grid, tile.x, tile.y)
      if tile.ore.wanted then
        wanted[key], amounts[key], times[key] = 1, tile.ore.amount, tile.ore.time
        if tile.ore.needs_fluid then wet[key] = 1 end
      else
        foreign[key] = 1
      end
    end
  end
  for _, tile in ipairs(job.blocked) do
    local x, y = geometry.to_canonical(flow, tile.x, tile.y)
    if geometry.contains(grid, x, y) then blocked[geometry.key(grid, x, y)] = 1 end
  end

  -- What to add to a drill's own key to get the key of each tile it mines.
  local reach_offsets = {}
  for dy = spec.reach_first, spec.reach_last do
    for dx = spec.reach_first, spec.reach_last do
      reach_offsets[#reach_offsets + 1] = dy * grid.width + dx
    end
  end

  return {
    flow = flow, grid = grid, amounts = amounts, blocked = blocked, tried = 0,
    existing = existing.read(job.existing, grid, flow), reach_offsets = reach_offsets,
    ore = { x0 = x0, y0 = y0, x1 = x1, y1 = y1 },
    to_sum = {
      amount_sums = amounts, wanted_sums = wanted, time_sums = times, foreign_sums = foreign, blocked_sums = blocked, wet_sums = wet,
    },
  }
end

local SUMS = { "amount_sums", "wanted_sums", "time_sums", "foreign_sums", "blocked_sums", "wet_sums" }

-- Does a part of making the fields. Returns true once all are done.
local function step_field(job)
  local field = job.fields[#job.fields]
  if not field or not field.to_sum then
    if #job.fields == #job.flows then return true end
    job.fields[#job.fields + 1] = new_field(job, geometry.directions[job.flows[#job.fields + 1]])
    return false
  end
  for _, name in ipairs(SUMS) do
    if not field[name] then
      field[name] = geometry.sum_table(field.grid, field.to_sum[name])
      return false
    end
  end
  field.to_sum = nil
  return false
end

-- Do poles in a repeating pattern power every drill? They stand `pitch` tiles apart, in lines
-- that are `block` tiles apart and have their centre at height `center`. Each block has
-- `count` pairs of drill rows, `apart` tiles from one to the next, from height 0.
local function powers_all(spec, count, apart, block, pitch, center)
  -- A drill fits between the areas of two poles if there is this much room.
  if pitch - 2 * spec.supply >= spec.size then return false end
  for pair = 0, count - 1 do
    for side = 0, 1 do
      local top = pair * apart + side * (spec.size + 1)
      local is_reached = false
      for line = center - block, center + block, block do
        if top < line + spec.supply and top + spec.size > line - spec.supply then is_reached = true end
      end
      if not is_reached then return false end
    end
  end
  return true
end

-- The widest patterns whose gaps for poles are only in some rows of drills, as spacings.
-- sides: whether a gap is in one row of a pair, or in both. Poles that reach far need fewer
-- gaps. Returns none if every pair needs one in both rows.
local function find_wide(spec, sides)
  local size, pole, list = spec.size, spec.pole_size, {}
  local pair = 2 * size + 1
  local per_side = math.ceil((spec.supply - pole / 2) / size)
  if pole > size or per_side < 1 then return list end
  for every = 1, math.floor(spec.wire / pair) do
    local best
    for group = 1, 2 * per_side do
      local pitch = group * size + pole
      for top = 0, sides == 1 and size - pole or 0 do
        local center = top + pole / 2
        if pitch <= spec.wire and (every > 1 or sides == 1)
          and powers_all(spec, every, pair, every * pair, pitch, center) then best = group end
      end
    end
    if best then list[#list + 1] = { group = best, gap = pole, aisle = 0, every = every, sides = sides } end
  end
  return list
end

-- The most pairs of rows that can share one aisle for poles, with the pairs `inner` tiles
-- apart otherwise. Returns nil if that is only one.
local function find_shared_aisle(spec, inner, aisle)
  local apart, most = 2 * spec.size + 1 + inner, nil
  for every = 2, math.floor(spec.wire / apart) do
    local block = every * apart - inner + aisle
    if block <= spec.wire and powers_all(spec, every, apart, block, 0, -aisle / 2) then most = every end
  end
  return most
end

-- The spacings each style tries. `group` drills stand side by side, then a gap. `aisle`
-- separates one belt's drills from the next belt's. With `every`, only one in that many
-- pairs of rows has the gap or aisle, and with `sides` = 1 only one row of the pair has
-- the gap. With `inner`, the other aisles are that wide, and all rows have the gap.
local function spacings(style, spec)
  local list = {}
  local spare = spec.span - spec.size
  if style == "compact" then
    list[1] = { group = 1, gap = 0, aisle = spec.pole_size }
    if spec.pole_size > 0 then
      list[1].every = find_shared_aisle(spec, 0, spec.pole_size)
      local wide = find_wide(spec, 1)
      list[2] = wide[#wide]
    end
  elseif style == "standard" then
    if spec.pole_size == 0 then
      list[1] = { group = 1, gap = 0, aisle = 0 }
    else
      local per_side = math.max(1, math.ceil((spec.supply - spec.pole_size / 2) / spec.size))
      for group = 1, math.min(6, per_side * 2) do
        if group == 1 or group * spec.size + spec.pole_size <= spec.wire then
          list[#list + 1] = { group = group, gap = spec.pole_size, aisle = 0 }
        end
      end
      local wide = find_wide(spec, 2)
      list[#list + 1] = wide[#wide]
    end
  else
    local widest = math.max(spare, spec.pole_size)
    list[1] = { group = 1, gap = widest, aisle = spare }
    local half = math.floor(spare / 2)
    if half > 0 and widest > half then
      -- The poles need room in the gaps or in the aisles, not in both.
      if spec.pole_size <= half then list[#list + 1] = { group = 1, gap = half, aisle = half } end
      if spec.pole_size <= spare then list[#list + 1] = { group = 1, gap = half, aisle = spare } end
      if spec.pole_size > half then
        local every = find_shared_aisle(spec, half, spec.pole_size)
        if every then
          list[#list + 1] = { group = 1, gap = half, aisle = spec.pole_size, every = every, inner = half }
        end
      end
    end
  end
  return list
end

local function add_candidates(job, list, field_index, style)
  local size = job.spec.size
  local function add(candidate)
    candidate.field, candidate.style = field_index, style
    list[#list + 1] = candidate
  end
  if style == "tight" then
    for oy = 0, 2 * size do add({ oy = oy }) end
    return
  elseif style == "woven" then
    for oy = 0, 3 * size do
      for ox = 0, 2 * size - 1 do
        for _, facing in ipairs({ EAST, WEST }) do add({ ox = ox, oy = oy, facing = facing }) end
      end
    end
    return
  end
  for _, spacing in ipairs(spacings(style, job.spec)) do
    local pitch = spacing.group * size + spacing.gap
    local inner = spacing.inner or 0
    local period = (spacing.every or 1) * (2 * size + 1 + inner) - inner + spacing.aisle
    for oy = 0, period - 1 do
      for ox = 0, pitch - 1 do
        add({ spacing = spacing, pitch = pitch, period = period, ox = ox, oy = oy })
      end
    end
  end
end

-- Adds the drill at (x, y) if it fits and reaches enough ore. facing: only for a drill that
-- stands in the row of its belt.
local function try_drill(job, field, list, lane, side, x, y, out, facing)
  local spec, grid = job.spec, field.grid
  field.tried = field.tried + 1
  local size, first, last = spec.size, spec.reach_first, spec.reach_last
  local tiles = geometry.sum(grid, field.wanted_sums, x + first, y + first, x + last, y + last)
  if tiles < spec.min_tiles then return end
  if geometry.sum(grid, field.blocked_sums, x, y, x + size - 1, y + size - 1) > 0 then return end
  if geometry.sum(grid, field.foreign_sums, x + first, y + first, x + last, y + last) > 0 then return end
  local takes_fluid = job.pipe
    and geometry.sum(grid, field.wet_sums, x + first, y + first, x + last, y + last) > 0 or nil
  if takes_fluid and next(field.existing.openings) and existing.touches(field.existing, grid, pipes.ports_of(
    job.drill.fluid_ports, size, x, y, facing or side == 1 and SOUTH or NORTH)) then return end
  local time = geometry.sum(grid, field.time_sums, x + first, y + first, x + last, y + last) / tiles
  list[#list + 1] = {
    x = x, y = y, out = out, lane = lane, side = side, tiles = tiles, rate = spec.speed / time,
    row = facing and y + (size - 1) / 2 or side == 1 and y + size or y - 1, facing = facing,
    mirror = facing and side == 1 or nil, takes_fluid = takes_fluid,
  }
end

-- Rows with no gaps at all. Each side of each belt has the offset that fits the most drills.
local function generate_tight(job, field, candidate)
  local spec, ore, drills, lane = job.spec, field.ore, {}, 0
  local size, first, last = spec.size, spec.reach_first, spec.reach_last
  for row = ore.y0 - size - last + candidate.oy - 2 * size - 1, ore.y1 + size - first + 1, 2 * size + 1 do
    lane = lane + 1
    for side = 1, 2 do
      local best, best_tiles = {}, 0
      for ox = 0, size - 1 do
        local list, tiles = {}, 0
        for x = ore.x0 - last + ox - size, ore.x1 - first, size do
          try_drill(job, field, list, lane, side, x, side == 1 and row - size or row + 1,
            x + (side == 1 and spec.out_south or spec.out_north))
        end
        for _, drill in ipairs(list) do tiles = tiles + drill.tiles end
        if #list > #best or #list == #best and tiles > best_tiles then best, best_tiles = list, tiles end
      end
      for _, drill in ipairs(best) do drills[#drills + 1] = drill end
    end
  end
  return drills
end

-- Rows that reach into each other. Along a belt, a pair of drills on both sides of it takes
-- turns with one drill on top of it, which the belt tunnels under. The next row is shifted, so
-- that its pairs fill the space above and below those drills.
local function generate_woven(job, field, candidate)
  local spec, ore, drills, lane, last_inline = job.spec, field.ore, {}, 0, 0
  local size, first, last = spec.size, spec.reach_first, spec.reach_last
  local half, apart, facing = (size - 1) / 2, (3 * size + 1) / 2, candidate.facing
  for row = ore.y0 - size - last + candidate.oy - 2 * apart, ore.y1 + size - first + 1, apart do
    lane = lane + 1
    for x = ore.x0 - last + candidate.ox - 3 * size + lane % 2 * size, ore.x1 - first + size, 2 * size do
      try_drill(job, field, drills, lane, 1, x, row - size, x + half)
      try_drill(job, field, drills, lane, 2, x, row + 1, x + half)
      -- What drops in line with the belt lands on its right side, like from the south. A mirrored
      -- drill drops on the left side, so taking turns fills both the same.
      local before = drills[last_inline]
      local side = spec.can_mirror and before and before.lane == lane and 3 - before.side or 2
      if facing == EAST then
        try_drill(job, field, drills, lane, side, x - size, row - half, x, EAST)
      else
        try_drill(job, field, drills, lane, side, x + size, row - half, x + size - 1, WEST)
      end
      if drills[#drills] and drills[#drills].facing then last_inline = #drills end
    end
  end
  return drills
end

local function generate(job, field, candidate)
  if candidate.style == "tight" then return generate_tight(job, field, candidate) end
  if candidate.style == "woven" then return generate_woven(job, field, candidate) end
  local spec, drills = job.spec, {}
  local size, first, last = spec.size, spec.reach_first, spec.reach_last
  local ore = field.ore
  local pitch, period, spacing = candidate.pitch, candidate.period, candidate.spacing
  local x_start = ore.x0 - last + candidate.ox - pitch
  local lane = 0
  local function fill(side, row, has_gaps)
    local y, out = side == 1 and row - size or row + 1, side == 1 and spec.out_south or spec.out_north
    local group, step = spacing.group, pitch
    if not has_gaps then group, step = 1, size end
    for x_group = x_start, ore.x1 - first, step do
      for i = 0, group - 1 do
        local x = x_group + i * size
        try_drill(job, field, drills, lane, side, x, y, x + out)
      end
    end
  end
  for block = ore.y0 - size - last + candidate.oy - period, ore.y1 + size - first + 1, period do
    for pair = 0, (spacing.every or 1) - 1 do
      lane = lane + 1
      local row = block + pair * (2 * size + 1 + (spacing.inner or 0))
      local has_gaps = pair == 0 or spacing.inner ~= nil
      fill(1, row, has_gaps)
      fill(2, row, has_gaps and spacing.sides ~= 1)
    end
  end
  return drills
end

local function poorest_first(a, b)
  if a.tiles ~= b.tiles then return a.tiles < b.tiles end
  if a.y ~= b.y then return a.y < b.y end
  return a.x < b.x
end

-- Removes drills whose ore the others already reach.
local function drop_redundant(field, drills)
  local count, amounts, offsets = {}, field.amounts, field.reach_offsets
  for _, drill in ipairs(drills) do
    local base = geometry.key(field.grid, drill.x, drill.y)
    for i = 1, #offsets do
      local key = base + offsets[i]
      if amounts[key] then count[key] = (count[key] or 0) + 1 end
    end
  end
  local order, dropped = {}, {}
  for i, drill in ipairs(drills) do order[i] = drill end
  table.sort(order, poorest_first)
  for _, drill in ipairs(order) do
    local base, needed = geometry.key(field.grid, drill.x, drill.y), false
    for i = 1, #offsets do
      if count[base + offsets[i]] == 1 then needed = true break end
    end
    if not needed then
      dropped[drill] = true
      for i = 1, #offsets do
        local key = base + offsets[i]
        if count[key] then count[key] = count[key] - 1 end
      end
    end
  end
  local kept = {}
  for _, drill in ipairs(drills) do
    if not dropped[drill] then kept[#kept + 1] = drill end
  end
  return kept
end

-- Keeps the richest drills until each side of each belt is full.
local function drop_over_capacity(job, drills)
  local order, load, dropped = {}, {}, {}
  for i, drill in ipairs(drills) do order[i] = drill end
  table.sort(order, function(a, b) return poorest_first(b, a) end)
  for _, drill in ipairs(order) do
    local key = drill.lane * 2 + drill.side
    if (load[key] or 0) >= job.spec.side_capacity - 1e-9 then
      dropped[drill] = true
    else
      load[key] = (load[key] or 0) + drill.rate
    end
  end
  local kept = {}
  for _, drill in ipairs(drills) do
    if not dropped[drill] then kept[#kept + 1] = drill end
  end
  return kept
end

-- A drill drops onto the near half of the belt, so each side of a belt fills
-- one belt lane and saturates on its own. has_room: count as if every belt
-- had room for all. is_quick: leave out the output over time.
local function measure(job, field, drills, has_room, is_quick)
  local count, covered, tiles = {}, 0, 0
  local lanes, by_lane = {}, {}
  local amounts, offsets = field.amounts, field.reach_offsets
  for _, drill in ipairs(drills) do
    local base = geometry.key(field.grid, drill.x, drill.y)
    for i = 1, #offsets do
      local key = base + offsets[i]
      local amount = amounts[key]
      if amount then
        if not count[key] then
          tiles = tiles + 1
          covered = covered + amount
        end
        count[key] = (count[key] or 0) + 1
      end
    end
    local lane = by_lane[drill.lane]
    if not lane then
      lane = { 0, 0 }
      by_lane[drill.lane] = lane
      lanes[#lanes + 1] = lane
    end
    lane[drill.side] = lane[drill.side] + drill.rate
  end
  local capacity = job.spec.side_capacity
  local output, potential, saturated, full = 0, 0, 0, 0
  for _, lane in ipairs(lanes) do
    output = output + math.min(lane[1], capacity) + math.min(lane[2], capacity)
    potential = potential + lane[1] + lane[2]
    if lane[1] >= capacity - 1e-9 and lane[2] >= capacity - 1e-9 then full = full + 1 end
    if lane[1] > capacity + 1e-9 or lane[2] > capacity + 1e-9 then saturated = saturated + 1 end
  end
  return {
    drills = #drills, belts = #lanes, saturated_belts = saturated, full_belts = full,
    output = has_room and potential or output, potential_output = potential,
    lasting_output = not is_quick and lasting.output(job, field, drills, count, covered, has_room) or nil,
    belt_use = #lanes > 0 and output / (#lanes * capacity * 2) or 0,
    coverage = covered / job.total_amount, missed_ore = job.total_amount - covered,
    covered_tiles = tiles, ore_tiles = job.total_tiles,
  }
end

local function auto_weights(job, goal)
  local weights = {}
  for name, value in pairs(AUTO_WEIGHTS[goal or job.goal]) do weights[name] = value end
  weights.coverage = weights.coverage or DRILLS_FOR_TILE * weights.drills * job.spec.size * job.spec.size
  return weights
end

local function score(job, stats, weights)
  weights = weights or WEIGHTS[job.goal]
  return weights.output * auto.output_of(stats, weights) / job.reference_output
    + weights.coverage * auto.reached(stats, weights)
    - weights.drills * stats.drills / job.reference_drills
    - weights.belts * stats.belts / job.reference_belts
end

-- The tiles of a row, by x, that have a drill on top of the belt.
local function cover_row(job, lane)
  local covered = {}
  for _, drill in ipairs(lane.drills) do
    if drill.facing then
      for x = drill.x, drill.x + job.spec.size - 1 do covered[x] = true end
    end
  end
  return covered
end

-- Where the rows should end so that none leads into a belt that was there before: a bit
-- further on, if they can all pass under it.
local function avoid_belts(field, lanes, finish, tunnel_distance)
  local grid, there = field.grid, field.existing
  if not next(there.belts) then return finish end
  for x = finish, math.min(grid.x1 - 1, finish + (tunnel_distance or 0)) do
    local is_clear = true
    for _, lane in ipairs(lanes) do
      local key = geometry.key(grid, x, lane.row)
      if there.belts[key + 1] or x > finish and (field.blocked[key] or there.no_belts[key]) then is_clear = false end
    end
    if is_clear then return x end
  end
  return finish
end

local function route_belts(job, field, drills, poles_at)
  local grid, lanes, by_lane, finish = field.grid, {}, {}, -math.huge
  for _, drill in ipairs(drills) do
    local lane = by_lane[drill.lane]
    if not lane then
      lane = { row = drill.row, drills = {} }
      by_lane[drill.lane] = lane
      lanes[#lanes + 1] = lane
    end
    lane.drills[#lane.drills + 1] = drill
    -- A tunnel under the last drill needs a tile to come up.
    finish = math.max(finish, drill.x + job.spec.size - (drill.facing and 0 or 1))
  end
  finish = avoid_belts(field, lanes, finish, job.belt.underground_distance)
  local there = field.existing
  local served = {}
  for _, lane in ipairs(lanes) do
    local function key_at(x) return geometry.key(grid, x, lane.row) end
    local count
    repeat
      count = #lane.drills
      local covered = cover_row(job, lane)
      lane.drills, lane.pieces = belts.route(lane.drills, finish, function(x)
        local key = key_at(x)
        return field.blocked[key] ~= nil or there.no_belts[key] or covered[x] or poles_at and poles_at[key]
      end, job.belt.underground_distance, function(x) return there.belt_lines.level[key_at(x)] end,
        function(x) return there.belts[key_at(x)] end)
      -- Without a drill that stood on the belt, there is less to tunnel under.
    until #lane.drills == count or not next(covered)
    for _, drill in ipairs(lane.drills) do served[#served + 1] = drill end
  end
  return served, lanes
end

-- Rates a candidate, and keeps it if it is one of the best. Returns how much work that was.
local function evaluate(job, finalists, candidate)
  local field = job.fields[candidate.field]
  field.tried = 0
  -- Only the drills that a belt can serve count.
  local drills = route_belts(job, field, generate(job, field, candidate))
  local spent = CANDIDATE_WORK + TRY_WORK * field.tried + REACH_WORK * #drills * #field.reach_offsets
  if #drills == 0 then return spent end
  if candidate.style == "sparse" or job.goal == "economy" then
    drills = drop_redundant(field, drills)
  end
  if job.limit_to_belt then drills = drop_over_capacity(job, drills) end

  local value = score(job, measure(job, field, drills, false, true))
  local position = #finalists + 1
  while position > 1 and value > finalists[position - 1].score do position = position - 1 end
  if position <= FINALISTS then
    table.insert(finalists, position, { score = value, field = candidate.field, candidate = candidate, drills = drills })
    finalists[FINALISTS + 1] = nil
  end
  return spent
end

-- The tiles that drills and belts take up, as a set of geometry.key.
-- has_poles_in_rows: leave out the belts, except where a drill drops its ore.
local function find_taken(job, field, drills, pieces, exits, has_poles_in_rows)
  local spec, grid, taken = job.spec, field.grid, {}
  local function take(x, y) taken[geometry.key(grid, x, y)] = true end
  for _, drill in ipairs(drills) do
    for y = drill.y, drill.y + spec.size - 1 do
      for x = drill.x, drill.x + spec.size - 1 do take(x, y) end
    end
  end
  if has_poles_in_rows then
    for _, drill in ipairs(drills) do take(drill.out, drill.row) end
  else
    for _, piece in ipairs(pieces) do take(piece.x, piece.y) end
  end
  -- Leave room for the player to carry the belts on.
  for _, exit in ipairs(exits) do take(exit.x + 1, exit.y) end
  return taken
end

local function facing_of(drill)
  return drill.facing or drill.side == 1 and SOUTH or NORTH
end

-- What poles.start needs to know about the rows of belts.
local function list_rows(job, field, work)
  local rows, grid, finish = {}, field.grid, -math.huge
  for _, piece in ipairs(work.pieces) do
    finish = math.max(finish, piece.x)
    local row = rows[piece.y]
    if not row then
      row = { first = piece.x, last = piece.x, covered = {}, closed = {}, drops = {}, longest = job.belt.underground_distance - 1 }
      rows[piece.y] = row
    end
    row.first, row.last = math.min(row.first, piece.x), math.max(row.last, piece.x)
  end
  for y, row in pairs(rows) do
    -- What made a row stop short is two tiles away at most. A tunnel to a tile before it would
    -- have to pass under it as well.
    for x = row.first, math.min(finish, row.last + 2) do
      local key = geometry.key(grid, x, y)
      if field.blocked[key] or field.existing.no_belts[key] then row.covered[x] = true end
      if field.existing.belt_lines.level[key] then row.closed[x] = true end
    end
  end
  for _, drill in ipairs(work.drills) do
    local row = rows[drill.row]
    row.drops[drill.out] = true
    if drill.facing then
      for x = drill.x, drill.x + job.spec.size - 1 do row.covered[x] = true end
    end
  end
  return rows
end

-- Starts joining the drills with pipes, so that all that need a fluid get it. Those pass it on
-- to each other where they touch. The others have no pipe connections.
local function start_pipes(job, field, work)
  local spec, grid, ports, line = job.spec, field.grid, {}, -math.huge
  work.wet_drills = {}
  for _, drill in ipairs(work.drills) do
    if drill.takes_fluid then
      work.wet_drills[#work.wet_drills + 1] = drill
      ports[#ports + 1] = pipes.ports_of(job.drill.fluid_ports, spec.size, drill.x, drill.y, facing_of(drill))
    end
  end
  local groups, members = pipes.group(grid, ports)
  -- Stay out of the way where the belts leave.
  local closed = {}
  for key in pairs(work.taken) do closed[key] = true end
  for _, piece in ipairs(work.pieces) do closed[geometry.key(grid, piece.x, piece.y)] = true end
  for key in pairs(field.blocked) do closed[key] = true end
  for key in pairs(field.existing.openings) do closed[key] = true end
  for _, exit in ipairs(work.exits) do line = math.max(line, exit.x) end
  for y = grid.y0, grid.y1 do
    for x = math.max(line + 1, grid.x0), grid.x1 do closed[geometry.key(grid, x, y)] = true end
  end
  work.ports, work.members = ports, members
  return pipes.start(grid, groups, closed, job.pipe.underground_distance, field.existing.pipe_lines)
end

-- Adds the finished pipes to the taken tiles. Returns the drills they don't reach.
local function finish_pipes(job, field, work)
  local grid, lost = field.grid, {}
  local result = pipes.result(work.pipes)
  for _, list in ipairs({ result.pipes, result.tunnels }) do
    for _, pipe in ipairs(list) do work.taken[geometry.key(grid, pipe.x, pipe.y)] = true end
  end
  for group in pairs(result.lost) do
    for _, i in ipairs(work.members[group]) do lost[work.wet_drills[i]] = true end
  end
  work.pipes, work.piped = nil, result
  return lost
end

-- Returns the poles and the set of drills without power, or nil if the poles can't
-- be connected. work: finished work from poles.start, or nil if no poles are needed.
local function finish_poles(work, drills)
  if not work then return {}, {} end
  local placed, unpowered, connected = poles.result(work)
  if not connected then return nil end
  local lost = {}
  for i, drill in ipairs(drills) do
    if unpowered[i] then lost[drill] = true end
  end
  return placed, lost
end

local function without(drills, lost)
  local kept = {}
  for _, drill in ipairs(drills) do
    if not lost[drill] then kept[#kept + 1] = drill end
  end
  return kept
end

-- Turns finished work and its poles into entities in world coordinates.
local function build_plan(job, field, style, work, placed, stats)
  local spec, flow, entities = job.spec, field.flow, {}
  local drills, pieces = work.drills, work.pieces
  local function add(kind, name, x, y, size, direction, from, modules, mirror)
    local cx, cy = geometry.world_center(flow, x, y, size)
    entities[#entities + 1] = {
      kind = kind, name = name, x = cx, y = cy, size = size,
      direction = direction and geometry.world_direction(flow, direction) or nil,
      from = from and geometry.world_direction(flow, from) or nil, modules = modules, mirror = mirror,
    }
  end
  for _, drill in ipairs(drills) do
    add("drill", job.drill.name, drill.x, drill.y, spec.size, facing_of(drill), nil, job.drill.modules, drill.mirror)
  end
  for _, piece in ipairs(pieces) do
    local name = piece.kind == "belt" and job.belt.name or job.belt.underground
    add(piece.kind, name, piece.x, piece.y, 1, piece.direction or EAST, piece.from)
  end
  if work.piped then
    local touching = {}
    for _, list in ipairs(work.ports) do
      for _, port in ipairs(list) do touching[#touching + 1] = port end
    end
    stats.pipes = pipes.add_to_plan(entities, job.pipe, work.piped, touching, flow)
  end
  for _, pole in ipairs(placed) do add("pole", job.pole.name, pole.x, pole.y, spec.pole_size) end
  stats.poles, stats.belt_tiles = #placed, #pieces
  return { style = style, flow = flow, stats = stats, entities = entities, pole = job.pole and job.pole.name }
end

-- Lays the belts of a pattern: one straight belt for each row.
local function lay_pattern(job, finalist, poles_at)
  local drills, lanes = route_belts(job, job.fields[finalist.field], finalist.drills, poles_at)
  finalist.drills = drills
  local pieces, exits = {}, {}
  for _, lane in ipairs(lanes) do
    for _, piece in ipairs(lane.pieces) do
      piece.y = lane.row
      pieces[#pieces + 1] = piece
    end
    exits[#exits + 1] = lane.pieces[#lane.pieces]
  end
  return drills, pieces, exits
end

-- Starts reaching for the ore that the pattern leaves out.
local function start_pockets(job, field, work, placed)
  local spec, taken = job.spec, {}
  for key in pairs(work.taken) do taken[key] = true end
  for _, pole in ipairs(placed) do
    for y = pole.y, pole.y + spec.pole_size - 1 do
      for x = pole.x, pole.x + spec.pole_size - 1 do taken[geometry.key(field.grid, x, y)] = true end
    end
  end
  for _, drill in ipairs(work.drills) do drill.facing = facing_of(drill) end
  return pockets.start({
    size = spec.size, output_x = spec.output_x, reach_first = spec.reach_first, reach_last = spec.reach_last,
    min_tiles = spec.min_tiles, speed = spec.speed, capacity = spec.side_capacity,
    tunnel_distance = job.belt.underground_distance, limit_to_belt = job.limit_to_belt, goal = job.goal,
  }, field, work.drills, work.pieces, taken)
end

-- Is this finalist much slower than the best one so far, and still far behind?
local function is_hopeless(job, field, turn, state)
  local best = turn.best
  if not best or state.spent < (state.next_look or TOO_MUCH_WORK * best.spent) then return false end
  state.next_look = 1.5 * state.spent
  return score(job, measure(job, field, state.drills, true, true)) < best.score - (1 - TOO_FAR_BEHIND) * math.abs(best.score)
end

-- Works on the pockets, a piece per call, and on the poles their drills need. Returns true
-- once done, and the plan. The pattern keeps its drills and power whatever happens here.
local function finish_pockets(job, finalist)
  local field, work = job.fields[finalist.field], finalist.work
  local state = work.pockets
  local function build(drills, pieces, belt_stats, placed)
    finalist.work = nil
    local stats = measure(job, field, drills)
    for name, value in pairs(belt_stats or {}) do stats[name] = value end
    work.drills, work.pieces = drills, pieces
    return true, build_plan(job, field, finalist.candidate.style, work, placed, stats)
  end
  if not work.are_pockets_done then
    work.are_pockets_done = pockets.step(state)
    if is_hopeless(job, field, job.turns[1], state) then
      finalist.work = nil
      return true
    end
    return false
  end
  local placed = work.placed
  if job.pole then
    if not work.poles then
      local taken = {}
      for key in pairs(state.taken) do taken[key] = true end
      for _, pole in ipairs(placed) do
        for y = pole.y, pole.y + job.pole.size - 1 do
          for x = pole.x, pole.x + job.pole.size - 1 do taken[geometry.key(field.grid, x, y)] = nil end
        end
      end
      work.poles = poles.start(field.grid, state.drills, job.spec.size, job.pole, taken, field.blocked, placed)
    end
    if not poles.step(work.poles) then return false end
    local lost
    placed, lost = finish_poles(work.poles, state.drills)
    for drill in pairs(lost or {}) do
      if not drill.is_new then placed = nil end
    end
    if placed and next(lost) then pockets.remove(state, lost) end
  end
  local drills, pieces, belt_stats
  if placed then drills, pieces, belt_stats = pockets.result(state) end
  if not drills then return build(work.drills, work.pieces, nil, work.placed) end
  return build(drills, pieces, belt_stats, placed)
end

-- Finishes one candidate, a piece of work per call: laying the belts, some of the pipes,
-- some of the poles, or some of the pockets. Returns true once done, and the plan if it
-- fits, without a score.
local function finish(job, finalist)
  local field = job.fields[finalist.field]
  local work = finalist.work
  local has_poles_in_rows = job.pole and HAS_POLES_IN_ROWS[finalist.candidate.style]
  if not work then
    local drills, pieces, exits = lay_pattern(job, finalist)
    if #drills == 0 then return true end
    finalist.work = {
      drills = drills, pieces = pieces, exits = exits,
      taken = find_taken(job, field, drills, pieces, exits, has_poles_in_rows),
    }
    work = finalist.work
    if job.pipe then work.pipes = start_pipes(job, field, work) end
    return false
  end

  if work.pockets then return finish_pockets(job, finalist) end
  local placed, lost
  if work.pipes then
    if not pipes.step(work.pipes) then return false end
    lost = finish_pipes(job, field, work)
    if not next(lost) then return false end
  else
    if job.pole then
      if not work.poles then
        work.poles = poles.start(field.grid, work.drills, job.spec.size, job.pole, work.taken, field.blocked,
          nil, has_poles_in_rows and list_rows(job, field, work) or nil)
      end
      if not poles.step(work.poles) then return false end
    end
    placed, lost = finish_poles(work.poles, work.drills)
  end
  if lost and not next(lost) and has_poles_in_rows then
    -- Lay the belts again, now under the poles.
    local poles_at = {}
    for _, pole in ipairs(placed) do poles_at[geometry.key(field.grid, pole.x, pole.y)] = true end
    work.drills, work.pieces, work.exits = lay_pattern(job, finalist, poles_at)
    work.taken = find_taken(job, field, work.drills, work.pieces, work.exits)
  end
  if lost and not next(lost) and not job.pipe then
    work.placed, work.poles = placed, nil
    work.pockets = start_pockets(job, field, work, placed)
    return false
  end
  finalist.work = nil
  if not lost then return true end
  if next(lost) then
    -- Go again without the drills that can't get power or fluid. That can shorten a belt,
    -- which can free or strand others. Every pass but the last removes a drill.
    finalist.drills = without(finalist.drills, lost)
    return false
  end
  local stats = measure(job, field, work.drills)
  return true, build_plan(job, field, finalist.candidate.style, work, placed, stats)
end

-- Is this plan better than the one of the same style so far? One whose belts can all be carried on
-- always beats one where that isn't so.
local function is_best(job, plan)
  local function entry(own) return own and { value = own.score, is_shut = own.is_shut, is_island = own.is_island } end
  return auto.is_better(entry(plan), entry(job.plans[plan.style]), WEIGHTS[job.goal])
end

local function step_finalist(job, finalist)
  local pocket_work = finalist.work and finalist.work.pockets
  local done, plan = finish(job, finalist)
  if plan then
    local turn = job.turns[1]
    plan.score, plan.is_shut, plan.is_island = score(job, plan.stats), false, false
    finalist.result, finalist.spent = plan.score, pocket_work and pocket_work.spent
    if pocket_work and (not turn.best or plan.score > turn.best.score) then
      turn.best = { score = plan.score, spent = pocket_work.spent }
    end
    if is_best(job, plan) then
      job.ending = { turn = turn, finalist = finalist, state = shorten.start(job, job.fields[finalist.field], plan) }
    end
  end
  return done
end

-- Makes sure that the player can carry on the belts of a finished plan, then keeps it if it is the
-- best. Returns how much work that was.
local function step_ending(job)
  -- Another style may be first by now, see layout.prefer.
  local state, finalist, turn = job.ending.state, job.ending.finalist, job.ending.turn
  local is_done, spent = shorten.step(job, state, measure)
  if not is_done then return spent end
  job.ending = nil
  finalist.tries = (finalist.tries or 0) + 1
  if state.lost and finalist.tries <= MOST_RETRIES then
    -- Go again without these drills.
    local is_last = finalist.tries == MOST_RETRIES
    local grid, kept = job.fields[finalist.field].grid, {}
    for _, drill in ipairs(finalist.drills) do
      local is_lost = state.lost[geometry.key(grid, drill.x, drill.y)] or is_last and state.rows[drill.row]
      if not is_lost then kept[#kept + 1] = drill end
    end
    finalist.drills = kept
    turn.cursor = turn.cursor - 1
    return spent
  end
  local plan = state.plan
  plan.score = score(job, plan.stats)
  finalist.result = plan.score
  if is_best(job, plan) then job.plans[plan.style] = plan end
  return spent
end

-- Reads the ore and the obstacles of a request into a job. Returns false and an error code if it can't.
local function read_tiles(job, request)
  local seen, time_total, wanted_time = {}, 0, request.mining_time or 1
  job.ores, job.blocked, job.total_amount, job.total_tiles = {}, {}, 0, 0
  for _, ore in ipairs(request.resources) do
    local x, y = math.floor(ore.x), math.floor(ore.y)
    local id = x * 4194304 + y -- the map is at most 2,000,000 tiles wide
    local wanted = not ore.is_foreign and (request.allow_mixed or ore.name == job.target)
    if wanted and not seen[id] then
      seen[id] = true
      local time = wanted_time
      if type(time) == "table" then time = time[ore.name] or 1 end
      if not is_positive(time) then return false, "bad-mining-time" end
      local amount = math.max(1, ore.amount or 1)
      job.ores[#job.ores + 1] = {
        x = x, y = y, amount = amount, time = time, wanted = true,
        needs_fluid = request.pipe and (not request.fluid_ores or request.fluid_ores[ore.name]) or nil,
      }
      job.total_tiles, job.total_amount = job.total_tiles + 1, job.total_amount + amount
      time_total = time_total + time
    elseif not wanted then
      job.ores[#job.ores + 1] = { x = x, y = y, wanted = false }
    end
  end
  if job.total_tiles == 0 then return false, "no-resources" end
  for _, tile in ipairs(request.blocked or {}) do
    job.blocked[#job.blocked + 1] = { x = math.floor(tile.x), y = math.floor(tile.y) }
  end
  job.mean_time = time_total / job.total_tiles
  return true
end

-- like: a new job for the same ore and obstacles, such as with another pole, or nil. That saves
-- reading them again.
function layout.start(request, like)
  local problem = check(request)
  if problem then return nil, problem end

  local drill, pole = request.drill, request.pole
  local electric = drill.electric ~= false
  local first, last = geometry.mining_span(drill.size, drill.radius)
  local output_x = drill.output_x or (drill.size % 2 == 0 and -0.5 or 0)
  local spec = {
    size = drill.size, reach_first = first, reach_last = last, span = last - first + 1, can_mirror = drill.can_mirror or false,
    speed = drill.speed * (1 + (drill.productivity or 0)), output_x = output_x,
    out_north = math.floor(drill.size / 2 + output_x),
    out_south = math.ceil(drill.size / 2 - output_x) - 1,
    pole_size = electric and pole.size or 0,
    supply = electric and pole.supply or 0, wire = electric and pole.wire or 0,
    side_capacity = request.belt.throughput / 2,
  }

  local target = request.target or most_common_ore(request.resources)
  local job = {
    spec = spec, goal = request.goal or "default", limit_to_belt = request.limit_to_belt or false,
    drill = { name = drill.name, fluid_ports = drill.fluid_ports, modules = drill.modules }, pipe = request.pipe, belt = {
      name = request.belt.name, underground = request.belt.underground,
      underground_distance = request.belt.underground and request.belt.underground_distance or nil,
    },
    pole = electric and { name = pole.name, size = pole.size, supply = pole.supply, wire = pole.wire } or nil,
    unfit = {}, target = target, existing = request.existing, fields = {}, turns = {},
    plans = {},
  }

  if like then
    for _, name in ipairs({ "ores", "blocked", "total_amount", "total_tiles", "mean_time" }) do job[name] = like[name] end
  else
    local is_read
    is_read, problem = read_tiles(job, request)
    if not is_read then return nil, problem end
  end

  spec.min_tiles = math.max(1, math.min(job.total_tiles, math.floor(spec.span * spec.span * MIN_ORE_SHARE)))

  -- Rough size of a layout that carpets the patch, to put the score's terms on one scale.
  job.reference_drills = math.max(1, job.total_tiles / (spec.size * spec.size))
  job.reference_output = job.reference_drills * spec.speed / job.mean_time
  job.reference_belts = math.max(1, math.sqrt(job.total_tiles) / (2 * spec.size + 1))

  -- A pattern turned around has the same drills, but its belts leave on the other side, where
  -- something else can be in their way.
  local flows = { "north", "east", "south", "west" }
  if request.direction ~= "auto" then flows = { request.direction or "east" } end
  job.flows = flows
  for _, style in ipairs(layout.styles) do
    local misfit = find_misfit(request, style)
    if misfit then
      job.unfit[style] = misfit
    elseif not request.style or request.style == style then
      job.turns[#job.turns + 1] = { style = style, cursor = 0 }
      if style == "auto" then job.has_auto = true end
    end
  end
  job.turn_count = #job.turns
  return job
end

-- With a lot of ore and a lot of positions, tries only a quarter of them at first, and then
-- the ones around the best. Positions next to each other score almost the same on big patches.
local function thin_out(job, turn)
  if #turn.candidates / #job.fields * job.total_tiles <= MOST_WORK then return end
  local kept, rest = {}, {}
  for _, candidate in ipairs(turn.candidates) do
    local is_kept = (candidate.ox or 0) % 2 == 0 and candidate.oy % 2 == 0
    table.insert(is_kept and kept or rest, candidate)
  end
  turn.candidates, turn.rest = kept, rest
end

local function add_around_best(turn)
  local rest = turn.rest
  turn.rest = nil
  for _, candidate in ipairs(rest) do
    for _, finalist in ipairs(turn.by_field[candidate.field]) do
      local best = finalist.candidate
      if candidate.spacing == best.spacing and candidate.facing == best.facing
        and math.abs((candidate.ox or 0) - (best.ox or 0)) <= 1 and math.abs(candidate.oy - best.oy) <= 1 then
        table.insert(turn.candidates, candidate)
        break
      end
    end
  end
end

-- The best candidate of each direction is finished first. If there is only one direction, all
-- of its finalists are.
local function pick_finalists(turn)
  turn.finalists = {}
  if #turn.by_field == 1 then
    turn.finalists, turn.by_field = turn.by_field[1], nil
    return
  end
  local best = -math.huge
  for _, list in ipairs(turn.by_field) do best = math.max(best, list[1] and list[1].score or best) end
  for _, list in ipairs(turn.by_field) do
    if list[1] and list[1].score >= best - (1 - WORTH_FINISHING) * math.abs(best) then
      turn.finalists[#turn.finalists + 1] = list[1]
    end
  end
  -- The one that looks best goes first, so that the others can be given up sooner.
  table.sort(turn.finalists, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return a.field < b.field
  end)
end

-- Adds the other finalists of the directions that turned out best. Returns false if that was
-- done before.
local function pick_more(turn)
  local by_field = turn.by_field
  if not by_field then return false end
  turn.by_field = nil
  local order = {}
  for i, finalist in ipairs(turn.finalists) do order[i] = finalist end
  table.sort(order, function(a, b)
    if a.result ~= b.result then return (a.result or -math.huge) > (b.result or -math.huge) end
    return a.candidate.field < b.candidate.field
  end)
  local best = order[1] and order[1].result or 0
  for i = 1, math.min(BEST_DIRECTIONS, #order) do
    if (order[i].result or -math.huge) < best - (1 - WORTH_MORE) * math.abs(best) then break end
    local list = by_field[order[i].candidate.field]
    for k = 2, (order[i].spent or 0) > TOO_SLOW_FOR_MORE and 1 or #list do turn.finalists[#turn.finalists + 1] = list[k] end
  end
  return true
end

-- What planner/auto.lua needs from here.
local AUTO_TOOLS = { measure = measure, build_plan = build_plan, start_pipes = start_pipes, finish_pipes = finish_pipes }

-- Works on the Auto layout. Returns how much work it was.
local function step_auto(job, turn)
  turn.auto = turn.auto or auto.start(job, auto_weights(job), job.goal == "output" and auto_weights(job, "default") or nil)
  local is_done, spent = auto.step(job, turn.auto, AUTO_TOOLS)
  if is_done then
    table.remove(job.turns, 1)
    local plan = turn.auto.best.plan
    if plan then
      plan.score = score(job, plan.stats)
      job.plans.auto = plan
    end
  end
  return spent
end

-- The plan for the Auto style: its own, or that of another style if that is better.
local function pick_auto(job)
  local weights = auto_weights(job)
  local function entry(plan)
    return { plan = plan, value = score(job, plan.stats, weights), is_shut = plan.is_shut, is_island = plan.is_island }
  end
  local own = job.plans.auto
  local best = own and entry(own)
  for _, style in ipairs(layout.styles) do
    local plan = job.plans[style]
    if style ~= "auto" and plan and auto.is_better(entry(plan), best, weights) then best = entry(plan) end
  end
  if not best or best.plan == own then return own end
  local copy = { made_from = best.plan.style }
  for name, value in pairs(best.plan) do copy[name] = value end
  copy.style = "auto"
  return copy
end

-- Does one piece of work. Returns roughly how much it was, counted in ore tiles.
-- The count depends only on the job, never on the clock, so that every player in a
-- multiplayer game does the same work in the same tick.
local function work_once(job)
  if job.flows then
    if step_field(job) then
      job.flows, job.ores, job.blocked, job.existing = nil, nil, nil, nil
      return 1
    end
    local field = job.fields[#job.fields]
    return FIELD_WORK * field.grid.width * field.grid.height + (field.amount_sums and 0 or ORE_WORK * #job.ores)
  end
  if job.ending then return step_ending(job) end
  -- One style after the other: first its candidates, then its finalists.
  local turn = job.turns[1]
  if not turn then
    job.done = true
    return 1
  end
  if turn.style == "auto" then return step_auto(job, turn) end
  if not turn.candidates then
    turn.candidates, turn.by_field = {}, {}
    for i = 1, #job.fields do
      turn.by_field[i] = {}
      add_candidates(job, turn.candidates, i, turn.style)
    end
    thin_out(job, turn)
    return 1
  end
  if not turn.is_finishing then
    turn.cursor = turn.cursor + 1
    local candidate = turn.candidates[turn.cursor]
    if candidate then return evaluate(job, turn.by_field[candidate.field], candidate) end
    if turn.rest then
      add_around_best(turn)
      turn.cursor = turn.cursor - 1
    else
      pick_finalists(turn)
      turn.is_finishing, turn.cursor = true, 1
    end
    return 1
  end
  local finalist = turn.finalists[turn.cursor]
  if not finalist then
    if not pick_more(turn) then table.remove(job.turns, 1) end
    return 1
  end
  local before = effort.read(finalist.work or {})
  local is_done = step_finalist(job, finalist)
  if is_done then turn.cursor = turn.cursor + 1 end
  local searched = effort.since(before)
  if effort.goes_on(before, finalist.work) then return searched end
  return (searched or 0) + FINISH_WORK + FINISH_REACH_WORK * #finalist.drills * #job.fields[finalist.field].reach_offsets
end

-- Does about `budget` worth of work, and at least one piece. Returns true once the
-- job is finished.
function layout.step(job, budget)
  local spent = 0
  while not job.done and spent < budget do spent = spent + work_once(job) end
  return job.done or false
end

local function find_turn(job, style)
  for i, turn in ipairs(job.turns) do
    if turn.style == style then return i, turn end
  end
end

-- Is this style done, or not to be planned at all?
function layout.has_finished(job, style)
  return find_turn(job, style) == nil
end

-- Is `plan` better than `other`, a plan of the same style and patch for another pole? job,
-- other_job: the jobs that they come from. other: can be nil.
function layout.is_better(job, plan, other_job, other)
  local weights = plan.style == "auto" and auto_weights(job) or WEIGHTS[job.goal]
  local function entry(from, own)
    return {
      value = score(from, own.stats, weights) - auto.price_of_poles(from, own.stats.poles, weights),
      is_shut = own.is_shut, is_island = own.is_island,
    }
  end
  return auto.is_better(entry(job, plan), other and entry(other_job, other), weights)
end

-- Works on this style before the others.
function layout.prefer(job, style)
  local index, turn = find_turn(job, style)
  if index then
    table.remove(job.turns, index)
    table.insert(job.turns, 1, turn)
  end
end

local function progress_of(job, turn)
  if turn.style == "auto" then return turn.auto and turn.auto.progress or 0.01 * #job.fields / (#job.fields + 1) end
  if turn.is_finishing then
    local more = turn.by_field and BEST_DIRECTIONS * (FINALISTS - 1) or 0
    return 0.5 + 0.5 * (turn.cursor - 1) / (#turn.finalists + more + 1)
  end
  if not turn.candidates then return 0 end
  -- add_around_best adds up to 8 for each finalist.
  return 0.5 * turn.cursor / (#turn.candidates + (turn.rest and 8 * FINALISTS * #turn.by_field or 0) + 1)
end

-- How far the job is, from 0 to 1, or only one style if that isn't done yet.
function layout.progress(job, style)
  if job.done then return 1 end
  local _, own = find_turn(job, style)
  if own then return progress_of(job, own) end
  local sum = job.turn_count - #job.turns
  for _, turn in ipairs(job.turns) do sum = sum + progress_of(job, turn) end
  return sum / (job.turn_count + 1)
end

-- What layout.result returns, but with only this style, as soon as that is done. Returns nil
-- before, and if no plan of this style fits. The Auto style can still get a better plan later,
-- from another style.
function layout.partial(job, style)
  local plan = not find_turn(job, style) and job.plans[style]
  if plan and style == "auto" then plan = pick_auto(job) end
  return plan and { best = plan, plans = { plan }, unfit = job.unfit, target = job.target } or nil
end

function layout.result(job)
  if not job.done then return nil, "not-finished" end
  local plans = {}
  for _, style in ipairs(layout.styles) do
    local plan = job.plans[style]
    if style == "auto" and (plan or job.has_auto) then plan = pick_auto(job) end
    if plan then
      local position = #plans + 1
      while position > 1 and plan.score > plans[position - 1].score do position = position - 1 end
      table.insert(plans, position, plan)
    end
  end
  if #plans == 0 then return nil, "no-layout" end
  return { best = plans[1], plans = plans, unfit = job.unfit, target = job.target }
end

function layout.plan(request)
  local job, problem = layout.start(request)
  if not job then return nil, problem end
  while not layout.step(job, 1e6) do end
  return layout.result(job)
end

return layout
