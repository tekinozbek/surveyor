-- How much ore a layout gives over time, instead of only on the first day.
--
-- Drills at the edge of a patch reach only a little ore, and often the poorest. They soon run
-- out, so a layout with many of them starts well and then gets slower.

local geometry = require("planner.geometry")

local lasting = {}

-- A layout is judged by its average output until this share of the ore is mined.
local SHARE_MINED = 0.5
-- If the drills reach less than that, until this share of what they reach is mined.
local MOST_OF_REACHED = 0.95

-- This is close after a few steps, because each one goes to where the drills that still run now
-- would be done.
local MOST_STEPS = 12

-- What each drill gets to mine, if all that reach a tile share its ore. count: how many drills
-- reach each tile, by geometry.key.
local function share_out(field, drills, count)
  local amounts, offsets, own = field.amounts, field.reach_offsets, {}
  for i, drill in ipairs(drills) do
    local base, sum = geometry.key(field.grid, drill.x, drill.y), 0
    for k = 1, #offsets do
      local key = base + offsets[k]
      local amount = amounts[key]
      if amount then sum = sum + amount / count[key] end
    end
    own[i] = sum
  end
  return own
end

-- The average output of these drills until half of the ore is mined. Those that fill the same
-- side of a belt share its room: their `exit`, or else their lane and side. has_room: count as if
-- every belt had room for all.
function lasting.output(job, field, drills, count, reached, has_room)
  if #drills == 0 then return 0 end
  local own, sides, by_side = share_out(field, drills, count), {}, {}
  for i, drill in ipairs(drills) do
    local id = drill.exit or drill.lane * 2 + drill.side - 1
    if not by_side[id] then
      by_side[id] = {}
      sides[#sides + 1] = by_side[id]
    end
    table.insert(by_side[id], { rate = drill.rate, own = own[i] })
  end
  local capacity = has_room and math.huge or job.spec.side_capacity
  local goal = math.min(SHARE_MINED * job.total_amount, MOST_OF_REACHED * reached)
  local time = 0
  for _ = 1, MOST_STEPS do
    local mined, speed = 0, 0
    for _, side in ipairs(sides) do
      local side_mined, side_speed = 0, 0
      for _, drill in ipairs(side) do
        if drill.rate * time < drill.own then
          side_mined, side_speed = side_mined + drill.rate * time, side_speed + drill.rate
        else
          side_mined = side_mined + drill.own
        end
      end
      if side_mined >= capacity * time and side_speed > capacity or side_mined > capacity * time then
        side_mined, side_speed = capacity * time, capacity
      end
      mined, speed = mined + side_mined, speed + side_speed
    end
    if mined >= goal * (1 - 1e-6) or speed <= 0 then break end
    time = time + (goal - mined) / speed
  end
  return time > 0 and goal / time or 0
end

-- How long a drill should run at least: until half of the ore is mined by a layout that
-- carpets the patch.
function lasting.time(job)
  return SHARE_MINED * job.total_amount / job.reference_output
end

-- Which part of that time a drill at (x, y) runs, from 0 to 1. Its neighbours share its ore.
function lasting.share_of_time(job, field, x, y, rate)
  local spec = job.spec
  local amount = geometry.sum(field.grid, field.amount_sums, x + spec.reach_first, y + spec.reach_first,
    x + spec.reach_last, y + spec.reach_last)
  local own = amount * spec.size * spec.size / (spec.span * spec.span)
  return math.min(1, own / (rate * lasting.time(job)))
end

return lasting
