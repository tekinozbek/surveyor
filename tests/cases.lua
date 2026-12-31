-- Everything tests/run.lua checks about the planner, as a list of cases. A case has a name, a
-- `run` that returns what is wrong or nil, and `quick` if the quick set has it.

local auto_belts = require("planner.auto_belts")
local geometry = require("planner.geometry")
local lasting = require("planner.lasting")
local layout = require("planner.layout")
local planning = require("planner.planning")
local wells = require("planner.wells")
local support = require("tests.support")
local real_patches = require("tests.patches")

local cases = {}

local function add(name, quick, run) cases[#cases + 1] = { name = name, quick = quick, run = run } end

-- A check the quick set always has.
local function test(name, run) add(name, true, run) end

-- The same check for many seeds. The quick set only has the first few.
local function test_seeds(name, count, quick_count, run)
  for seed = 1, count do add(name .. ", seed " .. seed, seed <= quick_count, function() return run(seed) end) end
end

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

local function request(changes)
  local base = {
    resources = support.patch(function(x, y) return support.disc(x, y, 12) end),
    drill = support.drills.electric, belt = support.belts.yellow, pole = support.poles.medium,
    direction = "east",
  }
  for key, value in pairs(changes or {}) do base[key] = value end
  return base
end

-- Returns what is wrong with any of the plans, or nil. "no-layout" is only accepted where the
-- caller allows it.
local function check_all(asked, may_fail)
  local result, problem = layout.plan(asked)
  if not result then
    if may_fail and problem == "no-layout" then return nil end
    return "planner gave up: " .. tostring(problem)
  end
  for _, plan in ipairs(result.plans) do
    local fault = support.fault(asked, plan)
    if fault then return plan.style .. ": " .. fault .. "\n" .. support.draw(plan) end
  end
end

local patches = support.patches()
local obstacles = support.scattered_obstacles(3, 0.02)
local DIRECTIONS = { "north", "east", "south", "west" }

local OPTIONS = {
  { name = "patch", values = sorted_keys(patches) },
  { name = "drill", values = sorted_keys(support.drills) },
  { name = "belt", values = sorted_keys(support.belts) },
  { name = "pole", values = sorted_keys(support.poles) },
  { name = "goal", values = { "default", "output", "economy" } },
  { name = "ground", values = { "clear", "obstacles" } },
  { name = "ore", values = { "dry", "acid" } },
  { name = "direction", values = DIRECTIONS },
}

local function name_of(choice)
  local parts = {}
  for i, option in ipairs(OPTIONS) do parts[i] = choice[option.name] end
  return table.concat(parts, " / ")
end

-- Burner drills can't take a fluid, and poles don't matter to them.
local function makes_sense(choice)
  return choice.drill ~= "burner" or choice.ore == "dry" and choice.pole == "medium"
end

-- Every combination of options, but each in one direction only: the planner turns a patch to
-- face the same way before it does anything else, and "turning a patch" below checks that.
-- The directions take turns, so all of them still come up with everything.
local function list_combinations()
  local list = { {} }
  for _, option in ipairs(OPTIONS) do
    if option.name ~= "direction" then
      local longer = {}
      for _, choice in ipairs(list) do
        for _, value in ipairs(option.values) do
          local copy = { [option.name] = value }
          for key, other in pairs(choice) do copy[key] = other end
          longer[#longer + 1] = copy
        end
      end
      list = longer
    end
  end
  local kept, random = {}, support.noise(1)
  for _, choice in ipairs(list) do
    if makes_sense(choice) then
      choice.direction = DIRECTIONS[math.floor(random() * 4) + 1]
      kept[#kept + 1] = choice
    end
  end
  return kept
end

-- Marks combinations until every two options that can go together do so in at least one.
local function mark_pairs(list)
  local function pairs_of(choice)
    local keys = {}
    for i = 1, #OPTIONS do
      for j = i + 1, #OPTIONS do
        local a, b = OPTIONS[i].name, OPTIONS[j].name
        keys[#keys + 1] = a .. "=" .. choice[a] .. "," .. b .. "=" .. choice[b]
      end
    end
    return keys
  end
  local missing, keys_of = {}, {}
  for i, choice in ipairs(list) do
    keys_of[i] = pairs_of(choice)
    for _, key in ipairs(keys_of[i]) do missing[key] = true end
  end
  while next(missing) do
    local best, best_count = nil, 0
    for i, keys in ipairs(keys_of) do
      local count = 0
      for _, key in ipairs(keys) do if missing[key] then count = count + 1 end end
      if count > best_count then best, best_count = i, count end
    end
    list[best].is_quick = true
    for _, key in ipairs(keys_of[best]) do missing[key] = nil end
  end
end

-- Combinations that a change once broke while the rest of the quick set was fine.
local ONCE_BROKEN = {
  ["islands / big / yellow / big / output / obstacles / dry / south"] = true, -- a pole right after an exit
}

local combinations = list_combinations()
mark_pairs(combinations)
for _, choice in ipairs(combinations) do
  add(name_of(choice), choice.is_quick or ONCE_BROKEN[name_of(choice)], function()
    local is_blocked = choice.ground == "obstacles"
    return check_all(request({
      resources = patches[choice.patch], drill = support.drills[choice.drill], belt = support.belts[choice.belt],
      pole = support.poles[choice.pole], direction = choice.direction, goal = choice.goal,
      blocked = is_blocked and obstacles or nil, pipe = choice.ore == "acid" and support.pipe or nil,
      limit_to_belt = choice.goal == "output",
    }), is_blocked)
  end)
end

-- Obstacles make the planner lead belts around, under and into each other, which is where most
-- can go wrong. Each seed picks its own options.
test_seeds("belts find their way between obstacles", 120, 24, function(seed)
  local random = support.noise(seed * 13)
  local function pick(list) return list[math.floor(random() * #list) + 1] end
  local pole_name = pick(sorted_keys(support.poles))
  return check_all(request({
    resources = patches[pick({ "crescent", "holes", "islands", "ragged", "ring" })],
    drill = support.drills[pick({ "electric", "big" })], belt = support.belts[pick(sorted_keys(support.belts))],
    pole = support.poles[pole_name], direction = pick(DIRECTIONS), goal = pick({ "default", "output" }),
    style = pick(layout.styles), limit_to_belt = random() < 0.5,
    blocked = support.scattered_obstacles(seed * 7, pick({ 0.02, 0.04, 0.08 })),
  }), true)
end)

-- Turns tiles a quarter clockwise, `times` times.
local function turn(tiles, times)
  for _ = 1, times do
    local turned = {}
    for i, tile in ipairs(tiles) do
      turned[i] = { x = -tile.y - 1, y = tile.x, name = tile.name, amount = tile.amount }
    end
    tiles = turned
  end
  return tiles
end

for _, patch_name in ipairs({ "ragged", "crescent" }) do
  for _, drill_name in ipairs(sorted_keys(support.drills)) do
    for _, pipe in ipairs(drill_name == "burner" and { false } or { false, support.pipe }) do
      local name = "turning a patch turns its plan: " .. patch_name .. " / " .. drill_name .. (pipe and " / acid" or "")
      add(name, patch_name == "ragged", function()
        local first
        for times, direction in ipairs({ "east", "south", "west", "north" }) do
          local asked = request({
            resources = turn(patches[patch_name], times - 1), blocked = turn(obstacles, times - 1),
            drill = support.drills[drill_name], pipe = pipe or nil, direction = direction,
          })
          local fault = check_all(asked)
          if fault then return direction .. ": " .. fault end
          local stats = layout.plan(asked).best.stats
          local now = table.concat({ stats.drills, stats.belts, stats.poles, stats.output, stats.ore_tiles }, " ")
          first = first or now
          if now ~= first then return direction .. " gives " .. now .. ", but east " .. first end
        end
      end)
    end
  end
end

test_seeds("acid pipes work without underground pipes, and in dense obstacles", 8, 1, function(seed)
  local flat = { name = "pipe" }
  for _, style in ipairs(layout.styles) do
    local fault = check_all(request({ style = style, pipe = flat, blocked = support.scattered_obstacles(seed, 0.01) }), true)
      or check_all(request({ style = style, pipe = support.pipe, blocked = support.scattered_obstacles(seed, 0.08) }), true)
    if fault then return fault end
  end
end)

-- Wells at random places that leave room for a pumpjack each.
local function field(seed, count)
  local random, list = support.noise(seed), {}
  local side = math.ceil(math.sqrt(count) * 9)
  while #list < count do
    local x, y, is_free = math.floor(random() * side) + 0.5, math.floor(random() * side) + 0.5, true
    for _, other in ipairs(list) do
      if math.abs(other.x - x) < 3 and math.abs(other.y - y) < 3 then is_free = false end
    end
    if is_free then list[#list + 1] = { x = x, y = y, rate = 1 + 10 * random() } end
  end
  return list
end

local function field_request(seed, count, changes)
  local base = { wells = field(seed, count), jack = support.jack, pipe = support.pipe, pole = support.poles.medium }
  for key, value in pairs(changes or {}) do base[key] = value end
  return base
end

-- routed: the pipes of an earlier result for the same wells, if there is one.
local function plan_field(asked, routed)
  local job, problem = wells.start(asked, routed)
  if not job then return nil, problem end
  while not wells.step(job, 1e6) do end
  return wells.result(job)
end

for seed = 1, 6 do
  for _, count in ipairs({ 1, 2, 3, 8, 20 }) do
    add("a field of wells gets sound pipes and poles, " .. count .. " wells, seed " .. seed, seed == 1 and count < 20, function()
      for _, changes in ipairs({ {}, { pipe = { name = "pipe" } }, { blocked = support.scattered_obstacles(seed, 0.03) } }) do
        local routed -- the pipes, which are the same for every pole
        for _, pole_name in ipairs(sorted_keys(support.poles)) do
          changes.pole = support.poles[pole_name]
          local asked = field_request(seed * 31 + count, count, changes)
          local result, problem = plan_field(asked, routed)
          if result then
            routed = result.routed
            local fault = support.wells_fault(asked, result.best)
            if fault then return pole_name .. ": " .. fault .. "\n" .. support.draw(result.best) end
            if not changes.blocked and result.best.stats.drills < count then return pole_name .. ": a well is left out" end
          elseif not changes.blocked then
            return pole_name .. ": " .. problem
          end
        end
      end
    end)
  end
end

add("a change while the pipes are worked out doesn't start them again", true, function()
  local slow = field_request(5, 12)
  local fast = field_request(5, 12)
  fast.jack = { strength = 2 }
  for name, value in pairs(support.jack) do fast.jack[name] = fast.jack[name] or value end
  local expected = wells.plan(fast).best
  local function steps(job)
    local count = 0
    repeat count = count + 1 until wells.step(job, 1)
    return count
  end
  local total = steps((wells.start(fast)))
  for _, share in ipairs({ 0.1, 0.5, 0.95 }) do
    local before = wells.start(slow)
    for _ = 1, math.floor(total * share) do wells.step(before, 1) end
    local job = wells.start(fast, nil, before)
    local count = steps(job)
    if count > total * (1.02 - share) + 2 then return "it takes " .. count .. " of " .. total .. " steps after " .. share end
    local plan = wells.result(job).best
    if support.draw(plan) ~= support.draw(expected) then return "the plan is different" end
    if math.abs(plan.stats.output - expected.stats.output) > 1e-6 then return "the output is for the old speed" end
  end
end)

add("a well that one pole can't reach comes back with a better pole", true, function()
  -- Rock around the second well, with only a way for the pipe, which fills it.
  local blocked = {}
  for y = -7, 7 do
    for x = -7, 7 do
      local is_open = math.abs(x) <= 1 and math.abs(y) <= 1 or x == 1 and y < 0
      if not is_open then blocked[#blocked + 1] = { x = x + 30, y = y } end
    end
  end
  local asked = {
    wells = { { x = 0.5, y = 0.5, rate = 10 }, { x = 30.5, y = 0.5, rate = 10 } }, blocked = blocked,
    jack = support.jack, pipe = { name = "pipe" }, pole = support.poles.small,
  }
  local first, problem = plan_field(asked)
  if not first then return problem end
  local stats = first.best.stats
  if stats.drills ~= 1 or stats.without_power ~= 1 then return "the test well has power" end
  local again = plan_field(asked, first.routed)
  if again.best.stats.without_power ~= 1 then return "reusing the pipes forgets the reason" end
  asked.pole = support.poles.substation
  stats = plan_field(asked, first.routed).best.stats
  if stats.drills ~= 2 or stats.without_power ~= 0 then return "the well stays left out" end
end)

for seed = 1, 4 do
  for _, count in ipairs({ 1, 2, 7, 16 }) do
    add("beacons speed up pumpjacks, and get power, " .. count .. " wells, seed " .. seed, seed == 1 and count < 16, function()
      local routed = {} -- the pipes, with and without obstacles
      for _, pole_name in ipairs(sorted_keys(support.poles)) do
        for ground, blocked in ipairs({ false, support.scattered_obstacles(seed, 0.03) }) do
          local last = 0
          for _, each in ipairs({ 1, 2, 4, false }) do
            local asked = field_request(seed * 17 + count, count, {
              pole = support.poles[pole_name], beacon = support.beacon, beacons_each = each or nil, blocked = blocked or nil,
            })
            local result, problem = plan_field(asked, routed[ground])
            local name = pole_name .. ", " .. (each or "most")
            if not result and not blocked then return name .. ": " .. problem end
            if result then
              local fault = support.wells_fault(asked, result.best)
              if fault then return name .. ": " .. fault .. "\n" .. support.draw(result.best) end
              local output = result.best.stats.output
              if output < last * 0.97 then return name .. ": more beacons, but only " .. output .. " after " .. last end
              if not blocked and pole_name == "medium" and each == 2
                and support.draw(wells.plan(asked).best) ~= support.draw(result.best) then
                return name .. ": reusing the pipes changes the plan"
              end
              last, routed[ground] = output, result.routed
            end
          end
        end
      end
    end)
  end
end

test("a pumpjack without room for a pipe is left out", function()
  -- All the tiles around the pumpjack at 0, 0 that its outlet can face.
  local outlets = {}
  for _, a in ipairs({ -1, 1 }) do
    for _, b in ipairs({ -2, 2 }) do
      outlets[#outlets + 1] = { x = a, y = b }
      outlets[#outlets + 1] = { x = b, y = a }
    end
  end
  local walled, far = { x = 0.5, y = 0.5, rate = 10 }, { x = 20.5, y = 0.5, rate = 5 }
  local result, problem = plan_field(field_request(1, 1, { wells = { walled }, blocked = outlets }))
  if result or problem ~= "no-layout" then return "it is planned anyway" end
  -- The other one stays, also if it gives less.
  local best = wells.plan(field_request(1, 1, { wells = { walled, far }, blocked = outlets })).best
  if best.stats.drills ~= 1 or best.stats.output ~= 5 then return "the wrong pumpjack stays" end
  for free = 1, #outlets do
    local others = {}
    for i, tile in ipairs(outlets) do if i ~= free then others[#others + 1] = tile end end
    local asked = field_request(1, 1, { wells = { walled }, blocked = others })
    best = wells.plan(asked).best
    local fault = support.wells_fault(asked, best)
    if fault then return fault end
    for _, entity in ipairs(best.entities) do
      if entity.kind == "drill" then
        local port = support.machine_ports(entity, support.jack.fluid_ports)[1]
        local step = ({ [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } })[port.direction]
        if port.x + step[1] ~= outlets[free].x or port.y + step[2] ~= outlets[free].y then return "it faces an obstacle" end
      elseif entity.x == outlets[free].x + 0.5 and entity.y == outlets[free].y + 0.5 then
        return "a pole is in front of the only outlet"
      end
    end
  end
end)

test("beacons that only save energy still reach every pumpjack", function()
  local saver = { useful_count = 1, speed = 0, modules = {} }
  for key, value in pairs(support.beacon) do saver[key] = saver[key] or value end
  local routed, last = nil, nil
  for _, each in ipairs({ 1, 2, 4, false }) do
    local asked = field_request(2, 6, { beacon = saver, beacons_each = each or nil })
    local job = wells.start(asked, routed)
    while not wells.step(job, 1e6) do end
    local result = wells.result(job)
    routed = result.routed
    local fault = support.wells_fault(asked, result.best)
    if fault then return fault end
    local stats = result.best.stats
    if stats.beacons == 0 or stats.short_of_beacons > 0 then return "not every pumpjack has " .. tostring(each) end
    if not each and stats.beacons ~= last then return "beacons that don't help: " .. stats.beacons end
    if each == 1 then last = stats.beacons end
  end
end)

test("beacons can power up pumpjacks that need no power themselves", function()
  local jack = { name = "pumpjack", size = 3, electric = false, can_mirror = true, fluid_ports = support.jack.fluid_ports }
  local asked = field_request(4, 5, { jack = jack, beacon = support.beacon, beacons_each = 1 })
  local best = wells.plan(asked).best
  if best.stats.beacons == 0 or best.stats.poles == 0 then return "no beacons or no poles" end
  return support.wells_fault(asked, best)
end)

test("pipes for wells use few pieces", function()
  -- Four wells around a middle: each needs one underground pair to a shared pipe at most.
  local list = {}
  for i, spot in ipairs({ { 0, -10 }, { 10, 0 }, { 0, 10 }, { -10, 0 } }) do
    list[i] = { x = spot[1] + 0.5, y = spot[2] + 0.5, rate = 10 }
  end
  local stats = wells.plan(field_request(1, 1, { wells = list })).best.stats
  if stats.pipes > 9 then return stats.pipes .. " pieces" end
end)

test("a field gives the same plan every time, a step at a time", function()
  local job, last = wells.start(field_request(5, 10)), 0
  while not wells.step(job, 1) do
    local now = wells.progress(job)
    if now < last or now > 1 then return "progress went from " .. last .. " to " .. now end
    last = now
  end
  if support.draw(wells.result(job).best) ~= support.draw(wells.plan(field_request(5, 10)).best) then return "plans differ" end
end)

test_seeds("dense obstacles never crash or give an unsound plan", 25, 2, function(seed)
  for _, share in ipairs({ 0.05, 0.12, 0.3 }) do
    for _, style in ipairs({ "compact", "standard", "sparse" }) do
      local fault = check_all(request({ blocked = support.scattered_obstacles(seed, share), style = style }), true)
      if fault then return "share " .. share .. ": " .. fault end
    end
  end
end)

-- Belts and pipes that were there before, at random places outside of `keep_free`. Some run on
-- the surface, others are ends of underground ones, alone or in pairs.
local function scattered_lines(random, count, kinds, distance, keep_free)
  local list, used = {}, {}
  local function add_piece(kind, x, y, direction)
    local id = x .. "," .. y
    if used[id] or keep_free and keep_free(x, y) then return end
    used[id] = true
    list[#list + 1] = { kind = kind, x = x, y = y, direction = direction }
  end
  for _ = 1, count do
    local x, y = math.floor(random() * 44) - 22, math.floor(random() * 44) - 22
    local direction, kind = math.floor(random() * 4) * 4, kinds[math.floor(random() * #kinds) + 1]
    local dx, dy = direction == 4 and 1 or direction == 12 and -1 or 0, direction == 8 and 1 or direction == 0 and -1 or 0
    local length = 1 + math.floor(random() * (distance - 1))
    if kind == "tunnel" or kind == "pipe-tunnel" then
      add_piece(kind == "tunnel" and "tunnel-in" or kind, x, y, kind == "tunnel" and direction or (direction + 8) % 16)
      if random() < 0.7 then
        add_piece(kind == "tunnel" and "tunnel-out" or kind, x + dx * length, y + dy * length, direction)
      end
    else
      for i = 0, length - 1 do add_piece(kind, x + dx * i, y + dy * i, direction) end
    end
  end
  return list
end

test_seeds("belts and pipes stay apart from the ones that were there", 80, 16, function(seed)
  local random = support.noise(seed * 29)
  local function pick(list) return list[math.floor(random() * #list) + 1] end
  local belt, pipe = support.belts[pick(sorted_keys(support.belts))], random() < 0.5 and support.pipe or nil
  local there = scattered_lines(random, pick({ 4, 10, 25 }), { "belt", "tunnel", "pipe", "pipe-tunnel" }, belt.underground_distance)
  local list, blocked = support.existing(there, belt, support.pipe)
  local asked = request({
    resources = patches[pick({ "crescent", "round", "ragged", "ring" })], drill = support.drills[pick({ "electric", "big" })],
    belt = belt, pipe = pipe, pole = support.poles[pick(sorted_keys(support.poles))], direction = pick(DIRECTIONS),
    goal = pick({ "default", "output" }), blocked = blocked, existing = list,
  })
  local result, problem = layout.plan(asked)
  if not result then return problem ~= "no-layout" and problem or nil end
  for _, plan in ipairs(result.plans) do
    local fault = support.fault(asked, plan, there)
    if fault then return plan.style .. ": " .. fault .. "\n" .. support.draw(plan) end
  end
end)

test_seeds("pipes for wells stay apart from the ones that were there", 60, 12, function(seed)
  local random = support.noise(seed * 41)
  local asked = field_request(seed, 1 + seed % 9)
  for _, well in ipairs(asked.wells) do well.x, well.y = well.x - 12, well.y - 12 end
  local there = scattered_lines(random, 5 + seed % 12, { "pipe", "pipe-tunnel" }, 10, function(x, y)
    for _, well in ipairs(asked.wells) do
      if math.abs(well.x - x - 0.5) < 2 and math.abs(well.y - y - 0.5) < 2 then return true end
    end
  end)
  asked.existing, asked.blocked = support.existing(there, nil, support.pipe)
  local result, problem = plan_field(asked)
  if not result then return problem ~= "no-layout" and problem or nil end
  local fault = support.wells_fault(asked, result.best, there)
  if fault then return fault .. "\n" .. support.draw(result.best) end
end)

test("rows pass under a belt that runs along their way out", function()
  local there = {}
  for y = -20, 20 do there[#there + 1] = { kind = "belt", x = 15, y = y, direction = 0 } end
  local list, blocked = support.existing(there, support.belts.yellow)
  local asked = request({ existing = list, blocked = blocked })
  for _, plan in ipairs(layout.plan(asked).plans) do
    local fault = support.fault(asked, plan, there)
    if fault then return plan.style .. ": " .. fault .. "\n" .. support.draw(plan) end
    if plan.stats.coverage < 0.8 then return plan.style .. " reaches only " .. plan.stats.coverage .. "\n" .. support.draw(plan) end
  end
end)

-- A lake across the way of the belts, and ore on both sides of it and in a bay.
local function is_lake(x, y) return x >= 0 and x <= 9 and y >= -8 and y <= 3 and not (x < 5 and y > -4 and y < 1) end

for _, pole_name in ipairs({ "medium", "substation" }) do
  for i, style in ipairs({ "compact", "standard", "sparse", "tight" }) do
    for k, direction in ipairs(style == "tight" and pole_name == "substation" and {} or DIRECTIONS) do
      local name = table.concat({ "ore in a pocket behind a lake is reached", pole_name, style, direction }, ", ")
      add(name, i == k and pole_name == "medium", function()
        local asked = request({
          resources = support.patch(function(x, y) return support.disc(x, y, 12) and not is_lake(x, y) end),
          blocked = support.patch(is_lake), style = style, direction = direction, pole = support.poles[pole_name],
        })
        local fault = check_all(asked)
        if fault then return fault end
        local plan = layout.plan(asked).best
        if plan.stats.coverage < 0.92 then return "reaches only " .. plan.stats.coverage .. "\n" .. support.draw(plan) end
      end)
    end
  end
end

test("a fully blocked patch reports no-layout", function()
  local result, problem = layout.plan(request({ blocked = support.scattered_obstacles(1, 1.1) }))
  if result or problem ~= "no-layout" then return "got " .. tostring(problem) end
end)

test("bad input returns an error code", function()
  local cases = {
    ["no-resources"] = { resources = {} }, ["bad-drill"] = { drill = { size = 0 } },
    ["bad-belt"] = { belt = {} }, ["bad-pole"] = { pole = { size = 1 } },
    ["bad-style"] = { style = "nope" }, ["bad-goal"] = { goal = "nope" },
    ["bad-direction"] = { direction = "up" }, ["bad-mining-time"] = { mining_time = 0 },
  }
  for expected, changes in pairs(cases) do
    local result, problem = layout.plan(request(changes))
    if result or problem ~= expected then return "wanted " .. expected .. ", got " .. tostring(problem) end
  end
end)

test("the same request always gives the same plan", function()
  local a, b = layout.plan(request()).best, layout.plan(request()).best
  if support.draw(a) ~= support.draw(b) then return "plans differ" end
end)

test("stepping gives the same plan as doing it in one go", function()
  local job = layout.start(request({ style = "compact" }))
  local last = 0
  while not layout.step(job, 1) do
    local now = layout.progress(job)
    if now < last or now > 1 then return "progress went from " .. last .. " to " .. now end
    last = now
  end
  if support.draw(layout.result(job).best) ~= support.draw(layout.plan(request({ style = "compact" })).best) then return "plans differ" end
end)

-- Returns where a job holds something the game can't save, or nil.
local function find_unsaved(job)
  local seen = {}
  local function walk(value, path)
    if type(value) == "function" or type(value) == "userdata" then return path end
    if type(value) == "table" and not seen[value] then
      seen[value] = true
      if getmetatable(value) then return path .. " (metatable)" end
      for k, v in pairs(value) do
        local bad = walk(v, path .. "." .. tostring(k))
        if bad then return bad end
      end
    end
  end
  local bad = walk(job, "job")
  return bad and bad .. " can't be saved"
end

test("a job holds only plain data", function()
  local job = layout.start(request({ style = "compact", pipe = support.pipe }))
  while not layout.step(job, 1) do
    local turn = job.turns[1]
    local finalist = turn and turn.is_finishing and turn.finalists[turn.cursor]
    if job.flows or finalist and finalist.work then
      local bad = find_unsaved(job)
      if bad then return bad end
    end
  end
end)

test("a job for wells holds only plain data", function()
  local job = wells.start(field_request(3, 6))
  repeat
    local bad = find_unsaved(job)
    if bad then return bad end
  until wells.step(job, 1)
end)

test("drills stay off a neighbouring ore unless mixing is allowed", function()
  local ores = support.patch(function(x, y) return support.disc(x, y, 12) end)
  for _, tile in ipairs(support.patch(function(x, y) return support.disc(x - 18, y, 8) and not support.disc(x, y, 12) end, "copper-ore")) do
    ores[#ores + 1] = tile
  end
  local separate = request({ resources = ores })
  local mixed = request({ resources = ores, allow_mixed = true })
  local fault = check_all(separate) or check_all(mixed)
  if fault then return fault end
  if layout.plan(mixed).best.stats.ore_tiles <= layout.plan(separate).best.stats.ore_tiles then
    return "mixing did not add any ore"
  end
  -- An ore that the player did not select stays out of the mix.
  for _, tile in ipairs(support.patch(function(x, y) return support.disc(x + 18, y, 8) and not support.disc(x, y, 12) end, "coal")) do
    tile.is_foreign = true
    ores[#ores + 1] = tile
  end
  return check_all(request({ resources = ores, allow_mixed = true }))
end)

test("tight and woven fit more drills than compact", function()
  local drills = {}
  for _, plan in ipairs(layout.plan(request({ belt = support.belts.turbo })).plans) do drills[plan.style] = plan.stats.drills end
  for _, style in ipairs({ "tight", "woven" }) do
    if drills[style] <= drills.compact then return style .. " has " .. drills[style] .. " drills, compact " .. drills.compact end
  end
end)

test("a layout that can't work with the equipment says why", function()
  local expected = {
    { { pole = support.poles.substation }, "needs-small-pole", "needs-small-pole" },
    { { pipe = support.pipe }, nil, "no-fluid" },
    { { drill = support.drills.burner }, nil, "needs-odd-drill" },
    { { drill = support.drills.big }, nil, "needs-longer-tunnel" },
    { { belt = { name = "transport-belt", throughput = 15 } }, "needs-longer-tunnel", "needs-longer-tunnel" },
    { {}, nil, nil },
  }
  for i, case in ipairs(expected) do
    local result = layout.plan(request(case[1]))
    local has = {}
    for _, plan in ipairs(result.plans) do has[plan.style] = true end
    for k, style in ipairs({ "tight", "woven" }) do
      local reason = result.unfit[style]
      if reason ~= case[k + 1] then return i .. ": " .. style .. " says " .. tostring(reason) end
      if (reason == nil) ~= (has[style] == true) then return i .. ": " .. style .. " is planned although it can't be, or not at all" end
    end
  end
end)

test("goals pull the layout the way they say", function()
  local output = layout.plan(request({ goal = "output" })).best.stats
  local economy = layout.plan(request({ goal = "economy" })).best.stats
  if output.output <= economy.output then return "output goal did not mine faster" end
  if economy.drills >= output.drills then return "economy goal did not use fewer drills" end
  if economy.coverage < 0.95 then return "economy goal left ore behind: " .. economy.coverage end
end)

test("a substation fits at least as many drills as a medium pole", function()
  for _, patch_name in ipairs({ "round", "ring", "ragged", "crescent" }) do
    local drills = {}
    for _, pole_name in ipairs({ "medium", "substation" }) do
      local result = layout.plan(request({
        resources = patches[patch_name], drill = support.drills.electric, belt = support.belts.turbo,
        pole = support.poles[pole_name], goal = "default",
      }))
      drills[pole_name] = {}
      for _, plan in ipairs(result.plans) do drills[pole_name][plan.style] = plan.stats.drills end
    end
    for _, style in ipairs({ "standard", "compact" }) do
      if drills.substation[style] < drills.medium[style] then
        return patch_name .. " " .. style .. ": " .. drills.substation[style] .. " drills, not " .. drills.medium[style]
      end
    end
  end
end)

test("limit_to_belt never overfills a belt by more than one drill per side", function()
  local asked = request({
    resources = support.patch(function(x, y) return math.abs(x) <= 38 and math.abs(y) <= 8 end),
    drill = support.drills.big, limit_to_belt = true,
  })
  local fault = check_all(asked)
  if fault then return fault end
  for _, plan in ipairs(layout.plan(asked).plans) do
    local spare = plan.stats.potential_output - plan.stats.belts * 15
    if spare > plan.stats.belts * 2 * 2.5 then return plan.style .. " has " .. spare .. "/s too much" end
  end
end)

test("changing the layout at any time doesn't change the plans", function()
  for _, name in ipairs({ "ragged", "crescent" }) do
    local asked = request({
      resources = patches[name], blocked = support.scattered_obstacles(3, 0.05), pipe = support.pipe, direction = "west", goal = "output",
    })
    local job = layout.start(asked)
    local index = 0
    while not layout.step(job, 1) do
      if job.ending then
        index = index % #layout.styles + 1
        layout.prefer(job, layout.styles[index])
      end
    end
    local scores = {}
    for _, plan in ipairs(layout.plan(asked).plans) do scores[plan.style] = plan.score end
    for _, plan in ipairs(layout.result(job).plans) do
      if plan.score ~= scores[plan.style] then return plan.style .. " differs on " .. name end
      scores[plan.style] = nil
    end
    if next(scores) then return next(scores) .. " is missing on " .. name end
  end
end)

test("drills that drop their ore off the middle get sound plans", function()
  for size = 2, 5 do
    for _, output_x in ipairs({ size % 2 == 0 and -0.9 or 0.3, 0.9 }) do
      local drill = { name = "electric-mining-drill", size = size, radius = size / 2 + 0.99, speed = 0.5, electric = true, output_x = output_x }
      local fault = check_all(request({ resources = patches.ragged, drill = drill, direction = DIRECTIONS[size - 1], blocked = obstacles }))
      if fault then return "size " .. size .. ", " .. output_x .. ": " .. fault end
    end
  end
end)

test("rows that split never have two belts on one tile", function()
  local lay, fault, splits = auto_belts.lay_rows, nil, 0
  auto_belts.lay_rows = function(...)
    local laid, seen = lay(...), {}
    for _, belt in ipairs(laid and laid.belts or {}) do if belt.is_joining then splits = splits + 1 end end
    for _, piece in ipairs(laid and laid.pieces or {}) do
      local id = piece.x .. "," .. piece.y
      if seen[id] then fault = "two belts at " .. id end
      seen[id] = true
    end
    return laid
  end
  local ore = {}
  for y = 0, 11 do for x = 0, 84 do ore[#ore + 1] = { x = x, y = y, name = "iron-ore", amount = 1000 } end end
  for _, drill in ipairs({ { 2, -0.5 }, { 2, 0.5 }, { 3, -1 }, { 3, 0 }, { 3, 1 } }) do
    local size, output_x = drill[1], drill[2]
    local ok, problem = pcall(layout.plan, request({ resources = ore, style = "auto", belt = support.belts.yellow, drill = {
      name = "drill", size = size, radius = size / 2 + 0.49, speed = 0.75, electric = true, output_x = output_x,
    } }))
    fault = fault or not ok and problem
    if fault then fault = "size " .. size .. ", " .. output_x .. ": " .. fault break end
  end
  auto_belts.lay_rows = lay
  return fault or splits == 0 and "no row was split" or nil
end)

-- Small patches with old belts in them, and drills of many sizes. Without underground belts, each
-- of those cuts a row in two.
test_seeds("the Auto layout stays sound around old belts", 40, 6, function(seed)
  local random = support.noise(seed * 7919)
  local function int(low, high) return low + math.floor(random() * (high - low + 1)) end
  for _ = 1, 6 do
    local blobs, there, used = {}, {}, {}
    for i = 1, 3 do blobs[i] = { int(-10, 10), int(-10, 10), int(3, 8) } end
    local ore = support.patch(function(x, y)
      for _, blob in ipairs(blobs) do
        if support.disc(x - blob[1], y - blob[2], blob[3]) then return true end
      end
    end)
    for _ = 1, 6 do
      local x, y = int(-16, 16), int(-16, 16)
      if not used[x .. "," .. y] then
        used[x .. "," .. y] = true
        there[#there + 1] = { kind = "belt", x = x, y = y, direction = int(0, 3) * 4 }
      end
    end
    local size = int(2, 5)
    local belt = ({ support.belts.yellow, support.belts.turbo, { name = "transport-belt", throughput = 15 } })[int(1, 3)]
    local asked = request({
      resources = ore, belt = belt, direction = DIRECTIONS[int(1, 4)], goal = int(1, 2) == 1 and "output" or "default", style = "auto",
      drill = { name = "electric-mining-drill", size = size, radius = size / 2 + 0.99, speed = 0.5, electric = int(1, 4) > 1 },
    })
    asked.existing, asked.blocked = support.existing(there, belt)
    local result = layout.plan(asked)
    local fault = result and support.fault(asked, result.best, there)
    if fault then return fault .. "\n" .. support.draw(result.best) end
  end
end)

test("automatic direction is at least as good as any fixed one", function()
  local shape = support.patch(function(x, y) return math.abs(x) <= 5 and math.abs(y) <= 30 end)
  local auto = layout.plan(request({ resources = shape, direction = "auto", drill = support.drills.big })).best.score
  for _, direction in ipairs({ "north", "east", "south", "west" }) do
    local fixed = layout.plan(request({ resources = shape, direction = direction, drill = support.drills.big })).best.score
    if fixed > auto + 0.05 then return direction .. " scored " .. fixed .. " against " .. auto end
  end
end)

test("no plan takes more than a few seconds of the game's time", function()
  for _, style in ipairs(layout.styles) do
    local job = layout.start(request({
      resources = support.patch(function(x, y) return math.abs(x) <= 38 and math.abs(y) <= 8 end),
      drill = support.drills.big, limit_to_belt = true, style = style,
    }))
    local ticks = 1
    while not layout.step(job, 10000) do ticks = ticks + 1 end
    if ticks > 400 then return style .. " takes " .. ticks .. " ticks" end
  end
end)

-- Turns one of tests/patches.lua into a request.
local function real_request(patch)
  local ore, blocked = real_patches.read(patch)
  if patch.wells then
    return { wells = patch.wells, blocked = blocked, jack = support.jack, pipe = support.pipe, pole = support.poles.medium }
  end
  local has_uranium = patch.target == "uranium-ore"
  for _, tile in ipairs(ore) do
    has_uranium = has_uranium or patch.is_mixed and tile.name == "uranium-ore"
  end
  return request({
    resources = ore, blocked = blocked, drill = support.drills.big, direction = "auto", target = patch.target,
    allow_mixed = patch.is_mixed, pipe = has_uranium and support.pipe or nil, fluid_ores = { ["uranium-ore"] = true },
  })
end

-- The most Lua instructions that one tick of planning may take, in thousands. Counting them
-- gives the same number on every computer, unlike time.
local MOST_INSTRUCTIONS = 3500
local WORK_PER_TICK = 20000 -- like in scripts/session.lua

-- Plans in steps like the game does. Returns the result, or nil and what is wrong.
local function plan_in_ticks(planner, asked)
  local job, problem = planner.start(asked)
  if not job then return nil, "planner gave up: " .. tostring(problem) end
  local count, is_done, ticks = 0, false, 0
  repeat
    count, ticks = 0, ticks + 1
    debug.sethook(function() count = count + 1 end, "", 1000)
    is_done = planner.step(job, WORK_PER_TICK)
    debug.sethook()
    if count > MOST_INSTRUCTIONS then return nil, "tick " .. ticks .. " takes " .. count .. " thousand instructions" end
  until is_done
  return planner.result(job)
end

-- Number 14 once froze the game for seconds, looking for a way to join two groups of poles.
local function add_real(i, patch, style)
  local name = "a real patch gets sound plans without long ticks, number " .. i .. (style and ", " .. style or "")
  add(name, i == 5 or i == 13 or i == 14 or i == 66, function()
    local asked = real_request(patch)
    asked.style = style
    local result, problem = plan_in_ticks(patch.wells and wells or layout, asked)
    -- Number 63 has no room for a drill with a belt next to it.
    if i == 63 then return problem ~= "no-layout" and "expected no layout, got " .. tostring(problem) or nil end
    if not result then return not (style and problem == "no-layout") and problem or nil end
    for _, plan in ipairs(result.plans) do
      local fault = (patch.wells and support.wells_fault or support.fault)(asked, plan)
      if fault then return plan.style .. ": " .. fault .. "\n" .. support.draw(plan) end
    end
  end)
end

for i, patch in ipairs(real_patches) do
  -- The big ones take minutes, so each has Auto and two of the other styles, as cases of their own.
  if patch.map and select(2, patch.map:gsub("%a", "")) > 2000 then
    for _, k in ipairs({ i, i + 2 }) do add_real(i, patch, layout.styles[k % (#layout.styles - 1) + 1]) end
    add_real(i, patch, "auto")
  else
    add_real(i, patch)
  end
end

-- With cliffs, water and ore all around, these once had belts that nobody could carry on.
for _, i in ipairs({ 20, 51, 52, 55, 63, 81, 88, 90, 93, 112, 116 }) do
  add("belts can be led out with electric drills, on real patch " .. i, i == 52 or i == 63 or i == 93, function()
    if real_patches[i].wells then return end
    local asked = real_request(real_patches[i])
    asked.drill = support.drills.electric
    return check_all(asked, true)
  end)
end

-- Here a pole once made a tunnel longer that already went under something else.
add("no tunnel gets too long next to a pole, on real patch 47", true, function()
  local asked = real_request(real_patches[47])
  asked.drill, asked.belt, asked.style = support.drills.electric, support.belts.yellow, "auto"
  return check_all(asked, true)
end)

test("drills that stand on a belt take turns to fill its sides", function()
  local ore = support.patch(function(x, y) return math.abs(x) <= 30 and math.abs(y) <= 3 end)
  local asked = request({ resources = ore, drill = support.drills.electric, belt = support.belts.yellow, style = "woven", direction = "east" })
  local plan = layout.plan(asked).best
  local count = { [true] = 0, [false] = 0 }
  for _, entity in ipairs(plan.entities) do
    if entity.kind == "drill" and entity.direction % 8 == 4 then count[entity.mirror or false] = count[entity.mirror or false] + 1 end
  end
  if count[true] == 0 or math.abs(count[true] - count[false]) > plan.stats.belts then
    return count[true] .. " are mirrored, " .. count[false] .. " are not"
  end
  if support.fault(asked, plan) then return support.fault(asked, plan) end
  asked.drill = {}
  for name, value in pairs(support.drills.electric) do asked.drill[name] = value end
  asked.drill.can_mirror = false
  plan = layout.plan(asked).best
  for _, entity in ipairs(plan.entities) do
    if entity.mirror then return "a drill that can't be mirrored is" end
  end
  return support.fault(asked, plan)
end)

-- The first six without what is in the way there.
for n, i in ipairs({ 1, 6, 20, 39, 45, 69, 54, 55, 67, 71, 88 }) do
  add("the most output is not less than the default goal, on real patch " .. i, i == 1 or i == 69 or i == 88, function()
    local asked, output = real_request(real_patches[i]), {}
    asked.drill, asked.belt, asked.style = support.drills.electric, support.belts.yellow, "auto"
    if n <= 6 then asked.blocked = nil end
    for _, goal in ipairs({ "default", "output" }) do
      asked.goal = goal
      output[goal] = layout.plan(asked).best.stats.output
    end
    if output.output < output.default then return output.output .. " against " .. output.default end
  end)
end

test("Auto finds many short rows with pipes, on real patch 81", function()
  local asked = real_request(real_patches[81])
  asked.drill, asked.belt, asked.style = support.drills.electric, support.belts.yellow, "auto"
  local plan = layout.plan(asked).best
  if plan.stats.output < 27 then return "only " .. plan.stats.output end
  return support.fault(asked, plan)
end)

test("the output over time counts drills that run out", function()
  -- Two drills side by side, each with ore of its own. The second one has a tenth of the first.
  local grid = geometry.new_grid(0, 0, 9, 0)
  local field = { grid = grid, amounts = { [1] = 1000, [6] = 100 }, reach_offsets = { 0 } }
  local job = { total_amount = 1100, spec = { side_capacity = 10 } }
  local drills = { { x = 0, y = 0, rate = 1, lane = 1, side = 1 }, { x = 5, y = 0, rate = 1, lane = 1, side = 2 } }
  local output = lasting.output(job, field, drills, { [1] = 1, [6] = 1 }, 1100)
  -- Half is 550: 100 from the second, and 450 from the first, which takes 450 seconds.
  if math.abs(output - 550 / 450) > 1e-9 then return "got " .. output end
  -- On a belt side with room for less, the first drill still gets its share out in the end.
  job.spec.side_capacity, drills[2].side = 1, 1
  output = lasting.output(job, field, drills, { [1] = 1, [6] = 1 }, 1100)
  if math.abs(output - 1) > 1e-9 then return "got " .. output .. " from a full belt" end
end)

test("Auto reaches all ore with few drills, on real patch 119", function()
  for _, direction in ipairs(DIRECTIONS) do
    local asked = real_request(real_patches[119])
    asked.drill, asked.goal, asked.direction = support.drills.electric, "economy", direction
    local auto, sparse
    for _, plan in ipairs(layout.plan(asked).plans) do
      if plan.style == "auto" then auto = plan elseif plan.style == "sparse" then sparse = plan end
    end
    if support.fault(asked, auto) then return direction .. ": " .. support.fault(asked, auto) end
    if auto.stats.missed_ore > 0 then return direction .. ": misses " .. auto.stats.missed_ore end
    if auto.stats.drills > sparse.stats.drills then return direction .. ": " .. auto.stats.drills .. " drills" end
  end
end)

test("Auto reaches a lone tile of ore with few drills, whatever their size", function()
  for _, name in ipairs({ "burner", "electric", "big" }) do
    for _, x in ipairs({ 16, 20, 24 }) do
      local asked = request({
        resources = support.patch(function(a, b) return a >= 1 and a <= 10 and b >= 1 and b <= 10 or a == x and b == 5 end),
        drill = support.drills[name], goal = "economy", direction = "auto",
      })
      local auto, most = nil, 0
      for _, plan in ipairs(layout.plan(asked).plans) do
        if plan.style == "auto" then auto = plan end
        if not plan.is_shut and not plan.is_island then most = math.max(most, plan.stats.covered_tiles) end
      end
      if auto.stats.covered_tiles < most then
        return name .. ", tile at " .. x .. ": reaches " .. auto.stats.covered_tiles .. " tiles, not " .. most
      end
    end
  end
end)

test("Auto leads belts around a wall", function()
  -- A wall on the side where the belts leave, thicker than an underground belt can pass.
  local wall = {}
  for y = -20, 20 do
    for x = 14, 24 do wall[#wall + 1] = { x = x, y = y } end
  end
  for _, drill in ipairs({ "electric", "big" }) do
    local asked = request({ blocked = wall, drill = support.drills[drill], style = "auto" })
    local result = layout.plan(asked)
    if not result then return "no plan" end
    local fault = support.fault(asked, result.best)
    if fault then return drill .. ": " .. fault .. "\n" .. support.draw(result.best) end
    if result.best.stats.coverage < 0.8 then return drill .. ": only reaches " .. result.best.stats.coverage end
  end
end)

test("the check for belts that can't be led out finds them", function()
  local asked = request({ style = "auto" })
  local plan = layout.plan(asked).best
  if support.fault(asked, plan) then return support.fault(asked, plan) end
  -- A ring around everything, too thick to go under, with a free strip inside. Then that is an
  -- island, which is fine as long as the ends are free.
  local ring, inner = {}, {}
  for y = -40, 40 do
    for x = -40, 40 do
      local far = math.max(math.abs(x), math.abs(y))
      if far > 25 then ring[#ring + 1] = { x = x, y = y } end
    end
  end
  asked.blocked = ring
  if support.fault(asked, plan) then return "on an island: " .. support.fault(asked, plan) end
  local at = {}
  for _, entity in ipairs(plan.entities) do
    for y = entity.y - entity.size / 2, entity.y + entity.size / 2 - 1 do
      for x = entity.x - entity.size / 2, entity.x + entity.size / 2 - 1 do at[x .. "," .. y] = true end
    end
  end
  for y = -25, 25 do
    for x = -25, 25 do
      if not at[x .. "," .. y] then inner[#inner + 1] = { x = x, y = y } end
    end
  end
  asked.blocked = inner
  if not support.fault(asked, plan) then return "nothing found, although all around is blocked" end
end)

-- A copy of a job, as saving and loading the game would make it. Stops at what can't be saved.
local function copy_state(value, seen)
  if type(value) ~= "table" then
    assert(type(value) ~= "function", "a function in the job")
    return value
  end
  assert(not getmetatable(value), "a metatable in the job")
  if not seen[value] then
    local copy = {}
    seen[value] = copy
    for key, item in pairs(value) do copy[copy_state(key, seen)] = copy_state(item, seen) end
  end
  return seen[value]
end

for _, i in ipairs({ 9, 13, 14, 29, 40, 58, 66, 104 }) do
  local is_quick = i == 13 or i == 29 or i == 40
  add("the Auto layout is as good as the best of the others on real patch " .. i, is_quick, function()
    for _, goal in ipairs({ "default", "output", "economy" }) do
      local asked = real_request(real_patches[i])
      asked.goal = goal
      local result = layout.plan(asked)
      local auto, best
      for _, plan in ipairs(result.plans) do
        if plan.style == "auto" then auto = plan else best = math.max(best or plan.score, plan.score) end
      end
      if not auto then return "no plan for Auto with the goal " .. goal end
      if goal == "economy" then
        -- There a tile of missed ore is worse than one more drill.
        local function cost(plan) return plan.stats.drills + 1.5 * (plan.stats.ore_tiles - plan.stats.covered_tiles) end
        for _, plan in ipairs(result.plans) do
          if cost(auto) > 1.05 * cost(plan) + 1 then return plan.style .. " needs " .. cost(plan) .. ", Auto " .. cost(auto) end
        end
      -- Belts that can leave the patch are worth a bit more than the score says.
      elseif auto.score < best - 0.05 * math.abs(best) - 1e-9 then return goal .. ": " .. auto.score .. " against " .. best end
    end
  end)
  add("a save while the Auto layout is planned changes nothing, on real patch " .. i, is_quick, function()
    local asked = real_request(real_patches[i])
    asked.style, asked.goal = "auto", i % 2 == 0 and "economy" or "default"
    local job, steps = layout.start(asked), 0
    while not layout.step(job, 1) do
      steps = steps + 1
      if steps % 499 == 0 then job = copy_state(job, {}) end
    end
    if support.draw(layout.result(job).best) ~= support.draw(layout.plan(asked).best) then return "plans differ" end
  end)
end

-- In these, belts have to end sooner or need room.
for _, i in ipairs({ 88, 93 }) do
  add("a save while belts are made shorter changes nothing, on real patch " .. i, i == 88, function()
    local asked, steps = real_request(real_patches[i]), 0
    asked.style = "tight"
    local job = layout.start(asked)
    while not layout.step(job, 1) do
      steps = steps + 1
      if job.ending and steps % 7 == 0 then job = copy_state(job, {}) end
    end
    if support.draw(layout.result(job).best) ~= support.draw(layout.plan(asked).best) then return "plans differ" end
  end)
end

-- What is around these patches makes one direction much better than the others.
for _, i in ipairs({ 7, 12, 15, 22, 28, 34, 35, 50, 53, 56, 62, 69 }) do
  add("automatic direction is as good as the best one on real patch " .. i, i == 22 or i == 62, function()
    local asked, scores = real_request(real_patches[i]), {}
    asked.goal = "output"
    for _, direction in ipairs({ "auto", "north", "east", "south", "west" }) do
      asked.direction = direction
      local result = layout.plan(asked)
      scores[direction] = result and result.best.score or -math.huge
    end
    for direction, score in pairs(scores) do
      if score > scores.auto * 1.05 then return direction .. " scored " .. score .. " against " .. scores.auto end
    end
  end)
end

add("a belt never runs into a pole at the end of a row, on real patch 14", true, function()
  local asked = real_request(real_patches[14])
  asked.goal, asked.direction, asked.style = "output", "north", "tight"
  local result = layout.plan(asked)
  return result and support.fault(asked, result.best)
end)

test("drills that reach no uranium pass no acid on", function()
  -- Uranium on both sides of copper, too wide for the drills on the uranium to touch.
  local ore = support.patch(function(x, y) return math.abs(x) <= 18 and math.abs(y) <= 8 end)
  for _, tile in ipairs(ore) do tile.name = math.abs(tile.x) > 9 and "uranium-ore" or "copper-ore" end
  local asked = request({
    resources = ore, drill = support.drills.big, target = "uranium-ore", allow_mixed = true,
    pipe = support.pipe, fluid_ores = { ["uranium-ore"] = true },
  })
  local result = layout.plan(asked)
  if not result then return "no plan" end
  for _, plan in ipairs(result.plans) do
    local fault = support.fault(asked, plan)
    if fault then return plan.style .. ": " .. fault end
    if plan.stats.pipes == 0 then return plan.style .. " has no pipes" end
  end
end)

-- With several poles to choose from, all plans have to be sound for the pole that they say, and the
-- best one of each style can't be worse than with one of the likely poles alone.
local ALL_POLES = { support.poles.small, support.poles.medium, support.poles.big, support.poles.substation }

local function without_choice(asked, pole)
  local copy = {}
  for key, value in pairs(asked) do copy[key] = value end
  copy.poles, copy.pole = nil, pole
  return copy
end

local function pole_called(name)
  for _, pole in ipairs(ALL_POLES) do if pole.name == name then return pole end end
end

local function choice_request(changes)
  local asked = request(changes)
  asked.pole, asked.poles = nil, ALL_POLES
  return asked
end

test_seeds("the automatic pole gives the best plan of the poles it tries", 24, 6, function(seed)
  local random = support.noise(seed * 31)
  local function pick(list) return list[math.floor(random() * #list) + 1] end
  local asked = choice_request({
    resources = patches[pick({ "crescent", "holes", "islands", "ragged", "round", "strip", "tiny" })],
    drill = support.drills[pick({ "electric", "big" })], belt = support.belts[pick(sorted_keys(support.belts))],
    direction = pick(DIRECTIONS), goal = pick({ "default", "output", "economy" }),
    pipe = random() < 0.3 and support.pipe or nil, blocked = support.scattered_obstacles(seed * 5, pick({ 0, 0.03, 0.06 })),
  })
  local job, problem = planning.start(asked)
  if not job then return problem end
  while not planning.step(job, 1e6) do end
  local result = planning.result(job)
  local others = {}
  for i, pole in ipairs({ support.poles.medium, support.poles.substation }) do
    others[i] = layout.start(without_choice(asked, pole))
    while not layout.step(others[i], 1e6) do end
    others[i] = { job = others[i], result = layout.result(others[i]) }
  end
  if not result then
    return (others[1].result or others[2].result) and "a pole alone has a plan, but the choice has none" or nil
  end
  local found = {}
  for _, plan in ipairs(result.plans) do
    local pole = pole_called(plan.pole)
    if not pole then return "the plan doesn't say which pole it has" end
    local fault = support.fault(without_choice(asked, pole), plan)
    if fault then return plan.style .. " with " .. plan.pole .. ": " .. fault .. "\n" .. support.draw(plan) end
    for _, entity in ipairs(plan.entities) do
      if entity.kind == "pole" and entity.name ~= plan.pole then return "the plan has other poles than it says" end
    end
    found[plan.style] = plan
  end
  for _, other in ipairs(others) do
    for _, plan in ipairs(other.result and other.result.plans or {}) do
      local own = found[plan.style]
      if not own then return plan.style .. " is missing" end
      if own.pole ~= plan.pole and layout.is_better(other.job, plan, others[own.pole == support.poles.medium.name and 1 or 2].job, own) then
        -- With the same value, the first pole stays.
        return plan.style .. " is better with " .. plan.pole .. " than with " .. own.pole
      end
    end
  end
end)

test("the automatic pole gives the same plan in steps, also after changing the layout", function()
  local asked = choice_request({ resources = patches.ragged, blocked = support.scattered_obstacles(3, 0.05) })
  local expected, job = planning.plan(asked), planning.start(asked)
  planning.prefer(job, "auto")
  local shown, last, count = nil, 0, 0
  while not planning.step(job, 500) do
    count = count + 1
    if count % 40 == 0 then
      local bad = find_unsaved(job)
      if bad then return bad end
    end
    shown = shown or planning.partial(job, "auto")
    if not shown then
      local now = planning.progress(job, "auto")
      if now < last or now > 1 then return "progress went from " .. last .. " to " .. now end
      last = now
    elseif count % 10 == 0 then
      planning.prefer(job, layout.styles[count / 10 % #layout.styles + 1])
    end
  end
  if not shown then return "the chosen layout is not shown before the others are done" end
  local result = planning.result(job)
  if #result.plans ~= #expected.plans then return "a layout is missing" end
  for i, plan in ipairs(result.plans) do
    if plan.pole ~= expected.plans[i].pole or support.draw(plan) ~= support.draw(expected.plans[i]) then return plan.style .. " differs" end
  end
end)

local function names_of(poles)
  local names = {}
  for i, pole in ipairs(poles) do names[i] = pole.name end
  return table.concat(names, " ")
end

test("only poles with a chance get a plan", function()
  local ore, field = names_of(planning.poles_for_ore(ALL_POLES, 3)), names_of(planning.poles_for_wells(ALL_POLES))
  if ore ~= "medium-electric-pole substation" then return "for ore: " .. ore end
  if field ~= "medium-electric-pole big-electric-pole substation" then return "for wells: " .. field end
  local balanced = { name = "balanced", size = 1, supply = 3, wire = 12 }
  field = names_of(planning.poles_for_wells({ support.poles.small, balanced, support.poles.medium, { name = "huge", size = 3, supply = 20, wire = 40 } }))
  if field ~= "balanced medium-electric-pole huge" then return "for wells, with other mods: " .. field end
  -- One with a large area is no use if its wires are short.
  local short = { name = "short", size = 1, supply = 8, wire = 3 }
  ore = names_of(planning.poles_for_ore({ short, support.poles.small }, 3))
  if ore ~= support.poles.small.name then return "with short wires: " .. ore end
  if names_of(planning.poles_for_ore({ support.poles.big }, 3)) ~= support.poles.big.name then return "a big pole alone is left out" end
end)

test("a layout only fails for the automatic pole if no pole suits it", function()
  if next(planning.misfits(choice_request())) then return "tight or woven doesn't fit" end
  local asked = choice_request()
  asked.poles = { support.poles.big, support.poles.substation }
  if planning.misfits(asked).tight ~= "needs-small-pole" then return "tight fits big poles" end
  asked.poles = {}
  if select(2, planning.start(asked)) ~= "bad-pole" then return "no poles at all give no error" end
end)

for seed = 1, 12 do
  add("the automatic pole powers a field of wells, seed " .. seed, seed <= 4, function()
    local changes = seed % 3 == 0 and { blocked = support.scattered_obstacles(seed, 0.04) } or {}
    if seed % 2 == 0 then changes.beacon, changes.beacons_each = support.beacon, seed % 4 == 0 and 2 or nil end
    local asked = field_request(seed * 17, 2 + seed, changes)
    asked.pole, asked.poles = nil, ALL_POLES
    local job = assert(planning.start(asked))
    local last = 0
    repeat
      local bad = seed <= 2 and find_unsaved(job)
      if bad then return bad end
      local now = planning.progress(job)
      if now < last - 1e-9 or now > 1 then return "progress went from " .. last .. " to " .. now end
      last = now
    until planning.step(job, 20000)
    local result, problem = planning.result(job)
    if not result then return problem end
    local plan = result.best
    local fault = support.wells_fault(without_choice(asked, pole_called(plan.pole)), plan)
    if fault then return plan.pole .. ": " .. fault .. "\n" .. support.draw(plan) end
    for _, pole in ipairs(ALL_POLES) do
      local other = wells.plan(without_choice(asked, pole))
      if other and pole.name ~= "small-electric-pole" and other.best.stats.drills > plan.stats.drills then
        return pole.name .. " powers more wells than " .. plan.pole
      end
    end
    -- What is known about the pipes also counts for the next choice.
    local again = planning.start(asked, result.routed)
    if not again.current.stage and result.routed.pole == nil then return "the pipes are planned again" end
  end)
end

test("changing between a pole and the automatic pole keeps the pipes", function()
  local asked = field_request(5, 12)
  local choice = field_request(5, 12)
  choice.pole, choice.poles = nil, ALL_POLES
  local expected = support.draw(planning.plan(choice).best)
  local single = planning.start(asked)
  for _ = 1, 20 do planning.step(single, 1) end
  local job = planning.start(choice, nil, single)
  if not job.current.stage and not job.current.work then return "the pipes start again for the automatic pole" end
  for _ = 1, 20 do planning.step(job, 1) end
  local back = planning.start(asked, nil, job)
  if not back.stage and not back.work then return "the pipes start again for the single pole" end
  while not planning.step(back, 1e6) do end
  if support.draw(planning.result(back).best) ~= support.draw(wells.plan(asked).best) then return "the plan is different" end
  job = planning.start(choice, planning.result(back).routed)
  while not planning.step(job, 1e6) do end
  if support.draw(planning.result(job).best) ~= expected then return "the automatic plan is different" end
end)

-- These know the right answer from planning with each pole alone, and don't use the planner's own
-- way to compare. choose: plans a real patch with the automatic pole.
local function choose(number, changes)
  local patch = real_patches[number]
  local ore, blocked = real_patches.read(patch)
  local asked = choice_request({ resources = ore, blocked = blocked, target = patch.target, style = "auto" })
  for key, value in pairs(changes or {}) do asked[key] = value end
  return planning.plan(asked).best
end

test("the automatic pole takes substations where they reach more ore, on real patch 110", function()
  -- Alone, medium poles reach 79% of the ore and substations 84%.
  local plan = choose(110)
  if plan.pole ~= "substation" or plan.stats.coverage < 0.82 then return plan.pole .. " reaches " .. plan.stats.coverage end
end)

test("the automatic pole takes the smaller pole if all else is the same, on real patch 52", function()
  local plan = choose(52, { drill = support.drills.big, goal = "economy" })
  if plan.pole ~= "medium-electric-pole" then return "it takes " .. plan.pole end
end)

test("the automatic pole takes long wires to get across water, on real patch 116", function()
  -- Alone, the other poles only reach the ore on one side, which is 52%.
  local plan = choose(116, { direction = "auto" })
  if plan.pole ~= "big-electric-pole" or plan.stats.coverage < 0.8 then return plan.pole .. " reaches " .. plan.stats.coverage end
end)

test("long wires are only tried if the ore is split", function()
  local function tries(blocked)
    return #planning.start(choice_request({ resources = patches.islands, blocked = blocked })).jobs
  end
  local river, half = {}, {}
  for y = -60, 60 do
    for x = -7, 7 do
      river[#river + 1] = { x = x, y = y }
      if y > 0 then half[#half + 1] = { x = x, y = y } end
    end
  end
  if tries(nil) ~= 2 or tries(half) ~= 2 then return "tried without need" end
  if tries(river) ~= 3 then return "not tried across a river" end
end)

test("the check for long wires compares only tiles that are close", function()
  -- Too far apart for the short wires, so there is no short gap to stop at.
  local ore, wall = {}, {}
  for x = 1, 2000 do
    for _, y in ipairs({ 0, 18 }) do ore[#ore + 1] = { x = x, y = y, name = "iron-ore", amount = 50 } end
  end
  for x = -15, 2015 do
    for y = 3, 15 do wall[#wall + 1] = { x = x, y = y } end
  end
  local asked, count = choice_request({ resources = ore, blocked = wall }), 0
  debug.sethook(function() count = count + 1 end, "", 1000)
  local job = planning.start(asked)
  debug.sethook()
  if #job.jobs ~= 3 then return "it doesn't try long wires" end
  if count > 25000 then return "it takes " .. count .. " thousand instructions" end
end)

test("the check for long wires stops at the first short gap", function()
  -- A wall between two long rows of ore. Comparing all of their tiles would take millions of steps.
  local ore, wall = {}, {}
  for x = 1, 2000 do
    for _, y in ipairs({ 0, 8 }) do ore[#ore + 1] = { x = x, y = y, name = "iron-ore", amount = 50 } end
  end
  for x = -15, 2015 do wall[#wall + 1] = { x = x, y = 4 } end
  local asked, count = choice_request({ resources = ore, blocked = wall }), 0
  debug.sethook(function() count = count + 1 end, "", 1000)
  local job = planning.start(asked)
  debug.sethook()
  if #job.jobs ~= 2 then return "it tries long wires" end
  if count > 15000 then return "it takes " .. count .. " thousand instructions" end
end)

test("every layout works or says no with drills of one tile", function()
  local ore = support.patch(function(x, y) return support.disc(x, y, 8) end)
  for _, radius in ipairs({ 0.49, 1.49, 2.49 }) do
    for _, pole in ipairs({ support.poles.small, support.poles.substation }) do
      for _, style in ipairs(layout.styles) do
        local asked = {
          resources = ore, belt = support.belts.yellow, pole = pole, direction = "east", style = style,
          drill = { name = "tiny", size = 1, radius = radius, speed = 0.5, electric = true, output_x = 0 },
        }
        local result, problem = layout.plan(asked)
        local fault = result and support.fault(asked, result.best) or not result and problem ~= "no-layout" and problem
        if fault then return style .. ": " .. fault end
      end
    end
  end
end)

test("pipes are drawn joined to every port of a pumpjack that they touch", function()
  local step = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }
  local function port(x, y, direction)
    return { direction = direction, positions = { { x, y }, { -y, x }, { -x, -y }, { y, -x } } }
  end
  local jack = {}
  for key, value in pairs(support.jack) do jack[key] = value end
  jack.fluid_ports = { port(0, -1, 0), port(1, -1, 0) }
  local random, joined = 0, 0
  local function pick(limit)
    random = (random * 16807) % 2147483647
    return random % limit
  end
  for field = 1, 2 do
    random = field
    local found, at = {}, {}
    for i = 1, 8 do found[i] = { x = i % 3 * 7 + pick(3) + 0.5, y = math.floor(i / 3) * 7 + pick(3) + 0.5, rate = 10 } end
    local result = wells.plan({ wells = found, jack = jack, pipe = support.pipe, pole = support.poles.medium })
    for _, entity in ipairs(result and result.best.entities or {}) do
      if entity.kind == "pipe" then at[math.floor(entity.x) .. "," .. math.floor(entity.y)] = entity end
    end
    for _, entity in ipairs(result and result.best.entities or {}) do
      for _, own in ipairs(entity.kind == "drill" and support.machine_ports(entity, jack.fluid_ports) or {}) do
        local pipe = at[own.x + step[own.direction][1] .. "," .. own.y + step[own.direction][2]]
        if pipe then
          joined = joined + 1
          if math.floor(pipe.sides / 2 ^ ((own.direction + 8) % 16 / 4)) % 2 == 0 then return "a port is not joined in field " .. field end
        end
      end
    end
  end
  if joined == 0 then return "no pipes at all" end
end)

test("the automatic pole for wells: few small ones, or substations with beacons", function()
  -- With beacons all around, substations leave more room for them than many small poles.
  local wells_close = { { x = 0.5, y = 0.5, rate = 10 }, { x = 6.5, y = 0.5, rate = 10 } }
  local asked = { wells = wells_close, jack = support.jack, pipe = support.pipe, poles = ALL_POLES }
  local pole = planning.plan(asked).best.pole
  if pole ~= "medium-electric-pole" then return "for two wells it takes " .. pole end
  local far = { { x = 0.5, y = 0.5, rate = 10 }, { x = 60.5, y = 0.5, rate = 10 } }
  asked.wells = far
  local plan = planning.plan(asked).best
  if plan.pole ~= "medium-electric-pole" and plan.pole ~= "big-electric-pole" then return "for far wells it takes " .. plan.pole end
  local field_plan = { wells = real_patches[84].wells, blocked = select(2, real_patches.read(real_patches[84])),
    jack = support.jack, pipe = support.pipe, poles = ALL_POLES, beacon = support.beacon }
  pole = planning.plan(field_plan).best.pole
  if pole ~= "substation" then return "with beacons it takes " .. pole end
end)

test("the automatic pole plans the pipes only once after the wells change", function()
  local asked = field_request(5, 12)
  asked.pole, asked.poles = nil, ALL_POLES
  local few = field_request(5, 12)
  few.pole, few.poles = nil, ALL_POLES
  few.wells = { table.unpack(asked.wells, 1, 10) }
  local function plan(changed, routed)
    local job, count = planning.start(changed, routed), 0
    repeat count = count + 1 until planning.step(job, 8000)
    return planning.result(job), count
  end
  local before = plan(few)
  local fresh, first = plan(asked)
  local after, second = plan(asked, before.routed)
  local _, third = plan(asked, after.routed)
  if second > first * 1.1 then return second .. " steps after a change, not " .. first end
  if third > first / 4 then return "the new pipes are not kept: " .. third .. " steps of " .. first end
  if support.draw(after.best) ~= support.draw(fresh.best) then return "the plan is different" end
end)

for _, number in ipairs({ 1, 13, 22, 29, 46, 51, 61, 63, 88, 90, 101, 112, 116 }) do
  add("no pole that is left out does much better, real patch " .. number, false, function()
    local patch = real_patches[number]
    local ore, blocked = real_patches.read(patch)
    local asked = choice_request({
      resources = ore, blocked = blocked, target = patch.target, allow_mixed = patch.is_mixed, direction = "auto", style = "auto",
      pipe = patch.target == "uranium-ore" and support.pipe or nil,
    })
    local own = planning.plan(asked)
    for _, pole in ipairs(ALL_POLES) do
      local other = layout.plan(without_choice(asked, pole))
      if other and (not own or other.best.score > own.best.score + 0.05 * math.abs(own.best.score) and not other.best.is_island) then
        return pole.name .. " scores " .. other.best.score .. ", " .. own.best.pole .. " only " .. own.best.score
      end
    end
  end)
end

return cases
