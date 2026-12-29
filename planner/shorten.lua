-- Makes belts of a finished plan end sooner if the player can't carry them on from where they end.
--
-- First it takes off the tail of the belt, back to its last drill. If there is still no way, it
-- takes out the drills that are in the way, as few as it can. If even that does not help, it takes
-- out the last drills of the belt and tries again.
--
-- Call start once, then step until it returns true. The work in between is plain data.

local effort = require("planner.effort")
local geometry = require("planner.geometry")
local pockets = require("planner.pockets")
local ways = require("planner.ways")

local shorten = {}

local STEPS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }
local BELTS = { belt = true, ["tunnel-in"] = true, ["tunnel-out"] = true }

-- After this many tries, it takes out more last drills at a time.
local SLOW_TRIES = 3

local TRIM_WORK = 8000 -- for steps that look at all of a plan, see planner/effort.lua

local function start_check(job, field, plan)
  return ways.check_plan(field, plan, (job.belt.underground_distance or 1) - 1)
end

-- field: the one that the plan was made in.
function shorten.start(job, field, plan)
  return { field = field, plan = plan, check = start_check(job, field, plan), tries = 0 }
end

local function copy_of(entity)
  local copy = {}
  for name, value in pairs(entity) do copy[name] = value end
  return copy
end

-- Where the belts and drills are, in the frame where belts flow east. Each belt has the
-- `drills` that drop on it, and `from`, the belts that lead onto it.
local function read(job, field, entities)
  local grid, belts, drills = field.grid, {}, {}
  for _, entity in ipairs(entities) do
    if BELTS[entity.kind] then
      local x, y = geometry.to_canonical(field.flow, math.floor(entity.x), math.floor(entity.y))
      belts[geometry.key(grid, x, y)] = {
        x = x, y = y, entity = entity, direction = geometry.canonical_direction(field.flow, entity.direction), drills = {}, from = {},
      }
    end
  end
  for _, entity in ipairs(entities) do
    if entity.kind == "drill" then
      local vx, vy = job.spec.output_x, -(entity.size / 2 + 0.35)
      for _ = 1, entity.direction / 4 do vx, vy = -vy, vx end
      local x, y = geometry.to_canonical(field.flow, math.floor(entity.x + vx), math.floor(entity.y + vy))
      local belt = belts[geometry.key(grid, x, y)]
      belt.drills[#belt.drills + 1], drills[#drills + 1] = entity, entity
    end
  end
  for key, belt in pairs(belts) do
    local step, x, y = STEPS[belt.direction], belt.x, belt.y
    local ahead
    repeat
      x, y = x + step[1], y + step[2]
      local is_inside = geometry.contains(grid, x, y)
      if not is_inside and belt.entity.kind == "tunnel-in" then error("an underground belt has no exit") end
      ahead = is_inside and belts[geometry.key(grid, x, y)] or nil
    until belt.entity.kind ~= "tunnel-in" or ahead and ahead.entity.kind == "tunnel-out" and ahead.direction == belt.direction
    if ahead then
      ahead.from[#ahead.from + 1] = key
      if belt.entity.kind == "tunnel-in" then belt.exit = ahead end
    end
  end
  return belts, drills
end

-- Marks the pieces of belt after the last drill of each belt in `ends` as `gone`, and the last
-- `most` drills as well. Those in `changed` become a normal belt. Returns how many are gone.
local function cut(belts, ends, most, gone, changed)
  local count = 0
  for _, end_key in ipairs(ends) do
    local key, left = end_key, most
    while key and belts[key] and not gone[belts[key].entity] do
      local at = belts[key]
      if (#at.drills > 0 or #at.from ~= 1) and left == 0 then
        -- The other end of the tunnel is gone.
        if at.entity.kind == "tunnel-in" then changed[at.entity] = true end
        break
      end
      if #at.drills > 0 then left = left - 1 end
      for _, drill in ipairs(at.drills) do gone[drill] = true end
      gone[at.entity], count = true, count + 1
      if #at.from > 1 then break end
      key = at.from[1]
    end
  end
  return count
end

-- Marks the pieces of belt that carry nothing without the drills that are gone. The far end of a
-- tunnel becomes a normal belt if only that is still used.
local function cut_empty(belts, gone, changed)
  local is_used, ahead = {}, {}
  for key, belt in pairs(belts) do
    for _, from in ipairs(belt.from) do ahead[from] = key end
  end
  for key, belt in pairs(belts) do
    local is_needed = false
    for _, drill in ipairs(belt.drills) do is_needed = is_needed or not gone[drill] end
    local at = is_needed and key
    while at and not is_used[at] do is_used[at], at = true, ahead[at] end
  end
  for key, belt in pairs(belts) do
    if not is_used[key] then
      gone[belt.entity] = true
      if belt.exit then changed[belt.exit.entity] = true end
    end
  end
end

-- The top left tile of a drill, in the frame where belts flow east.
local function corner_of(field, drill)
  local half = drill.size / 2
  local x0, y0 = geometry.to_canonical(field.flow, drill.x - half, drill.y - half)
  local x1, y1 = geometry.to_canonical(field.flow, drill.x + half - 1, drill.y + half - 1)
  return math.min(x0, x1), math.min(y0, y1)
end

local function key_of(field, drill)
  return geometry.key(field.grid, corner_of(field, drill))
end

-- The numbers about a plan of which only these entities are left. before: its numbers until now.
-- Returns nil if no drill is left, or if one would drop onto a turn. Also marks the turns.
local function count_again(job, field, entities, before, measure)
  local grid, spec = field.grid, job.spec
  local belts, list = read(job, field, entities)
  if #list == 0 then return nil end
  local drills, pieces = {}, {}
  for i, entity in ipairs(list) do
    local x, y = corner_of(field, entity)
    local x0, y0, x1, y1 = x + spec.reach_first, y + spec.reach_first, x + spec.reach_last, y + spec.reach_last
    local tiles = geometry.sum(grid, field.wanted_sums, x0, y0, x1, y1)
    drills[i] = {
      x = x, y = y, facing = geometry.canonical_direction(field.flow, entity.direction), mirror = entity.mirror, lane = 1, side = 1, tiles = tiles,
      rate = spec.speed * tiles / geometry.sum(grid, field.time_sums, x0, y0, x1, y1),
    }
  end
  local keys = {}
  for key in pairs(belts) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local belt = belts[key]
    if belt.entity.kind ~= "tunnel-out" then
      pieces[#pieces + 1] = { x = belt.x, y = belt.y, kind = belt.entity.kind, direction = belt.direction }
      if belt.exit then
        pieces[#pieces + 1] = { x = belt.exit.x, y = belt.exit.y, kind = "tunnel-out", direction = belt.direction }
      end
    end
  end
  local _, laid, belt_stats = pockets.result(pockets.start({
    size = spec.size, output_x = spec.output_x, reach_first = spec.reach_first, reach_last = spec.reach_last,
    capacity = spec.side_capacity, goal = job.goal,
  }, field, drills, pieces, {}))
  if not belt_stats then return nil end
  for _, piece in ipairs(laid) do
    local from = piece.from and geometry.world_direction(field.flow, piece.from) or nil
    local belt = belts[geometry.key(grid, piece.x, piece.y)]
    if belt.entity.from ~= from then
      for i, entity in ipairs(entities) do
        if entity == belt.entity then
          entities[i] = copy_of(entity)
          entities[i].from = from
        end
      end
    end
  end
  local stats = measure(job, field, drills)
  for name, value in pairs(belt_stats) do stats[name] = value end
  stats.poles, stats.pipes, stats.belt_tiles = before.poles, before.pipes, #pieces
  return stats
end

-- Starts looking for ways that may also go where drills are.
local function start_through(field, plan, check)
  local grid, taken, in_drills, drills = field.grid, {}, {}, {}
  for _, entity in ipairs(plan.entities) do
    local left, top = entity.x - entity.size / 2, entity.y - entity.size / 2
    if entity.kind == "drill" then drills[#drills + 1] = entity end
    for wy = top, top + entity.size - 1 do
      for wx = left, left + entity.size - 1 do
        local x, y = geometry.to_canonical(field.flow, wx, wy)
        local key = geometry.key(grid, x, y)
        if entity.kind == "drill" then in_drills[key] = #drills else taken[key] = true end
      end
    end
  end
  return {
    drills = drills,
    ways = ways.start(grid, check.ends, { taken, check.closed[2], check.closed[3] }, check.all.lines, check.longest, in_drills),
  }
end

-- Goes on without the entities that are gone. Returns false if that leaves no plan.
local function go_on(job, state, gone, changed, measure)
  local list, plan, field = {}, state.plan, state.field
  for _, entity in ipairs(plan.entities) do
    if changed[entity] and not gone[entity] then
      local belt = copy_of(entity)
      belt.kind, belt.name = "belt", job.belt.name
      list[#list + 1] = belt
    elseif not gone[entity] then
      list[#list + 1] = entity
    end
  end
  local stats = count_again(job, field, list, plan.stats, measure)
  if not stats then return false end
  state.plan = { style = plan.style, flow = plan.flow, entities = list, stats = stats, is_shorter = true, pole = plan.pole }
  state.check, state.through = start_check(job, field, state.plan), nil
  return true
end

-- Does one piece of work. Returns true once done, and how much work it was. Then `plan` is the
-- plan, with is_shut and is_island. With pipes, no drill can be taken out here, because they pass
-- the fluid on. Then `lost` has the ones that have to go, as a set of geometry.key,
-- and `rows` the lines of the belts without a way.
-- measure: from planner/layout.lua.
function shorten.step(job, state, measure)
  local field, check = state.field, state.check
  local before = effort.read(state.through and { through = state.through.ways } or { check = check })
  local is_checked
  if state.through then is_checked = ways.step(state.through.ways) else is_checked = ways.step_check(check) end
  if not is_checked then return false, effort.since(before) end
  local belts, gone, changed = nil, {}, {}
  local shut = {}
  if not state.through then
    local is_island = false
    for _, belt in ipairs(check.ends) do
      if belt.state == "shut" then shut[#shut + 1] = geometry.key(field.grid, belt.x, belt.y) end
      is_island = is_island or belt.state == "island"
    end
    state.plan.is_shut, state.plan.is_island = #shut > 0, is_island
    if #shut == 0 then return true, effort.since(before) end
    belts = read(job, field, state.plan.entities)
    if cut(belts, shut, 0, gone, changed) == 0 then
      state.through = start_through(field, state.plan, check)
      return false, TRIM_WORK
    end
  else
    belts = read(job, field, state.plan.entities)
    local through = state.through
    for key in pairs(through.ways.used) do
      local number = through.ways.in_drills[key]
      if number then gone[through.drills[number]] = true end
    end
    for i in pairs(through.ways.lost) do shut[#shut + 1] = geometry.key(field.grid, check.ends[i].x, check.ends[i].y) end
    table.sort(shut)
    state.tries = state.tries + 1
    cut(belts, shut, math.max(1, state.tries - SLOW_TRIES), gone, changed)
    if job.pipe then
      state.lost, state.rows = {}, {}
      for _, belt in ipairs(check.ends) do
        if belt.state == "shut" then state.rows[belt.y] = true end
      end
      for _, drill in ipairs(through.drills) do
        if gone[drill] then state.lost[key_of(field, drill)] = true end
      end
      return true, TRIM_WORK
    end
    cut_empty(belts, gone, changed)
  end
  return not next(gone) or not go_on(job, state, gone, changed, measure), 2 * TRIM_WORK
end

return shorten
