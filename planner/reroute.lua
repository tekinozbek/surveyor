-- Makes a finished network of pipes smaller: fewer pieces first, then fewer that show
-- above the ground.
--
-- pipes.lua lays one connection after another and never changes one again. This takes a
-- few pieces out, joins what is left in the cheapest way, and keeps the result unless it
-- is worse, over and over. Now and then it also puts down a pipe for the others to meet
-- at, which finds junctions that no single connection would. Only for groups that are
-- `single` machines.
--
-- Call start once, then step until it returns true. The work in between is plain data.

local geometry = require("planner.geometry")
local pipes = require("planner.pipes")

local reroute = {}

local STEP_X, STEP_Y = pipes.step_x, pipes.step_y

-- A piece counts for this many pipes above the ground.
local PIECE_WEIGHT = 1000

-- How many tries in a row may fail before giving up: some, and more for each machine.
local PATIENCE, PATIENCE_EACH = 200, 15

-- The farthest from the middle of a hole that pieces are taken out.
local MAX_HOLE = 14

-- How much a try is besides its searches, in states looked at.
local TRY_WORK = 150

-- The same numbers for the same job, so that every player's game agrees.
local function random(work, limit)
  work.seed = work.seed * 16807 % 2147483647
  return work.seed % limit + 1
end

-- The network as pieces, where two connected underground pipes are one piece, and the
-- links between them. Machines are nodes too, numbered after the pieces.
local function read(work, network)
  local grid, pieces, at = work.grid, {}, {}
  for _, pipe in ipairs(network.pipes) do
    pieces[#pieces + 1] = { pipe }
    at[geometry.key(grid, pipe.x, pipe.y)] = { piece = #pieces }
  end
  for i = 1, #network.tunnels, 2 do
    pieces[#pieces + 1] = { network.tunnels[i], network.tunnels[i + 1] }
    for _, tunnel in ipairs(pieces[#pieces]) do
      at[geometry.key(grid, tunnel.x, tunnel.y)] = { piece = #pieces, dir = tunnel.dir }
    end
  end
  local links = {}
  for i = 1, #pieces + #work.groups do links[i] = {} end
  local function link(from, x, y, dir)
    local other = geometry.contains(grid, x, y) and at[geometry.key(grid, x, y)]
    if other and (not other.dir or other.dir == pipes.opposite(dir)) then
      table.insert(links[from], other.piece)
      return other.piece
    end
  end
  for i, piece in ipairs(pieces) do
    for _, tile in ipairs(piece) do
      for dir = tile.dir or 1, tile.dir or 4 do link(i, tile.x + STEP_X[dir], tile.y + STEP_Y[dir], dir) end
    end
  end
  for group, port in pairs(network.used) do
    local tile = work.groups[group].ports[port]
    local piece = link(#pieces + group, tile.x, tile.y, tile.dir)
    if piece then table.insert(links[piece], #pieces + group) end
  end
  return pieces, links
end

-- Adds to `gone` every piece that leads nowhere without the ones already in it.
local function trim(pieces, links, gone)
  local queue, head = {}, 1
  for i = 1, #pieces do queue[i] = i end
  while queue[head] do
    local i = queue[head]
    head = head + 1
    if not gone[i] then
      local count = 0
      for _, other in ipairs(links[i]) do
        if not gone[other] then count = count + 1 end
      end
      if count < 2 then
        gone[i] = true
        for _, other in ipairs(links[i]) do
          if other <= #pieces and not gone[other] then queue[#queue + 1] = other end
        end
      end
    end
  end
end

-- What is still joined without the pieces in `gone`, as parts for pipes.resume, and the
-- ports still in use. Leaves out pieces that no machine is joined to.
local function split(work, pieces, links, gone, used)
  local parts, seen, kept = {}, {}, {}
  for group in ipairs(work.groups) do
    if not seen[#pieces + group] then
      local part, queue, head = { groups = {}, pipes = {}, tunnels = {} }, { #pieces + group }, 1
      seen[#pieces + group] = true
      while queue[head] do
        local node = queue[head]
        head = head + 1
        if node > #pieces then
          table.insert(part.groups, node - #pieces)
        elseif #pieces[node] == 1 then
          table.insert(part.pipes, pieces[node][1])
        else
          for _, tunnel in ipairs(pieces[node]) do table.insert(part.tunnels, tunnel) end
        end
        for _, other in ipairs(links[node]) do
          if not gone[other] then
            if node > #pieces then kept[node - #pieces] = used[node - #pieces] end
            if not seen[other] then
              seen[other] = true
              queue[#queue + 1] = other
            end
          end
        end
      end
      parts[#parts + 1] = part
    end
  end
  return parts, kept
end

local function score(network)
  return (#network.pipes + #network.tunnels) * PIECE_WEIGHT + #network.pipes
end

-- Takes out whatever isn't needed: dead ends, and pieces with another way around them.
local function tidy(work, network)
  local pieces, links = read(work, network)
  local gone, count, ends = {}, 0, 0
  trim(pieces, links, gone)
  for i = 1, #links do
    if not gone[i] then
      count = count + 1
      for _, other in ipairs(links[i]) do
        if not gone[other] then ends = ends + 1 end
      end
    end
  end
  -- Without a loop there is one link less than there are nodes.
  local parts, used = split(work, pieces, links, gone, network.used)
  if ends / 2 >= count then
    for i = #pieces, 1, -1 do
      if not gone[i] then
        local fewer = { [i] = true }
        for piece in pairs(gone) do fewer[piece] = true end
        trim(pieces, links, fewer)
        local shorter, still_used = split(work, pieces, links, fewer, network.used)
        if #shorter == 1 then gone, parts, used = fewer, shorter, still_used end
      end
    end
  end
  return { pipes = parts[1].pipes, tunnels = parts[1].tunnels, used = used, lost = {} }
end

-- Takes out some pieces, and starts joining the rest again.
local function open_hole(work)
  local pieces, links = work.pieces, work.links
  local gone = {}
  local middle = random(work, #pieces)
  gone[middle] = true
  local tile = pieces[middle][random(work, #pieces[middle])]
  -- Half the time, only one connection.
  local reach = random(work, 2) == 1 and random(work, MAX_HOLE) or 0
  for i, piece in ipairs(pieces) do
    for _, other in ipairs(piece) do
      if math.max(math.abs(other.x - tile.x), math.abs(other.y - tile.y)) < reach then gone[i] = true end
    end
  end
  trim(pieces, links, gone)
  local parts, used = split(work, pieces, links, gone, work.best.used)
  local first
  if #parts > 2 and random(work, 2) == 1 then
    local x, y = tile.x + random(work, 2 * reach + 1) - reach - 1, tile.y + random(work, 2 * reach + 1) - reach - 1
    local is_free = geometry.contains(work.grid, x, y) and not work.taken[geometry.key(work.grid, x, y)]
    for _, part in ipairs(is_free and parts or {}) do
      for _, list in ipairs({ part.pipes, part.tunnels }) do
        for _, other in ipairs(list) do
          if other.x == x and other.y == y then is_free = false end
        end
      end
    end
    if is_free then parts[#parts + 1] = { groups = {}, pipes = { { x = x, y = y } }, tunnels = {} } end
  elseif random(work, 2) == 1 then
    first = parts[random(work, #parts)].groups[1]
  end
  work.trial = pipes.resume(work.source, parts, used, work.taken, first)
end

local function keep(work, network)
  work.best, work.score = network, score(network)
  work.pieces, work.links = read(work, network)
end

-- source: finished work from pipes.start, with every machine joined. taken: what it was
-- started with. max_work: when to stop, in states of the search looked at.
function reroute.start(source, taken, max_work)
  local work = {
    grid = source.grid, groups = source.groups, source = source, taken = taken, seed = 1, failed = 0, looked = 0,
    max_work = max_work, patience = PATIENCE + PATIENCE_EACH * #source.groups,
  }
  keep(work, tidy(work, pipes.result(source)))
  return work
end

-- Does one piece of work. Returns true once all is done.
function reroute.step(work)
  if #work.pieces < 2 or work.failed >= work.patience or work.looked >= work.max_work then return true end
  if not work.trial then
    open_hole(work)
    work.looked = work.looked + TRY_WORK
    return false
  end
  local trial, before = work.trial, work.trial.looked
  local done = pipes.step(trial)
  work.looked = work.looked + trial.looked - before
  if not done then
    -- Give up as soon as it can't end up with as few pieces as the best one.
    local count = #trial.tunnels + (trial.found and trial.found.cost or 0)
    for _, list in pairs(trial.laid) do count = count + #list end
    if count > #work.best.pipes + #work.best.tunnels then
      work.trial, work.failed = nil, work.failed + 1
    end
    return false
  end
  work.trial = nil
  local network = pipes.result(trial)
  work.failed = work.failed + 1
  if next(network.lost) then return false end
  network = tidy(work, network)
  local new = score(network)
  if new < work.score then work.failed = 0 end
  -- An equal one is just as good, and can lead to better ones.
  if new <= work.score then keep(work, network) end
  return false
end

-- How far it is at least, from 0 to 1.
function reroute.progress(work)
  return math.min(1, work.looked / work.max_work)
end

-- Returns the same as pipes.result.
function reroute.result(work)
  return work.best
end

return reroute
