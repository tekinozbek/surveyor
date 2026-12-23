-- Places beacons around the pumpjacks of a field, where they speed up the most.
--
-- beacon = { name, size, supply, electric, speed, profile, useful_count }
--   supply: how far it reaches from its edge, in tiles
--   speed: how much one beacon alone speeds a machine up, with its modules in. If that is
--     nothing, because they only save energy, every machine counts the same.
--   profile: what each beacon is worth when 1, 2, 3... of them reach the same machine
--   useful_count: how many can help one machine, or nil if there is no limit
--
-- Call start once, then step until it returns true. The work in between is plain data.

local geometry = require("planner.geometry")

local beacons = {}

local EPSILON = 1e-6

-- What an extra beacon is worth to a machine that already has as many as asked for.
local EXTRA_WORTH = 0.1

-- A spot that a pole already powers is worth this much more, because it needs no new one.
local POWERED_WORTH = 1.1

-- Rough amount of work for one step, in spots looked at.
local STEP_SIZE = 12000

-- How many beacons that work alone would do the same as `count` together.
local function strength_of(beacon, count)
  if count == 0 then return 0 end
  local profile = beacon.profile
  return count * (profile[math.min(count, #profile)] or 1)
end

-- How far apart the centres can be for a beacon to reach a machine.
local function reach_of(beacon, size)
  return beacon.supply + (beacon.size + size) / 2 - EPSILON
end

-- Calls visit(spot) for each spot whose beacon has its centre within `reach` of (cx, cy).
local function each_spot(work, cx, cy, reach, visit)
  local grid, half = work.grid, work.beacon.size / 2
  for y = math.max(grid.y0, math.ceil(cy - reach - half)), math.min(grid.y1, math.floor(cy + reach - half)) do
    for x = math.max(grid.x0, math.ceil(cx - reach - half)), math.min(grid.x1, math.floor(cx + reach - half)) do
      local spot = work.by_key[geometry.key(grid, x, y)]
      if spot then visit(spot) end
    end
  end
end

-- What one more beacon would add to a machine.
local function worth_of(work, index)
  local count = work.counts[index]
  local gain = strength_of(work.beacon, count + 1) - strength_of(work.beacon, count)
  if work.beacon.speed > 0 then gain = gain * work.beacon.speed * work.machines[index].rate end
  return count < work.wanted and gain or gain * EXTRA_WORTH
end

local function find_spots(work)
  local grid, size, closed = work.grid, work.beacon.size, work.closed
  local reach = reach_of(work.beacon, work.machine_size)
  for index, machine in ipairs(work.machines) do
    local cx, cy = machine.x + work.machine_size / 2, machine.y + work.machine_size / 2
    for y = math.ceil(cy - reach - size / 2), math.floor(cy + reach - size / 2) do
      for x = math.ceil(cx - reach - size / 2), math.floor(cx + reach - size / 2) do
        if geometry.contains(grid, x, y) and geometry.contains(grid, x + size - 1, y + size - 1) then
          local key = geometry.key(grid, x, y)
          local spot = work.by_key[key]
          if spot == nil then
            spot = { x = x, y = y, reaches = {}, is_powered = false }
            for ty = y, y + size - 1 do
              for tx = x, x + size - 1 do
                if closed[geometry.key(grid, tx, ty)] then spot = false end
              end
            end
            work.by_key[key] = spot
            if spot then work.spots[#work.spots + 1] = spot end
          end
          if spot then table.insert(spot.reaches, index) end
        end
      end
    end
  end
  for _, pole in ipairs(work.poles) do
    local half = work.pole.size / 2
    each_spot(work, pole.x + half, pole.y + half, work.pole.supply + size / 2 - EPSILON, function(spot)
      spot.is_powered = true
    end)
  end
end

-- Puts a beacon on the best spot. Returns false if no spot is worth it.
local function place_next(work)
  local best, best_worth = nil, EPSILON
  for _, spot in ipairs(work.spots) do
    local worth, is_wanted = 0, false
    for _, index in ipairs(spot.reaches) do
      worth = worth + work.worth[index]
      is_wanted = is_wanted or work.counts[index] < work.wanted
    end
    if spot.is_powered then worth = worth * POWERED_WORTH end
    if is_wanted and worth > best_worth then best, best_worth = spot, worth end
  end
  if not best then return false end
  work.placed[#work.placed + 1] = { x = best.x, y = best.y, size = work.beacon.size, reaches = best.reaches }
  for _, index in ipairs(best.reaches) do
    work.counts[index] = work.counts[index] + 1
    work.worth[index] = worth_of(work, index)
  end
  local left, size = {}, work.beacon.size
  for _, spot in ipairs(work.spots) do
    if math.abs(spot.x - best.x) >= size or math.abs(spot.y - best.y) >= size then left[#left + 1] = spot end
  end
  work.spots = left
  return true
end

-- Drops beacons that later ones made needless.
local function drop_needless(work)
  for i = #work.placed, 1, -1 do
    local is_needed = false
    for _, index in ipairs(work.placed[i].reaches) do
      if work.counts[index] <= work.wanted then is_needed = true end
    end
    if not is_needed then
      for _, index in ipairs(work.placed[i].reaches) do work.counts[index] = work.counts[index] - 1 end
      table.remove(work.placed, i)
    end
  end
end

-- machines: list with top-left x, y and `rate`, all of machine_size. wanted: how many
-- beacons should reach each machine, if they fit, or nil for as many as fit and help. closed: set of
-- geometry.key where nothing can stand. pole_list: poles that are there already, or {}.
function beacons.start(grid, machines, machine_size, beacon, wanted, closed, pole, pole_list)
  local work = {
    grid = grid, machines = machines, machine_size = machine_size, beacon = beacon, wanted = wanted or beacon.useful_count or 1e9,
    closed = closed, pole = pole, poles = pole_list, spots = {}, by_key = {}, counts = {}, worth = {}, placed = {},
  }
  for index in ipairs(machines) do
    work.counts[index] = 0
    work.worth[index] = worth_of(work, index)
  end
  return work
end

-- Does one piece of work. Returns true once all is done.
function beacons.step(work)
  if work.by_key and not work.found then
    find_spots(work)
    work.found, work.by_key = true, nil
    return false
  end
  local budget = STEP_SIZE
  repeat
    budget = budget - #work.spots - 100
    if not place_next(work) then
      drop_needless(work)
      return true
    end
  until budget < 0
  return false
end

-- Returns the beacons, with top-left x, y and size.
function beacons.result(work)
  local list = {}
  for i, beacon in ipairs(work.placed) do list[i] = { x = beacon.x, y = beacon.y, size = beacon.size } end
  return list
end

-- How many of these beacons reach a machine, and what they multiply its speed by.
function beacons.effect_on(beacon, list, machine, machine_size)
  local count, reach = 0, reach_of(beacon, machine_size)
  local shift = (beacon.size - machine_size) / 2
  for _, other in ipairs(list) do
    if math.abs(other.x + shift - machine.x) <= reach and math.abs(other.y + shift - machine.y) <= reach then
      count = count + 1
    end
  end
  return count, 1 + strength_of(beacon, count) * beacon.speed
end

return beacons
