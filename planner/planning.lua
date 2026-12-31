-- Plans ore patches and oil fields, also when the player leaves the choice of the pole to us.
--
-- This takes the requests of planner/layout.lua and planner/wells.lua, and is used the same way:
-- start, then step until it returns true, then result. A request can have `poles`, a list of the
-- poles to choose from, in place of `pole`. The patch is then planned with each pole that has a
-- chance, and the best plan wins. All poles of a plan are of the same kind.
--
-- Each plan says which `pole` it was made for, if it needs any. A job is plain data, so it can
-- live in `storage`.

local layout = require("planner.layout")
local wells = require("planner.wells")

local planning = {}

-- Wells take little work for each pole, because the pipes are only planned once.
local MOST_FOR_WELLS = 8

-- Ore on another piece of land only counts if it is at least this share of all.
local WORTH_REACHING = 0.05

-- What a pole costs for each tile that it stands on, in pumpjacks. Large poles also take more to
-- make. One that has fewer beacons than asked for loses this much.
local POLE_COST, SHORT_COST = 0.05, 0.25

local function planner_of(job)
  return job.kind == "wells" and wells or layout
end

local function with_pole(request, pole)
  local copy = {}
  for name, value in pairs(request) do copy[name] = value end
  copy.poles, copy.pole = nil, pole
  return copy
end

-- The share of the ground that the poles take up, if they stand as far apart as they can and still
-- power every drill in between.
local function ground_share(pole, drill_size)
  local apart = math.max(pole.size, math.min(math.floor(pole.wire), math.floor(2 * pole.supply + drill_size - 1)))
  return pole.size * pole.size / (apart * apart)
end

-- Which poles are worth a plan for ore: the best one of a single tile, which fits in the rows of
-- belts, and the best larger one. A quick guess says which that is, because planning takes long.
function planning.poles_for_ore(poles, drill_size)
  local small, large
  local function better(pole, best)
    if not best then return pole end
    local own, other = ground_share(pole, drill_size), ground_share(best, drill_size)
    if own ~= other then return own < other and pole or best end
    return pole.supply > best.supply and pole or best
  end
  for _, pole in ipairs(poles) do
    if pole.size == 1 then small = better(pole, small) else large = better(pole, large) end
  end
  local list = {}
  list[1] = small
  list[#list + 1] = large
  return list
end

-- The pieces of land that the obstacles split the ore into, each with how many tiles of ore are on
-- it and the tiles at its edge. Returns nil if all ore is on one piece.
local function split_land(request)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  local target, ore, blocked, count = request.target or request.resources[1].name, {}, {}, 0
  local function is_wanted(tile) return not tile.is_foreign and (request.allow_mixed or tile.name == target) end
  for _, tile in ipairs(request.resources) do
    if is_wanted(tile) then
      x0, y0 = math.min(x0, tile.x), math.min(y0, tile.y)
      x1, y1 = math.max(x1, tile.x), math.max(y1, tile.y)
    end
  end
  local margin = layout.margin(request.drill)
  x0, y0, x1, y1 = x0 - margin, y0 - margin, x1 + margin, y1 + margin
  local width = x1 - x0 + 3 -- with a column on both sides that is never walked on
  local function key_of(x, y) return (y - y0) * width + x - x0 + 1 end
  for _, tile in ipairs(request.blocked or {}) do
    if tile.x >= x0 and tile.x <= x1 and tile.y >= y0 and tile.y <= y1 then blocked[key_of(tile.x, tile.y)] = true end
  end
  if not next(blocked) then return nil end
  local starts = {}
  for _, tile in ipairs(request.resources) do
    local key = key_of(tile.x, tile.y)
    if is_wanted(tile) and not blocked[key] and not ore[key] then
      ore[key], count, starts[#starts + 1] = true, count + 1, tile
    end
  end
  local pieces, seen, left = {}, {}, count
  for _, start in ipairs(starts) do
    if not seen[key_of(start.x, start.y)] then
      local piece, queue, head = { ore = 0, edge = {} }, { start }, 1
      seen[key_of(start.x, start.y)] = true
      -- Once all ore is found on the first piece, the rest of the land doesn't matter.
      while queue[head] and (#pieces > 0 or left > 0) do
        local tile, is_edge = queue[head], false
        head = head + 1
        if ore[key_of(tile.x, tile.y)] then piece.ore, left = piece.ore + 1, left - 1 end
        for dy = -1, 1 do
          for dx = -1, 1 do
            local x, y = tile.x + dx, tile.y + dy
            local key = key_of(x, y)
            if x >= x0 and x <= x1 and y >= y0 and y <= y1 and not seen[key] then
              if blocked[key] then
                is_edge = true
              else
                seen[key] = true
                queue[#queue + 1] = { x = x, y = y }
              end
            end
          end
        end
        if is_edge then piece.edge[#piece.edge + 1] = tile end
      end
      if piece.ore >= WORTH_REACHING * count then pieces[#pieces + 1] = piece end
      if left == 0 and #pieces <= 1 then return nil end
    end
  end
  return #pieces > 1 and pieces or nil
end

local BLOCK = 8

-- Sorts tiles into blocks of BLOCK by BLOCK tiles.
local function in_blocks(tiles)
  local blocks, at = {}, {}
  for _, tile in ipairs(tiles) do
    local x, y = math.floor(tile.x / BLOCK), math.floor(tile.y / BLOCK)
    local id = x .. "," .. y
    if not at[id] then
      at[id] = { x = x, y = y, tiles = {} }
      blocks[#blocks + 1] = at[id]
    end
    table.insert(at[id].tiles, tile)
  end
  return blocks
end

-- The least that tiles of two blocks can be apart in one direction.
local function least_apart(a, b) return math.max(0, (math.abs(a - b) - 1) * BLOCK + 1) end

-- The smallest distance between two lists of tiles, squared. Stops at the first that is `enough` or
-- less. There can be thousands of tiles, so it only compares those in blocks that are close.
local function nearest_gap(edge, other, enough)
  local nearest, others = math.huge, in_blocks(other)
  for _, from in ipairs(in_blocks(edge)) do
    for _, to in ipairs(others) do
      if least_apart(from.x, to.x) ^ 2 + least_apart(from.y, to.y) ^ 2 < nearest then
        for _, a in ipairs(from.tiles) do
          for _, b in ipairs(to.tiles) do
            local dx, dy = a.x - b.x, a.y - b.y
            nearest = math.min(nearest, dx * dx + dy * dy)
            if nearest <= enough then return nearest end
          end
        end
      end
    end
  end
  return nearest
end

-- Is there ore that wires of the length `short` may not reach from other ore, but wires of the length
-- `long` can? The shore is often taken by drills and belts, so a wire only surely gets across a gap
-- of half its length.
local function needs_long_wire(request, short, long)
  local pieces = split_land(request) or {}
  for i = 1, #pieces do
    for k = i + 1, #pieces do
      local nearest = nearest_gap(pieces[i].edge, pieces[k].edge, short * short / 4)
      if nearest > short * short / 4 and nearest <= long * long then return true end
    end
  end
  return false
end

-- The pole with the longest wire as well, if the ones in `list` can't get to all of the ore.
local function add_long_wire(request, list)
  local short, best = 0, nil
  for _, pole in ipairs(list) do short = math.max(short, pole.wire) end
  for _, pole in ipairs(request.poles) do
    if pole.wire > short and (not best or pole.wire > best.wire or pole.wire == best.wire and pole.supply > best.supply) then best = pole end
  end
  if best and needs_long_wire(request, short, best.wire) then list[#list + 1] = best end
  return list
end

-- Which poles are worth a plan for wells. Those can be far apart, so the wires matter as much as
-- the area. A pole is left out if another of its size is at least as good at both. Small ones come first.
function planning.poles_for_wells(poles)
  local list = {}
  for i, pole in ipairs(poles) do
    local is_beaten = false
    for k, other in ipairs(poles) do
      if k ~= i and other.size == pole.size and other.supply >= pole.supply and other.wire >= pole.wire
        and (k < i or other.supply > pole.supply or other.wire > pole.wire) then is_beaten = true end
    end
    if not is_beaten then
      local position = #list + 1
      while position > 1 and pole.size < list[position - 1].size do position = position - 1 end
      table.insert(list, position, pole)
    end
  end
  for i = #list, MOST_FOR_WELLS + 1, -1 do list[i] = nil end
  return list
end

local function start_ore(request, poles)
  local job = { kind = "ore-poles", jobs = {} }
  for i, pole in ipairs(poles) do
    local own, problem = layout.start(with_pole(request, pole), job.jobs[1])
    if not own then return nil, problem end
    job.jobs[i] = own
  end
  return job
end

-- Goes on with the next pole. The pipes are the same for all, unless a pole left out pumpjacks.
local function start_next(job)
  job.index = job.index + 1
  local pole = job.poles[job.index]
  if not pole then
    job.current, job.done = nil, true
    return
  end
  local problem
  job.current, problem = wells.start(with_pole(job.request, pole), job.routed)
  if not job.current then
    job.problem = problem
    return start_next(job)
  end
end

local function start_wells(request, poles, routed, unfinished)
  local job = { kind = "well-poles", request = with_pole(request, nil), poles = poles, index = 1, routed = routed }
  local problem
  job.current, problem = wells.start(with_pole(request, poles[1]), routed, unfinished)
  if not job.current then return nil, problem end
  return job
end

-- routed, unfinished: as for wells.start.
function planning.start(request, routed, unfinished)
  local is_well = request.wells ~= nil
  if unfinished and unfinished.kind == "well-poles" then
    routed, unfinished = unfinished.routed or routed, unfinished.current
  end
  local poles = request.poles
  if poles then
    if #poles == 0 then return nil, "bad-pole" end
    if is_well then
      poles = planning.poles_for_wells(poles)
    else
      poles = add_long_wire(request, planning.poles_for_ore(poles, request.drill.size))
    end
    if #poles > 1 then
      if is_well then return start_wells(request, poles, routed, unfinished) end
      return start_ore(request, poles)
    end
    request = with_pole(request, poles[1])
  end
  if is_well then return wells.start(request, routed, unfinished) end
  return layout.start(request)
end

-- Like layout.misfits. A style only counts as a misfit if no pole suits it.
function planning.misfits(request)
  if not request.poles then return layout.misfits(request) end
  local misfits
  for _, pole in ipairs(planning.poles_for_ore(request.poles, request.drill.size)) do
    local own = layout.misfits(with_pole(request, pole))
    if misfits then
      for style in pairs(misfits) do
        if not own[style] then misfits[style] = nil end
      end
    end
    misfits = misfits or own
  end
  return misfits or {}
end

-- The best plan of one style, over all poles. find: gives the plan of a job, or nil.
local function best_of(job, find)
  local best, best_job
  for _, own in ipairs(job.jobs) do
    local plan = find(own)
    if plan and layout.is_better(own, plan, best_job, best) then best, best_job = plan, own end
  end
  return best
end

local function merge_ore(job)
  local results, plans, unfit = {}, {}, nil
  for i, own in ipairs(job.jobs) do
    results[i] = layout.result(own) or {}
    if not unfit then
      unfit = {}
      for style, reason in pairs(own.unfit) do unfit[style] = reason end
    end
    for style in pairs(unfit) do
      if not own.unfit[style] then unfit[style] = nil end
    end
  end
  for _, style in ipairs(layout.styles) do
    local by_job = {}
    for i, own in ipairs(job.jobs) do
      for _, plan in ipairs(results[i].plans or {}) do
        if plan.style == style then by_job[own] = plan end
      end
    end
    local plan = best_of(job, function(own) return by_job[own] end)
    if plan then
      local position = #plans + 1
      while position > 1 and plan.score > plans[position - 1].score do position = position - 1 end
      table.insert(plans, position, plan)
    end
  end
  if #plans == 0 then return nil, "no-layout" end
  return { best = plans[1], plans = plans, unfit = unfit, target = job.jobs[1].target }
end

-- What a plan for wells is worth, in pumpjacks.
local function value_of_field(job, plan, pole)
  local stats, total = plan.stats, 0
  for _, well in ipairs(job.request.wells) do total = total + well.rate end
  local average = total * (job.request.jack.strength or 1) / #job.request.wells
  return (average > 0 and stats.output / average or stats.drills) - SHORT_COST * stats.short_of_beacons - POLE_COST * pole.size * pole.size * stats.poles
end

local function finish_field(job)
  local result, problem = wells.result(job.current)
  if result then
    local value = value_of_field(job, result.best, job.poles[job.index])
    if not job.best or value > job.best_value then job.best, job.best_value = result.best, value end
    -- The pipes from before can be for another field. Ones that only count for one pole are of no use
    -- to the next.
    local old = job.routed
    if not old or old.pole or old.signature ~= result.routed.signature then job.routed = result.routed end
  else
    job.problem = problem
  end
  start_next(job)
end

-- The job to work on. All poles get the style that the player looks at first.
local function next_ore_job(job)
  for _, own in ipairs(job.style and job.jobs or {}) do
    if not layout.has_finished(own, job.style) then return own end
  end
  for _, own in ipairs(job.jobs) do
    if not own.done then return own end
  end
end

-- Does about `budget` worth of work, and at least one piece. Returns true once the job is
-- finished. This depends only on the job, never on the clock, like in planner/layout.lua.
function planning.step(job, budget)
  if job.kind == "ore-poles" then
    local own = next_ore_job(job)
    if own then layout.step(own, budget) end
    job.done = next_ore_job(job) == nil
  elseif job.kind == "well-poles" then
    if job.current and wells.step(job.current, budget) then finish_field(job) end
  else
    return planner_of(job).step(job, budget)
  end
  return job.done or false
end

-- Like layout.prefer. Wells have no styles.
function planning.prefer(job, style)
  if job.kind == "ore-poles" then
    job.style = style
    for _, own in ipairs(job.jobs) do layout.prefer(own, style) end
  elseif planner_of(job) == layout and job.kind ~= "well-poles" then
    layout.prefer(job, style)
  end
end

-- Like layout.progress.
function planning.progress(job, style)
  if job.done then return 1 end
  if job.kind == "ore-poles" then
    local sum, is_style_done = 0, true
    for _, own in ipairs(job.jobs) do is_style_done = is_style_done and layout.has_finished(own, style) end
    for _, own in ipairs(job.jobs) do
      sum = sum + (not is_style_done and layout.has_finished(own, style) and 1 or layout.progress(own, style))
    end
    return sum / #job.jobs
  elseif job.kind == "well-poles" then
    return (job.index - 1 + wells.progress(job.current)) / #job.poles
  end
  return planner_of(job).progress(job, style)
end

-- Like layout.partial. Returns nil always for wells. With several poles, it is the best plan of
-- those that are done with the style, and `poles_done` is how many those are. Another pole can still
-- turn out better.
function planning.partial(job, style)
  if job.kind == "wells" or job.kind == "well-poles" then return nil end
  if job.kind ~= "ore-poles" then return layout.partial(job, style) end
  local count = 0
  for _, own in ipairs(job.jobs) do
    if layout.has_finished(own, style) then count = count + 1 end
  end
  if count == 0 then return nil end
  local plan = best_of(job, function(own)
    local result = layout.partial(own, style)
    return result and result.best
  end)
  return plan and { best = plan, plans = { plan }, target = job.jobs[1].target, poles_done = count } or nil
end

function planning.result(job)
  if not job.done then return nil, "not-finished" end
  if job.kind == "ore-poles" then return merge_ore(job) end
  if job.kind == "well-poles" then
    if not job.best then return nil, job.problem or "no-layout" end
    return { best = job.best, plans = { job.best }, routed = job.routed }
  end
  return planner_of(job).result(job)
end

-- Plans everything in one go.
function planning.plan(request)
  local job, problem = planning.start(request)
  if not job then return nil, problem end
  while not planning.step(job, 1e6) do end
  return planning.result(job)
end

return planning
