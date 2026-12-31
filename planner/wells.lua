-- Plans a field of wells, such as crude oil: a pumpjack on each well, one network of
-- pipes, power poles, and beacons if asked for.
--
-- Like planner/layout.lua, this never touches the game world, and is used the same way:
-- wells.start(request) once, then wells.step until it returns true, then wells.result.
--
-- request = {
--   wells   = { { x, y, rate }, ... }     centre of each well, and fluid per second from it at
--                                         a strength of 1
--   blocked = { { x, y }, ... }           tiles nothing may be built on
--   existing = what new pipes must not connect to, see planner/existing.lua
--   jack    = { name, size, electric, fluid_ports, can_mirror, strength, modules }
--             see pipes.ports_of. strength: its speed and productivity together, with modules
--   pipe    = { name, underground, underground_distance }
--   pole    = { name, size, supply, wire }
--   beacon  = nil, or what planner/beacons.lua takes, with `modules` to pass on to the plan
--   beacons_each = 2                      how many should reach each pumpjack, or nil for
--                                         as many as fit and help
-- }
--
-- The pipes take the longest and depend on neither poles nor beacons. A result has them as
-- `routed`, and wells.start(request, routed) uses them again if the rest is the same. If the
-- poles left out pumpjacks, that only counts for the same pole.

local geometry = require("planner.geometry")
local pipes = require("planner.pipes")
local poles = require("planner.poles")
local beacons = require("planner.beacons")
local existing = require("planner.existing")
local reroute = require("planner.reroute")

local wells = {}

-- How much of the search to spend on improving the pipes, in states looked at.
local REROUTE_WORK = 300000

-- Empty tiles to keep around the field, for going around things.
local MARGIN = 8

-- What a step counts as, and a state of the search, see planner/effort.lua.
local PIPE_WORK, POLE_WORK, STATE_WORK = 6500, 5500, 13

local FLOW = geometry.directions.east -- makes the planner's frame the same as the world's

local function each_tile(jack, size, visit)
  for y = jack.y, jack.y + size - 1 do
    for x = jack.x, jack.x + size - 1 do visit(x, y) end
  end
end

-- How many tiles around the pumpjacks the plan can use.
function wells.margin(request)
  local beacon = request.beacon
  return math.max(MARGIN, beacon and math.ceil(beacon.size + beacon.supply) + 2 or 0)
end

-- Text that differs whenever the pipes could come out differently.
local function signature_of(request, grid)
  local parts = {
    request.jack.name, request.pipe.name, request.pipe.underground or "", request.pipe.underground_distance or 0,
    grid.x0, grid.y0, grid.x1, grid.y1,
  }
  for _, list in ipairs({ request.wells, request.blocked or {} }) do
    parts[#parts + 1] = "/"
    for _, tile in ipairs(list) do parts[#parts + 1] = tile.x .. "," .. tile.y .. "," .. (tile.rate or "") end
  end
  local there = request.existing or {}
  for _, list in ipairs({ there.openings or {}, there.tunnels or {} }) do
    parts[#parts + 1] = "/"
    for _, tile in ipairs(list) do parts[#parts + 1] = tile.x .. "," .. tile.y .. "," .. tile.direction end
  end
  return table.concat(parts, " ")
end

local function pole_id(pole)
  return pole and table.concat({ pole.name, pole.size, pole.supply, pole.wire }, " ")
end

-- Takes over what `other`, a job that isn't done yet, has found out about the pipes, if they are
-- the same for this one.
local function take_over(job, other)
  if other.signature ~= job.signature then return end
  if other.without_power > 0 and pole_id(other.pole) ~= pole_id(job.pole) then return end
  if other.stage and other.stage ~= "reroute" then return end
  job.jacks, job.networks, job.work, job.stage, job.cursor = other.jacks, other.networks, other.work, other.stage, other.cursor
  job.without_power = other.without_power
end

-- unfinished: a job that this one replaces, or nil. Don't use that one any more.
function wells.start(request, routed, unfinished)
  routed = unfinished and unfinished.routed or routed
  local source = request.jack
  if not request.wells or #request.wells == 0 then return nil, "no-resources" end
  if not source.fluid_ports or #source.fluid_ports == 0 then return nil, "bad-drill" end
  local size = source.size
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  local jacks = {}
  for i, well in ipairs(request.wells) do
    local x, y = math.floor(well.x - size / 2 + 0.5), math.floor(well.y - size / 2 + 0.5)
    jacks[i] = { x = x, y = y, rate = well.rate }
    x0, y0 = math.min(x0, x), math.min(y0, y)
    x1, y1 = math.max(x1, x + size - 1), math.max(y1, y + size - 1)
  end
  local margin = wells.margin(request)
  local grid = geometry.new_grid(x0 - margin, y0 - margin, x1 + margin, y1 + margin)
  local blocked = {}
  for _, tile in ipairs(request.blocked or {}) do
    local x, y = math.floor(tile.x), math.floor(tile.y)
    if geometry.contains(grid, x, y) then blocked[geometry.key(grid, x, y)] = 1 end
  end

  -- Richest first, so that where two pumpjacks would overlap the better one stays.
  table.sort(jacks, function(a, b)
    if a.rate ~= b.rate then return a.rate > b.rate end
    if a.y ~= b.y then return a.y < b.y end
    return a.x < b.x
  end)
  local job = {
    kind = "wells", grid = grid, blocked = blocked, existing = existing.read(request.existing, grid, FLOW), jacks = {}, total = #jacks, cursor = 0,
    signature = signature_of(request, grid), beacon = request.beacon, beacons_each = request.beacons_each,
    jack = {
      name = source.name, size = size, electric = source.electric ~= false, fluid_ports = source.fluid_ports, can_mirror = source.can_mirror, modules = source.modules,
      strength = source.strength or 1,
    },
    pipe = request.pipe, pole = request.pole,
    networks = {}, without_power = 0,
  }
  local taken = {}
  for _, jack in ipairs(jacks) do
    local is_free = true
    each_tile(jack, size, function(x, y)
      local key = geometry.key(grid, x, y)
      if taken[key] or blocked[key] then is_free = false end
    end)
    if is_free then
      each_tile(jack, size, function(x, y) taken[geometry.key(grid, x, y)] = true end)
      job.jacks[#job.jacks + 1] = jack
    end
  end
  if #job.jacks == 0 then return nil, "no-layout" end
  if routed and routed.signature == job.signature and (not routed.pole or routed.pole == pole_id(job.pole)) then
    job.jacks, job.networks, job.routed, job.without_power = routed.jacks, routed.networks, routed, routed.without_power or 0
    job.stage, job.cursor = "power", 1
  elseif unfinished then
    take_over(job, unfinished)
  end
  return job
end

-- The tiles the pumpjacks take up, and optionally those where no pipe can go.
local function find_taken(job, with_blocked)
  local taken = {}
  for _, jack in ipairs(job.jacks) do
    each_tile(jack, job.jack.size, function(x, y) taken[geometry.key(job.grid, x, y)] = true end)
  end
  if with_blocked then
    for key in pairs(job.blocked) do taken[key] = true end
    for key in pairs(job.existing.openings) do taken[key] = true end
  end
  return taken
end

-- Every way to turn a pumpjack that leaves room for a pipe and doesn't connect it to what is there,
-- as ports that each say how it faces.
local function ways_to_face(job, jack)
  local ports, seen = {}, {}
  for mirror = 0, job.jack.can_mirror and 1 or 0 do
    for facing = 0, 12, 4 do
      local list = pipes.ports_of(job.jack.fluid_ports, job.jack.size, jack.x, jack.y, facing, mirror == 1)
      local is_apart = not existing.touches(job.existing, job.grid, list)
      for _, port in ipairs(list) do
        local id, key = port.x .. "," .. port.y .. "," .. port.dir, geometry.key(job.grid, port.x, port.y)
        if is_apart and not seen[id] and not job.blocked[key] and not job.existing.openings[key] then
          seen[id] = true
          port.facing, port.mirror = facing, mirror == 1
          ports[#ports + 1] = port
        end
      end
    end
  end
  return ports
end

-- Takes out jacks that can't be used, and starts over.
local function drop(job, lost)
  local kept = {}
  for i, jack in ipairs(job.jacks) do
    if not lost[i] then kept[#kept + 1] = jack end
  end
  job.jacks, job.networks, job.cursor, job.work, job.stage, job.plan = kept, {}, 0, nil, nil, nil
  if #kept == 0 then job.done = true end
end

-- The port that a pumpjack uses. One that is alone can use any.
local function port_of(network, i)
  return network.ports[i][network.used[i] or 1]
end

local function build_plan(job, network, placed, placed_beacons)
  local size, entities, ports, rate, short = job.jack.size, {}, {}, 0, 0
  for i, jack in ipairs(job.jacks) do
    local port = port_of(network, i)
    -- Pipes that pass another port of the pumpjack connect to it too.
    for _, own in ipairs(pipes.ports_of(job.jack.fluid_ports, size, jack.x, jack.y, port.facing, port.mirror)) do
      ports[#ports + 1] = own
    end
    local count, speed_up = 0, 1
    if job.beacon then count, speed_up = beacons.effect_on(job.beacon, placed_beacons, jack, size) end
    if job.beacon and count < (job.beacons_each or 0) then short = short + 1 end
    rate = rate + jack.rate * job.jack.strength * speed_up
    entities[i] = {
      kind = "drill", name = job.jack.name, x = jack.x + size / 2, y = jack.y + size / 2, size = size,
      direction = port.facing, mirror = port.mirror or nil, modules = job.jack.modules,
    }
  end
  if #job.jacks == 1 then ports = {} end
  local count = pipes.add_to_plan(entities, job.pipe, network, ports, FLOW)
  local function add(kind, source, list)
    for _, tile in ipairs(list) do
      entities[#entities + 1] = {
        kind = kind, name = source.name, x = tile.x + source.size / 2, y = tile.y + source.size / 2,
        size = source.size, modules = source.modules,
      }
    end
  end
  add("beacon", job.beacon, placed_beacons)
  add("pole", job.pole, placed)
  return {
    style = "wells", entities = entities, pole = job.pole and job.pole.name,
    stats = {
      drills = #job.jacks, wells = job.total, pipes = count, poles = #placed, beacons = #placed_beacons,
      short_of_beacons = short, output = rate, without_power = job.without_power,
    },
  }
end

-- Joins the pumpjacks with pipes.
local function step_pipes(job)
  if not job.work then
    local groups, lost = {}, {}
    for i, jack in ipairs(job.jacks) do
      groups[i] = { ports = ways_to_face(job, jack), single = true }
      if #groups[i].ports == 0 then lost[i] = true end
    end
    if next(lost) then return drop(job, lost) end
    job.work = pipes.start(
      job.grid, groups, find_taken(job, true), job.pipe.underground_distance, job.existing.pipe_lines)
    return
  end
  if not pipes.step(job.work) then return end
  local network = pipes.result(job.work)
  -- Pumpjacks that are walled in can't be used.
  if next(network.lost) then return drop(job, network.lost) end
  job.networks = { network }
  job.stage, job.work = "reroute", reroute.start(job.work, find_taken(job, true), REROUTE_WORK)
end

-- Improves the network. The first one stays behind it, in case the new one leaves no room for
-- poles.
local function step_reroute(job)
  local before = job.work.looked
  if not reroute.step(job.work) then return (job.work.looked - before) * STATE_WORK end
  local ports = {}
  for i, group in ipairs(job.work.groups) do ports[i] = group.ports end
  table.insert(job.networks, 1, reroute.result(job.work))
  for i, network in ipairs(job.networks) do
    job.networks[i] = { pipes = network.pipes, tunnels = network.tunnels, used = network.used, ports = ports }
  end
  job.routed = {
    signature = job.signature, jacks = job.jacks, networks = job.networks, without_power = job.without_power,
    pole = job.without_power > 0 and pole_id(job.pole) or nil,
  }
  job.stage, job.cursor, job.work = "power", 1, nil
end

-- Finds a free way from the pipes to the edge of the grid, to keep beacons and more poles
-- from walling them in. Returns the keys of its tiles, or an empty list if there is none.
local function find_way_out(job, network, taken)
  local grid, queue, before, head = job.grid, {}, {}, 1
  local function reach(x, y, from)
    local key = geometry.key(grid, x, y)
    if not taken[key] and not job.blocked[key] and before[key] == nil then
      before[key] = from
      queue[#queue + 1] = { x = x, y = y, key = key }
    end
  end
  local function spread(x, y, from)
    for dir = 1, 4 do
      local nx, ny = x + pipes.step_x[dir], y + pipes.step_y[dir]
      if geometry.contains(grid, nx, ny) then reach(nx, ny, from) end
    end
  end
  for _, pipe in ipairs(network.pipes) do spread(pipe.x, pipe.y, 0) end
  if #job.jacks == 1 then
    local port = port_of(network, 1)
    reach(port.x, port.y, 0)
  end
  while queue[head] do
    local tile = queue[head]
    head = head + 1
    if tile.x == grid.x0 or tile.x == grid.x1 or tile.y == grid.y0 or tile.y == grid.y1 then
      local way, key = {}, tile.key
      while key ~= 0 do
        way[#way + 1] = key
        key = before[key]
      end
      return way
    end
    spread(tile.x, tile.y, tile.key)
  end
  return {}
end

local function find_taken_with(job, network, list)
  local taken = find_taken(job, false)
  for _, tiles in ipairs({ network.pipes, network.tunnels }) do
    for _, pipe in ipairs(tiles) do taken[geometry.key(job.grid, pipe.x, pipe.y)] = true end
  end
  if #job.jacks == 1 then
    local port = port_of(network, 1)
    taken[geometry.key(job.grid, port.x, port.y)] = true
  end
  for _, beacon in ipairs(list) do
    each_tile(beacon, beacon.size, function(x, y) taken[geometry.key(job.grid, x, y)] = true end)
  end
  return taken
end

-- The next network, after one that can't be powered. Leaves out pumpjacks if none can.
local function give_up_on(job, unpowered)
  job.unpowered = job.unpowered or next(unpowered) and unpowered or nil
  job.cursor, job.work = job.cursor + 1, nil
  if job.networks[job.cursor] then return end
  local set = job.unpowered
  job.unpowered = nil
  if not set then
    job.done = true
    return
  end
  for _ in pairs(set) do job.without_power = job.without_power + 1 end
  drop(job, set)
end

local function finish(job, placed, list)
  job.plan, job.work, job.done = build_plan(job, job.networks[job.cursor], placed, list), nil, true
end

-- Powers the pumpjacks first, so that beacons can't take the room for that.
local function step_power(job)
  local network = job.networks[job.cursor]
  local placed = {}
  if job.jack.electric then
    if not job.work then
      job.work = poles.start(
        job.grid, job.jacks, job.jack.size, job.pole, find_taken_with(job, network, {}), job.blocked)
      return
    end
    if not poles.step(job.work) then return end
    local unpowered, connected
    placed, unpowered, connected = poles.result(job.work)
    if next(unpowered) or not connected then return give_up_on(job, unpowered) end
  end
  if not job.beacon then return finish(job, placed, {}) end
  local closed = find_taken_with(job, network, {})
  for key in pairs(job.blocked) do closed[key] = true end
  if job.pole then
    for _, pole in ipairs(placed) do
      each_tile(pole, job.pole.size, function(x, y) closed[geometry.key(job.grid, x, y)] = true end)
    end
  end
  job.way_out = find_way_out(job, network, closed)
  for _, key in ipairs(job.way_out) do closed[key] = true end
  job.stage, job.placed = "beacons", placed
  job.work = beacons.start(
    job.grid, job.jacks, job.jack.size, job.beacon, job.beacons_each, closed, job.pole, placed)
end

local function step_beacons(job)
  if not beacons.step(job.work) then return end
  local list = beacons.result(job.work)
  if not job.beacon.electric or #list == 0 then return finish(job, job.placed, list) end
  local taken = find_taken_with(job, job.networks[job.cursor], list)
  for _, key in ipairs(job.way_out) do taken[key] = true end
  local machines = {}
  for _, beacon in ipairs(list) do machines[#machines + 1] = beacon end
  if job.jack.electric then
    for _, jack in ipairs(job.jacks) do machines[#machines + 1] = jack end
  end
  job.stage, job.list = "more-poles", list
  job.work = poles.start(job.grid, machines, job.jack.size, job.pole, taken, job.blocked, job.placed)
end

-- Adds poles for the beacons, and leaves out those that no pole can reach.
local function step_more_poles(job)
  if not poles.step(job.work) then return end
  local placed, unpowered, connected = poles.result(job.work)
  if not connected then return finish(job, job.placed, {}) end
  local list = {}
  for i, beacon in ipairs(job.list) do
    if not unpowered[i] then list[#list + 1] = beacon end
  end
  finish(job, placed, list)
end

-- For each stage: its step, how much work that is unless it returns that itself, and how far
-- the job is by then.
local STAGES = {
  reroute = { step_reroute, PIPE_WORK, 0.1 }, power = { step_power, POLE_WORK, 0.7 },
  beacons = { step_beacons, POLE_WORK, 0.8 }, ["more-poles"] = { step_more_poles, POLE_WORK, 0.9 },
}

-- Does about `budget` worth of work, and at least one piece. Returns true once done.
function wells.step(job, budget)
  local spent = 0
  while not job.done and spent < budget do
    local stage = STAGES[job.stage] or { step_pipes, PIPE_WORK }
    spent = spent + (stage[1](job) or stage[2])
  end
  return job.done or false
end

function wells.progress(job)
  if job.done then return 1 end
  if job.stage == "reroute" then return 0.1 + 0.6 * reroute.progress(job.work) end
  return job.stage and STAGES[job.stage][3] or 0.05
end

function wells.result(job)
  if not job.done then return nil, "not-finished" end
  if not job.plan then return nil, "no-layout" end
  return { best = job.plan, plans = { job.plan }, routed = job.routed }
end

-- Plans everything in one go.
function wells.plan(request)
  local job, problem = wells.start(request)
  if not job then return nil, problem end
  while not wells.step(job, 1e6) do end
  return wells.result(job)
end

return wells
