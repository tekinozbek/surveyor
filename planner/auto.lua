-- The Auto layout: mixes the ways to place drills to get the most out of a patch.
--
-- For each direction that belts may go, planner/auto_rows.lua picks the best set of rows. The
-- most promising ones get belts, poles and pipes, and single drills where ore is still left.
-- The best plan of all wins. Big poles need room between the drills, so those are placed
-- first, and the rows go around them.
--
-- Call start once, then step until it says that it is done. All state is plain data. `tools`
-- are the functions of planner/layout.lua that this needs.

local effort = require("planner.effort")
local geometry = require("planner.geometry")
local rows = require("planner.auto_rows")
local sparse = require("planner.auto_sparse")
local auto_belts = require("planner.auto_belts")
local pipes = require("planner.pipes")
local pockets = require("planner.pockets")
local poles = require("planner.poles")
local ways = require("planner.ways")

local auto = {}

local EAST = 4
local floor, min, max, huge = math.floor, math.min, math.max, math.huge

-- What belts, turns and poles cost in the score, for each drill that would fill the patch.
-- The weights of the goal in planner/layout.lua leave those out.
local SMALL_COSTS = { tile = 0.03, bend = 0.10, pole = 0.05 }
-- One more belt that leaves the patch has to bring as much ore as this many drills. The weights of
-- a goal can have a price of their own, as `exit`, `small`, a factor for the ones
-- above, and `island`, a share like the one below.
local BELT_PRICE = 0.3
-- With pipes, which take drills away from many short rows, rows for this price are worth a look too.
local FULL_BELT_PRICE = 1
-- Two belts that both have room are joined after their last drills if that costs less than this many
-- drills. It takes no ore away, so it is worth more than having fewer rows.
local JOIN_PRICE = 1

-- On patches with fewer tiles of ore than this, a search for few drills can turn out best.
local SMALL_PATCH = 1000

-- Rows are only finished if they look at least this good next to the best ones. With pipes,
-- finishing them takes longer.
local WORTH_FINISHING, WORTH_FINISHING_PIPED = 0.9, 0.97
-- What single drills can add at best for the ore that the rows leave out. With 1 they would reach all
-- of it, at no cost.
local LEFT_VALUE = 0.4
-- A plan with belts on an island has to be better than one without by this share of its value.
local ISLAND = 0.05
-- How many of the searches for rows are done again with the values of another goal.
local MOST_OTHERS = 3
-- How often pipes and poles may take away drills before a plan is given up.
local MOST_TRIES = 12
-- How the best grid of big poles is moved to look for a better one.
local GRID_MOVES = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { -1, -1 }, { 2, 0 }, { 0, 2 } }
-- How long the search for the best grid may go on in each direction: for grids all over the patch, and
-- for all grids. It counts what the searches for rows count, and more for each of their steps.
local FIRST_GRIDS, GRIDS, GRID_STEP = 200000, 300000, 50
local GRID_SHARE = 0.3
-- Pockets get no more drills after their searches looked at this many tiles. The best ones come first.
local MOST_POCKETS = 142857

-- How far the progress bar is after placing big poles, and after finding rows.
local POLES_PROGRESS, ROWS_PROGRESS = 0.4, 0.5

-- How much work steps are, see planner/effort.lua.
local STEP_WORK = 200
local WHOLE_PLAN_WORK = 8000 -- for steps that look at all of a plan
-- For each step of a search for rows, and for what it counts itself. Finding where drills fit takes
-- longer.
local ROW_STEP_WORK, ROW_WORK, FIT_WORK = 50, 0.4, 1.8

-- What one more belt that leaves the patch costs, with these weights.
local function exit_price(weights)
  return weights.exit or BELT_PRICE * weights.output
end

-- What things are worth, in tiles of ore. weights: of the goal, for the score.
local function find_values(job, weights)
  local tile = job.total_tiles / job.reference_drills / weights.coverage
  local small = weights.small or 1
  local values = {
    output = weights.output * tile, drill = weights.drills * tile, rate = job.reference_output / job.reference_drills,
    tile = small * SMALL_COSTS.tile * tile, bend = small * SMALL_COSTS.bend * tile,
    pole = job.pole and small * SMALL_COSTS.pole * tile or 0,
    exit = exit_price(weights) * tile, join = (weights.exit or JOIN_PRICE * weights.output) * tile,
  }
  return values
end

-- The values of more rows that can turn out better in the end.
-- most: how many of the searches to do again with them.
local function find_others(job, values, weights, other_weights)
  local list = {}
  if other_weights then list[1] = { values = find_values(job, weights), most = MOST_OTHERS } end
  if job.pipe and not weights.exit then
    local fuller = {}
    for name, value in pairs(values) do fuller[name] = value end
    fuller.exit = values.exit * FULL_BELT_PRICE / BELT_PRICE
    list[#list + 1] = { values = fuller, most = huge }
  end
  return list
end

-- job: from layout.start, with its fields done. weights: of its goal.
-- other_weights: of a goal that this one should never have less output than, or nil. It then goes
-- through all rows for that one, and only some for its own.
function auto.start(job, weights, other_weights)
  local values = find_values(job, other_weights or weights)
  local work = {
    weights = weights, values = values, other_weights = other_weights, others = find_others(job, values, weights, other_weights),
    tasks = {}, best = {}, other_best = {}, seen = {}, progress = 0.01,
  }
  work.tasks[1] = { kind = "round" }
  -- With few drills there is room for big poles in between.
  if job.pole and job.pole.size > 1 and job.goal ~= "economy" then
    work.pole_plans = {}
    for i = #job.fields, 1, -1 do work.tasks[#work.tasks + 1] = { kind = "place_poles", field = i } end
  end
  return work
end

-- How much of the ore a plan reaches, for its value. With `by_tiles`, the ore on every tile counts
-- the same.
function auto.reached(stats, weights)
  return weights.by_tiles and stats.covered_tiles / stats.ore_tiles or stats.coverage
end

-- The output of a plan, for its value. `lasting` is how much of that is the output over time, see
-- planner/lasting.lua. The rest is what it starts with. Default: only that.
function auto.output_of(stats, weights)
  local share = weights.lasting
  if not share then return stats.output end
  return share * stats.lasting_output + (1 - share) * stats.output
end

-- What the poles of a plan take off its value next to a plan with poles of another size. Large
-- poles power more, but they are in the way and take more to make, so each tile counts.
function auto.price_of_poles(job, count, weights)
  local size = job.pole and job.pole.size or 0
  return (weights.small or 1) * SMALL_COSTS.pole * size * size * count / job.reference_drills
end

-- What makes one plan better than another here. Like the score, but with a higher price for
-- belts, so that they get fuller. way_tiles: how many tiles of belt the player still needs to get
-- out of the patch.
local function rate_plan(job, weights, plan, way_tiles)
  local tiles, bends, poles_used = 0, 0, 0
  for _, entity in ipairs(plan.entities) do
    if entity.kind == "belt" or entity.kind == "tunnel-in" or entity.kind == "tunnel-out" then
      tiles = tiles + 1
      if entity.from then bends = bends + 1 end
    elseif entity.kind == "pole" then
      poles_used = poles_used + 1
    end
  end
  local stats = plan.stats
  return weights.output * auto.output_of(stats, weights) / job.reference_output + weights.coverage * auto.reached(stats, weights)
    - (weights.drills * stats.drills + exit_price(weights) * stats.belts
      + (weights.small or 1) * (SMALL_COSTS.tile * (tiles + way_tiles) + SMALL_COSTS.bend * bends + SMALL_COSTS.pole * poles_used))
      / job.reference_drills
end

-- Does a belt lead into one that was there before?
local function meets_old_belt(field, pieces)
  local grid, old = field.grid, field.existing.belts
  if not next(old) then return false end
  for _, piece in ipairs(pieces) do
    local direction = piece.direction or EAST
    local x = piece.x + (direction == EAST and 1 or direction == 12 and -1 or 0)
    local y = piece.y + (direction == 8 and 1 or direction == 0 and -1 or 0)
    if piece.kind ~= "tunnel-in" and geometry.contains(grid, x, y) and old[geometry.key(grid, x, y)] then return true end
  end
  return false
end

-- Sums up a finished check: can some belts not be carried on, and are some on an island?
local function read_check(check)
  local is_shut, is_island = false, false
  for _, belt in ipairs(check.ends) do
    is_shut, is_island = is_shut or belt.state == "shut", is_island or belt.state == "island"
  end
  return is_shut, is_island
end

-- Is `plan` better than `other`, each with a `value`, is_shut and is_island?
function auto.is_better(plan, other, weights)
  if not other then return true end
  if plan.is_shut ~= other.is_shut then return other.is_shut end
  if plan.is_island == other.is_island then return plan.value > other.value end
  local share = weights.island or ISLAND
  if plan.is_island then return plan.value > other.value + share * math.abs(other.value) end
  return plan.value + share * math.abs(plan.value) >= other.value
end

local function offer(job, work, plan, check)
  plan.is_shut, plan.is_island = read_check(check)
  local function better(best, weights)
    local entry = {
      plan = plan, value = rate_plan(job, weights, plan, check.all.length), is_shut = plan.is_shut, is_island = plan.is_island,
    }
    return auto.is_better(entry, best.plan and best, weights) and entry or best
  end
  work.best = better(work.best, work.weights)
  if work.other_weights then work.other_best = better(work.other_best, work.other_weights) end
end

-- The goal for the most output should never start with less than the plan that is best for the other
-- goal.
local function compare_goals(work)
  local best, other = work.best, work.other_best
  if other.plan and other.plan.stats.output > best.plan.stats.output and other.is_shut == best.is_shut
    and other.is_island == best.is_island then work.best = other end
end

local function push(work, list)
  for i = #list, 1, -1 do work.tasks[#work.tasks + 1] = list[i] end
end

-- One function for each kind of task. Each does one piece of work, and returns true once the
-- task is done, and how much work it was besides the searches that planner/effort.lua knows.
local run = {}

-- Runs a search for rows with its own `step`. Returns true once done, and the work.
local function step_search(search, step)
  local before, each = search.spent, (not search.stage or search.stage == "fit") and FIT_WORK or ROW_WORK
  local is_done = step(search)
  return is_done, each * (search.spent - before) + ROW_STEP_WORK
end

-- Are all the poles joined by wires?
local function are_wired(list, wire)
  if #list == 0 then return false end
  local seen, queue, head = { true }, { 1 }, 1
  while queue[head] do
    local a = list[queue[head]]
    head = head + 1
    for i, b in ipairs(list) do
      if not seen[i] and (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 <= wire * wire then
        seen[i] = true
        queue[#queue + 1] = i
      end
    end
  end
  return #queue == #list
end

local function can_stand(field, x, y, size)
  for j = y, y + size - 1 do
    for i = x, x + size - 1 do
      if not geometry.contains(field.grid, i, j) or field.blocked[geometry.key(field.grid, i, j)] then return false end
    end
  end
  return true
end

-- The spot closest to (x, y) that has room for a pole, within a few tiles.
local function find_room(field, x, y, size)
  local best, least = nil, 13
  for dy = -3, 3 do
    for dx = -3, 3 do
      local distance = dx * dx + dy * dy
      if distance < least and can_stand(field, x + dx, y + dy, size) then
        best, least = { x = x + dx, y = y + dy }, distance
      end
    end
  end
  return best
end

-- Big poles in a grid. at: how far apart they are across and down, and where they start.
local function list_poles(job, field, at)
  local ore, size, reach, list = field.ore, job.pole.size, floor(job.spec.supply), {}
  local least = 3 * job.spec.size * job.spec.size
  for y = ore.y0 - reach + at[4], ore.y1 + reach, at[2] do
    for x = ore.x0 - reach - at[1] + at[3], ore.x1 + reach, at[1] do
      local pole = find_room(field, x, y, size)
      -- Only where there is enough ore around it.
      if pole and geometry.sum(field.grid, field.wanted_sums, pole.x - reach, pole.y - reach,
        pole.x + size + reach, pole.y + size + reach) > least then list[#list + 1] = pole end
    end
  end
  return list
end

-- Starts looking for the best rows around these poles.
local function start_trial(job, work, task, list)
  if not are_wired(list, job.pole.wire) then return end
  task.poles = list
  task.search = rows.new(job, job.fields[task.field], work.values, { margin = job.spec.size + 1, poles = list })
  task.search.is_quick = true
end

-- Works on the trial. Returns its value and poles once it is done, and the work.
local function step_trial(work, task)
  local before = task.search.spent
  local is_done, spent = step_search(task.search, rows.step)
  task.spent = task.spent + GRID_SHARE * (task.search.spent - before) + GRID_STEP
  if not is_done then return nil, nil, spent end
  local value = task.search.value - #task.poles * work.values.pole
  task.search = nil
  return value, task.poles, spent
end

local function add_grid(task, x_pitch, y_pitch, x, y)
  x, y = x % x_pitch, y % y_pitch
  local id = table.concat({ x_pitch, y_pitch, x, y }, ",")
  if not task.seen[id] then
    task.seen[id] = true
    task.queue[#task.queue + 1] = { x_pitch, y_pitch, x, y }
  end
end

-- Tries grids of big poles for one direction, first some all over, then ones next to the best.
function run.place_poles(job, work, task)
  if not task.queue then
    task.queue, task.seen, task.index = {}, {}, 1
    local size = job.spec.size
    local pitch = min(floor(job.pole.wire), floor(2 * job.pole.supply + size - 1))
    local step, pair = max(2, floor(pitch / 4)), 2 * size + 1
    for _, y_pitch in ipairs({ pitch, floor(pitch / pair) * pair }) do
      for y = 0, y_pitch - 1, step do
        for x = 0, pitch - 1, step do add_grid(task, pitch, y_pitch, x, y) end
      end
    end
    -- Mix them up, because there may not be time for all.
    local list, count, stride = task.queue, #task.queue, 7
    if count % stride ~= 0 then
      task.queue = {}
      for i = 1, count do task.queue[i] = list[(i - 1) * stride % count + 1] end
    end
    task.spent, task.most = 0, FIRST_GRIDS
    return false
  end
  if task.search then
    local value, list, spent = step_trial(work, task)
    if value and (not task.best or value > task.best.value) then
      task.best, task.is_better = { value = value, poles = list, at = task.queue[task.index - 1] }, true
    end
    return false, spent
  end
  local at = task.queue[task.index]
  if at and task.spent < task.most then
    task.index = task.index + 1
    work.progress = max(work.progress, POLES_PROGRESS * (task.field - 1 + task.index / (#task.queue + 1)) / #job.fields)
    start_trial(job, work, task, list_poles(job, job.fields[task.field], at))
    return false
  end
  if task.is_better and task.spent < GRIDS then
    task.is_better, task.most, task.index = false, GRIDS, #task.queue + 1
    at = task.best.at
    for _, move in ipairs(GRID_MOVES) do add_grid(task, at[1], at[2], at[3] + move[1], at[4] + move[2]) end
    if task.queue[task.index] then return false end
  end
  work.pole_plans[task.field] = task.best
  return true
end

-- Rows that are best for other values can turn out better in the end. Returns the tasks that look
-- for those, for what gave the best rows so far.
local function list_others(work)
  local list = {}
  for i, other in ipairs(work.others) do
    local count, seen = 0, {}
    for _, search in ipairs(work.found) do
      local task = search.task
      if not seen[task] and count < other.most then
        seen[task], count = true, count + 1
        list[#list + 1] = {
          kind = "rows", field = task.field, margin = task.margin, can_lead = task.can_lead,
          may_end_early = task.may_end_early, is_sparse = task.is_sparse, values = other.values, group = i,
        }
      end
    end
  end
  work.row_count = work.row_count + #list
  return list
end

-- Finds rows for each direction, in a few variants, and finishes the best ones.
function run.round(job, work, task)
  if not task.is_planned then
    task.is_planned, work.found, work.top = true, {}, {}
    local size, list = job.spec.size, {}
    local is_big = work.pole_plans ~= nil
    for i = 1, #job.fields do
      if not is_big then list[#list + 1] = { field = i, margin = 2 } end
      list[#list + 1] = { field = i, margin = size + 1, can_lead = true }
      list[#list + 1] = { field = i, margin = size + 1, can_lead = true, may_end_early = true }
    end
    if job.goal == "economy" then
      for _, rows_task in ipairs(list) do rows_task.is_sparse = true end
    elseif job.total_tiles < SMALL_PATCH and not is_big then
      for i = 1, #job.fields do list[#list + 1] = { field = i, margin = size + 1, can_lead = true, is_sparse = true } end
    end
    for _, rows_task in ipairs(list) do rows_task.kind = "rows" end
    work.row_count, work.rows_done = #list, 0
    push(work, list)
    return false
  end
  if not task.index then
    for i, search in ipairs(work.found) do search.number = i end
    table.sort(work.found, function(a, b)
      if a.value ~= b.value then return a.value > b.value end
      return a.number < b.number
    end)
    if work.others[1] and not task.has_others then
      task.has_others = true
      push(work, list_others(work))
      return false
    end
    task.index = 1
  end
  local search = work.found[task.index]
  if search then
    work.progress = max(work.progress, ROWS_PROGRESS + (1 - ROWS_PROGRESS) * (task.index - 1) / #work.found)
    task.index = task.index + 1
    local share = job.pipe and WORTH_FINISHING_PIPED or WORTH_FINISHING
    if search.value >= share * work.top[search.kind] or not work.best.plan then
      local list = { { kind = "finish", search = search } }
      if job.pipe and search.may_end_early then list[2] = { kind = "finish", search = search, can_fill = true } end
      push(work, list)
    end
    return false
  end
  return true
end

-- Keeps rows that were found. task: what found them. kind: they are only compared with others of the
-- same kind.
local function add_found(work, task, search, kind)
  search.kind, search.task = kind, task
  work.top[kind] = max(work.top[kind] or 0, search.value)
  work.found[#work.found + 1] = search
end

function run.rows(job, work, task)
  if not task.search then
    local plan = work.pole_plans and work.pole_plans[task.field]
    task.search = rows.new(job, job.fields[task.field], task.values or work.values, {
      margin = task.margin, can_lead = task.can_lead, may_end_early = task.may_end_early, poles = plan and plan.poles,
    })
    return false
  end
  local search = task.search
  local is_done, spent = step_search(search, task.is_sparse and sparse.step or rows.step)
  local begin = work.pole_plans and POLES_PROGRESS or 0
  local lines = search.r and (search.r - search.grid.y0) / search.grid.height or 0
  work.progress = max(work.progress, begin + (ROWS_PROGRESS - begin) * (work.rows_done + min(1, lines)) / work.row_count)
  if not is_done then return false, spent end
  local kind = (task.may_end_early and 3 or 1) + (task.is_sparse and 4 or 0) + 8 * (task.group or 0)
  add_found(work, task, search, kind)
  if search.with_leads then
    local other = {}
    for name, value in pairs(search) do other[name] = value end
    other.chosen, other.value = search.with_leads.chosen, search.with_leads.value
    add_found(work, task, other, kind + 1)
  end
  work.rows_done = work.rows_done + 1
  return true, spent
end

local function pocket_options(job, values, plan, search, ways_on)
  local has_exit = false
  for _, belt in ipairs(plan.belts) do has_exit = has_exit or belt.last == search.finish end
  local spec = job.spec
  return {
    size = spec.size, output_x = spec.output_x, reach_first = spec.reach_first, reach_last = spec.reach_last,
    min_tiles = spec.min_tiles, speed = spec.speed, capacity = spec.side_capacity,
    tunnel_distance = job.belt.underground_distance, limit_to_belt = job.limit_to_belt, goal = job.goal,
    finish = not has_exit and search.finish or nil, ways = ways_on,
    output_value = values.output, mean_rate = values.rate, drill_cost = values.drill + values.pole, are_rows_led = true,
    prices = {
      belt = values.tile, turn = values.bend, exit = values.exit,
      tunnel = values.tile * (job.belt.underground_distance or 1),
    },
  }
end

local function start_poles(job, search, drills, taken, first, pole_rows)
  return poles.start(search.grid, drills, job.spec.size, job.pole, taken, search.field.blocked, first, pole_rows)
end

local function start_fill(job, work, task, pieces, placed)
  local search, plan, drills = task.search, task.plan, task.plan.drills
  local taken = auto_belts.find_taken(search, drills, pieces)
  if job.pole then
    for key in pairs(auto_belts.tiles_of_poles(search, placed)) do taken[key] = true end
  end
  for key in pairs(task.kept) do taken[key] = true end
  task.pockets = pockets.start(pocket_options(job, search.values, plan, search, task.ways), search.field, drills, pieces, taken)
  task.pockets.leads = auto_belts.leads_of(task.plan)
  task.placed, task.stage = placed, "pockets"
end

local function build(job, work, task, pass, placed, belt_stats, tools)
  local field = task.search.field
  if meets_old_belt(field, pass.pieces) then return end
  local stats = tools.measure(job, field, pass.drills)
  for name, value in pairs(belt_stats) do stats[name] = value end
  offer(job, work, tools.build_plan(job, field, "auto", pass, placed, stats), task.check)
end

-- Turns rows into a plan, in stages. Each returns true if there is nothing more to do.
local stages = {}

function run.finish(job, work, task, tools)
  if not task.stage then
    task.plan = rows.build(task.search)
    if #task.plan.drills == 0 then return true end
    -- First see which of the leads have a way as they are.
    for _, belt in ipairs(task.plan.belts) do belt.is_lead = nil end
    task.stage, task.kept = job.pipe and "lay_piped" or "lay", {}
    return false, WHOLE_PLAN_WORK
  end
  return stages[task.stage](job, work, task, tools)
end

function stages.lay(job, _, task)
  local search, plan = task.search, task.plan
  task.laid = auto_belts.lay_rows(search, plan, rows.line)
  if not task.laid then return true end
  task.stage = "find_ways"
  return false, WHOLE_PLAN_WORK
end

-- Tells apart what rows were laid.
local function id_of(search, laid)
  local list = { search.field.flow }
  for _, drill in ipairs(laid.drills) do list[#list + 1] = drill.x .. "," .. drill.y .. "," .. (drill.facing or drill.side) end
  for _, belt in ipairs(laid.belts) do
    list[#list + 1] = belt.y .. ":" .. belt.first .. "-" .. belt.last .. (belt.is_lead and "l" or "")
  end
  return table.concat(list, " ")
end

-- Checks that the player can carry on the belts of the rows. Those that have no way out become
-- leads, like the ones that never had one. On an island it is enough that the end is free.
function stages.find_ways(job, work, task)
  local search, plan, laid = task.search, task.plan, task.laid
  if not task.check then
    local taken, leads = auto_belts.find_taken(search, plan.drills, laid.pieces), {}
    for key in pairs(search.pole_tiles) do taken[key] = true end
    for _, belt in ipairs(laid.belts) do
      if belt.is_lead then leads[#leads + 1] = { x = belt.last, y = belt.y } end
    end
    task.check = ways.start_check(search.field, laid.pieces, taken, search.longest, leads)
    task.leads = leads
    return false, WHOLE_PLAN_WORK
  end
  local check = task.check
  if not ways.step_check(check) then return false end
  task.check = nil
  local by_end, has_changed = {}, false
  for i, belt in ipairs(laid.belts) do by_end[geometry.key(search.grid, belt.last, belt.y)] = plan.belts[i] end
  for _, lead in ipairs(task.leads) do
    if lead.is_island then by_end[geometry.key(search.grid, lead.x, lead.y)].is_lead, has_changed = nil, true end
  end
  for _, belt in ipairs(check.ends) do
    local own = belt.state == "shut" and by_end[geometry.key(search.grid, belt.x, belt.y)]
    if own then
      if own.joined then return true end -- others count on it
      if belt.is_island then
        if not auto_belts.shorten(plan, own) then return true end
      else
        own.is_lead, own.last = true, own.last_drop
      end
      has_changed = true
    end
  end
  if has_changed then
    task.stage = job.pipe and "lay_piped" or "lay"
    return false
  end
  -- Different rows often end up the same. What a goal pays for output decides which single drills
  -- they get later, so they are only left out for the same goal.
  local id = id_of(search, laid) .. (task.can_fill and "f" or "") .. search.values.output
  if work.seen[id] then return true end
  work.seen[id] = true
  -- Keep the ways free, and the tiles that the leads start with.
  task.kept, task.ways = check.all.used, {}
  for i, belt in ipairs(check.ends) do
    local way = check.all.found[i]
    if way then
      way.x, way.y = belt.x, belt.y
      task.ways[#task.ways + 1] = way
    end
  end
  local first = {}
  for _, belt in ipairs(laid.belts) do
    if belt.is_lead then first[geometry.key(search.grid, belt.last + 1, belt.y)] = true end
  end
  if job.pipe then
    task.pockets = pockets.start(pocket_options(job, search.values, plan, search, task.ways), search.field, plan.drills, laid.pieces,
      auto_belts.find_taken(search, plan.drills, laid.pieces))
    for key in pairs(task.kept) do task.pockets.taken[key] = true end
    task.pockets.leads, task.pockets.has_only_leads = auto_belts.leads_of(plan), not task.can_fill
    task.tries, task.stage = 0, "fill_piped"
  elseif job.pole then
    for key in pairs(task.kept) do laid.taken[key] = true end
    for key in pairs(first) do laid.taken[key] = true end
    task.poles, task.stage = start_poles(job, search, plan.drills, laid.taken, search.poles, laid.rows), "poles"
  else
    start_fill(job, work, task, laid.pieces, {})
  end
  return false, WHOLE_PLAN_WORK
end

-- Which drills to give up if the poles can't reach all: the ones without power or all others,
-- whichever are worth less. lost: the ones without power, by number.
local function poorer_part(job, work, field, drills, lost)
  local weights, worth, others = work.weights, { [true] = 0, [false] = 0 }, {}
  for i, drill in ipairs(drills) do
    local base, amount = geometry.key(field.grid, drill.x, drill.y), 0
    for _, offset in ipairs(field.reach_offsets) do amount = amount + (field.amounts[base + offset] or 0) end
    local is_lost = lost[i] or false
    worth[is_lost] = worth[is_lost] + weights.output * drill.rate / job.reference_output
      + weights.coverage * amount / job.total_amount - weights.drills / job.reference_drills
    others[i] = not is_lost or nil
  end
  return worth[true] > worth[false] and others or lost
end

function stages.poles(job, work, task)
  if not poles.step(task.poles) then return false end
  local placed, lost, connected = poles.result(task.poles)
  task.poles = nil
  if not connected then return true end
  if next(lost) then
    task.stage = "lay"
    return not auto_belts.remove(task.search, task.plan, poorer_part(job, work, task.search.field, task.plan.drills, lost))
  end
  local pieces = auto_belts.lay_under(task.search, task.laid, placed)
  if not pieces then return true end
  start_fill(job, work, task, pieces, placed)
  return false, WHOLE_PLAN_WORK
end

local function step_pockets(state)
  local is_busy = state.leads or state.way or state.trial
  return not is_busy and state.spent > MOST_POCKETS or pockets.step(state)
end

-- Can the rows not beat the best plan any more, even if single drills reach much of the other ore?
local function is_hopeless(job, work, task, tools)
  local drills, _, belts = pockets.result(task.pockets)
  if not drills then return false end
  local stats = tools.measure(job, task.search.field, drills)
  stats.output = belts.output
  local function falls_short(best, weights)
    if not best.plan or best.is_shut or best.is_island then return false end
    local coverage = auto.reached(stats, weights)
    local value = weights.output * auto.output_of(stats, weights) / job.reference_output + weights.coverage * coverage
      - (weights.drills * #drills + exit_price(weights) * belts.belts) / job.reference_drills
    return value + LEFT_VALUE * (weights.output + weights.coverage) * (1 - coverage) < best.value
  end
  return falls_short(work.best, work.weights) and (not work.other_weights or falls_short(work.other_best, work.other_weights))
end

-- Reaches for the ore that the rows leave out, then powers the new drills.
function stages.pockets(job, work, task, tools)
  local state = task.pockets
  if not state.leads and not task.is_rated and #state.drills > 0 then
    task.is_rated = true
    if is_hopeless(job, work, task, tools) then return true end
  end
  if not step_pockets(state) then return false end
  if #state.drills == 0 then return true end
  task.stage = "build"
  if job.pole and (state.added > 0 or state.is_shorter) then
    local taken = {}
    for key in pairs(state.taken) do taken[key] = true end
    for key in pairs(auto_belts.tiles_of_poles(task.search, task.placed)) do taken[key] = nil end
    task.poles, task.stage = start_poles(job, task.search, state.drills, taken, task.placed), "new_poles"
  end
  return false
end

function stages.new_poles(_, _, task)
  if not poles.step(task.poles) then return false end
  local placed, unpowered, connected = poles.result(task.poles)
  local state, lost = task.pockets, {}
  task.poles = nil
  if not connected then return true end
  for i in pairs(unpowered) do
    if not state.drills[i].is_new then return true end
    lost[state.drills[i]] = true
  end
  if next(lost) then pockets.remove(state, lost) end
  task.placed, task.stage = placed, "build"
  return false
end

-- Checks that the player can still carry on all belts, and takes out what the others leave no
-- way for.
local function step_last_check(job, task, pieces, taken)
  if not task.check then
    task.check = ways.start_check(task.search.field, pieces, taken, task.search.longest)
    return false
  end
  if not ways.step_check(task.check) then return false end
  local lost = {}
  for _, belt in ipairs(task.check.ends) do
    if belt.state == "shut" then lost[geometry.key(task.search.grid, belt.x, belt.y)] = true end
  end
  if not next(lost) then return true end
  pockets.remove_ends(task.pockets, lost)
  task.check = nil
  return true, true
end

function stages.build(job, work, task, tools)
  -- What is left of the pockets stays the same until the check is done.
  local last, is_first = task.last, not task.last
  if is_first then
    local drills, pieces, belt_stats = pockets.result(task.pockets)
    if not drills then return true end
    last = { drills = drills, pieces = pieces, belt_stats = belt_stats, taken = auto_belts.find_taken(task.search, drills, pieces) }
    if job.pole then
      for key in pairs(auto_belts.tiles_of_poles(task.search, task.placed)) do last.taken[key] = true end
    end
    task.last = last
  end
  local is_done, has_lost = step_last_check(job, task, last.pieces, last.taken)
  if has_lost then task.last = nil end
  if not is_done or has_lost then return false, is_first and WHOLE_PLAN_WORK or nil end
  build(job, work, task, { drills = last.drills, pieces = last.pieces }, task.placed, last.belt_stats, tools)
  return true, WHOLE_PLAN_WORK
end

-- Ore that needs a fluid: the pipes come before the poles, and both can cost drills. Then it
-- goes around again without those.
function stages.lay_piped(_, _, task)
  local search, plan = task.search, task.plan
  task.laid = auto_belts.lay_piped(search, plan, rows.line)
  if not task.laid then return true end
  task.stage = "find_ways"
  return false, WHOLE_PLAN_WORK
end

function stages.fill_piped(_, _, task)
  if step_pockets(task.pockets) then task.stage = "start_pipes" end
  return false
end

function stages.start_pipes(job, _, task, tools)
  task.tries = task.tries + 1
  if task.tries > MOST_TRIES then return true end
  local search, field, spec = task.search, task.search.field, job.spec
  local lost = {}
  for _, drill in ipairs(task.pockets.drills) do
    if rows.touches_pipes(search, drill.x, drill.y, drill.facing) then lost[drill] = true end
  end
  if next(lost) then pockets.remove(task.pockets, lost) end
  local drills, pieces, belt_stats = pockets.result(task.pockets)
  if not drills then return true end
  local exits, last = {}, -huge
  for _, piece in ipairs(pieces) do last = max(last, piece.x) end
  for _, piece in ipairs(pieces) do
    if piece.x == last and piece.direction == EAST then exits[#exits + 1] = piece end
  end
  -- Drills that only reach other ore have no pipe connections.
  for _, drill in ipairs(drills) do
    drill.takes_fluid = geometry.sum(search.grid, field.wet_sums, drill.x + spec.reach_first, drill.y + spec.reach_first,
      drill.x + spec.reach_last, drill.y + spec.reach_last) > 0 or nil
  end
  local pass = { drills = drills, pieces = pieces, exits = exits, taken = auto_belts.find_taken(search, drills, pieces) }
  for key in pairs(task.kept) do pass.taken[key] = true end
  for _, way in ipairs(task.pockets.ways) do
    for _, key in ipairs(way) do pass.taken[key] = true end
  end
  pass.pipes = tools.start_pipes(job, field, pass)
  task.pass, task.pipes, task.belt_stats, task.stage = pass, pass.pipes, belt_stats, "pipes"
  return false, WHOLE_PLAN_WORK
end

function stages.pipes(job, _, task, tools)
  local search, pass = task.search, task.pass
  if not pipes.step(pass.pipes) then return false end
  task.pipes = nil
  local lost = tools.finish_pipes(job, search.field, pass)
  if next(lost) then
    pockets.remove(task.pockets, lost)
    task.stage = "start_pipes"
    return false
  end
  task.placed, task.stage = {}, "build_piped"
  if not job.pole then return false end
  local taken = {}
  for key in pairs(pass.taken) do taken[key] = true end
  if job.pole.size == 1 and search.longest >= 1 then
    task.rows, task.level = auto_belts.rows_of(search, pass.drills, pass.pieces)
    for key in pairs(task.level) do taken[key] = nil end
    for y, row in pairs(task.rows) do
      for x in pairs(row.drops) do taken[geometry.key(search.grid, x, y)] = true end
    end
  end
  task.poles, task.stage = start_poles(job, search, pass.drills, taken, nil, task.rows), "poles_piped"
  return false
end

function stages.poles_piped(job, work, task)
  if not poles.step(task.poles) then return false end
  local placed, unpowered, connected = poles.result(task.poles)
  local pass = task.pass
  task.poles = nil
  if not connected then return true end
  if next(unpowered) then
    local lost = {}
    for i in pairs(poorer_part(job, work, task.search.field, pass.drills, unpowered)) do lost[pass.drills[i]] = true end
    pockets.remove(task.pockets, lost)
    task.stage = "start_pipes"
    return false
  end
  if task.rows then pass.pieces = auto_belts.pass_under(task.search, pass.pieces, task.rows, task.level, placed) end
  task.placed, task.stage = placed, "build_piped"
  return false
end

function stages.build_piped(job, work, task, tools)
  local pass = task.pass
  if not task.check then
    -- Only what is really there, without the tiles that were kept free.
    task.taken = auto_belts.find_taken(task.search, pass.drills, pass.pieces)
    for _, list in ipairs({ pass.piped.pipes, pass.piped.tunnels }) do
      for _, pipe in ipairs(list) do task.taken[geometry.key(task.search.grid, pipe.x, pipe.y)] = true end
    end
    if job.pole then
      for key in pairs(auto_belts.tiles_of_poles(task.search, task.placed)) do task.taken[key] = true end
    end
  end
  local is_done, has_lost = step_last_check(job, task, pass.pieces, task.taken)
  if has_lost then task.stage = "start_pipes" end
  if not is_done or has_lost then return false end
  build(job, work, task, task.pass, task.placed, task.belt_stats, tools)
  return true, WHOLE_PLAN_WORK
end

-- Does one piece of work. Returns true once all is done, and roughly how much work it was.
-- Then work.best.plan is the plan, if there is one.
function auto.step(job, work, tools)
  local index = #work.tasks
  local task = work.tasks[index]
  if not task then return true, 1 end
  local before = effort.read(task)
  local is_done, spent = run[task.kind](job, work, task, tools)
  spent = (spent or 0) + (effort.since(before) or STEP_WORK)
  if is_done then table.remove(work.tasks, index) end
  if #work.tasks > 0 then return false, spent end
  compare_goals(work)
  return true, spent
end

return auto
