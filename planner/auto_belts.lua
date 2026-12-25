-- The belts of the Auto layout: turns the rows from planner/auto_rows.lua into pieces of belt.
--
-- Rows can join right after the last drill, and small poles stand in the rows, with the belts
-- under them. Everything here is in the frame where belts flow east.

local geometry = require("planner.geometry")

local auto_belts = {}

local NORTH, EAST, SOUTH = 0, 4, 8
local min, max, huge = math.min, math.max, math.huge

-- Calls run(key) for each tile of a square.
local function each_tile(grid, x, y, size, run)
  for j = y, y + size - 1 do
    for i = x, x + size - 1 do run(geometry.key(grid, i, j)) end
  end
end

local function copy_of(belt)
  local copy = {}
  for name, value in pairs(belt) do copy[name] = value end
  return copy
end

-- The tiles that poles stand on, as a set of geometry.key.
function auto_belts.tiles_of_poles(search, placed)
  local tiles = {}
  for _, pole in ipairs(placed) do
    each_tile(search.grid, pole.x, pole.y, search.job.pole.size, function(key) tiles[key] = true end)
  end
  return tiles
end

-- All pieces of the belts. They run under what is closed and under the poles. Returns nil if
-- that can't be.
local function lay(search, plan, pole_tiles)
  local grid, field, pieces, inline = search.grid, search.field, {}, {}
  for i, turn in ipairs(plan.turns) do pieces[i] = turn end
  for _, drill in ipairs(plan.drills) do
    if drill.inline then
      for x = drill.x, drill.x + search.size - 1 do inline[geometry.key(grid, x, drill.row)] = true end
    end
  end
  for _, belt in ipairs(plan.belts) do
    local base, x = geometry.key(grid, 0, belt.y), belt.first
    local function is_covered(column)
      local key = base + column
      return field.blocked[key] or field.existing.no_belts[key] or inline[key] or search.pole_tiles[key] or pole_tiles[key]
    end
    if is_covered(x) then return nil end
    while x <= belt.last do
      if x < belt.last and is_covered(x + 1) then
        local stop = x + 1
        while is_covered(stop + 1) or is_covered(stop + 2) do stop = stop + 1 end
        if stop - x > search.longest or stop + 1 > belt.last then return nil end
        pieces[#pieces + 1] = { x = x, y = belt.y, kind = "tunnel-in" }
        pieces[#pieces + 1] = { x = stop + 1, y = belt.y, kind = "tunnel-out" }
        x = stop + 2
      else
        pieces[#pieces + 1] = { x = x, y = belt.y, kind = "belt" }
        x = x + 1
      end
    end
  end
  return pieces
end

-- The tiles that drills and belts take up.
function auto_belts.find_taken(search, drills, pieces)
  local taken, grid = {}, search.grid
  for _, drill in ipairs(drills) do
    each_tile(grid, drill.x, drill.y, search.size, function(key) taken[key] = true end)
  end
  for _, piece in ipairs(pieces) do
    taken[geometry.key(grid, piece.x, piece.y)] = true
  end
  return taken
end

-- The belts that leave at `finish`, from top to bottom, with what runs on each of their lanes.
local function list_exits(search, plan, belts, finish)
  local load, row_of, list = {}, {}, {}
  for _, belt in ipairs(belts) do load[belt.id], row_of[belt.id] = { 0, 0 }, belt.y end
  for _, drill in ipairs(plan.drills) do
    load[drill.lane][drill.side] = load[drill.lane][drill.side] + drill.rate
  end
  for i, belt in ipairs(belts) do
    if plan.belts[i].last == search.finish then
      local lanes = load[belt.id]
      if belt.joined then
        lanes = { 0, 0 }
        for _, from in ipairs(belt.joined) do
          local own = load[from.id]
          if #belt.joined == 1 then
            lanes = { own[1], own[2] }
          else
            lanes[row_of[from.id] < belt.y and 1 or 2] = own[1] + own[2]
          end
        end
      end
      list[#list + 1] = { belt = belt, y = belt.y, min(lanes[1], search.capacity), min(lanes[2], search.capacity) }
    end
  end
  table.sort(list, function(a, b) return a.y < b.y end)
  return list
end

-- The cheapest way to join the exits `list` in one column of turns. Returns the cost, and for
-- each exit j the first exit of its group and the one that the group joins.
local function group_exits(search, list, column, is_open)
  local grid, values, capacity = search.grid, search.values, search.capacity
  local costs, back = { [0] = 0 }, {}
  for j = 1, #list do
    costs[j] = huge
    for i = j, 1, -1 do
      if i < j then
        local is_clear = true
        for y = list[i].y, list[i + 1].y do is_clear = is_clear and is_open(geometry.key(grid, column, y)) end
        if not is_clear then break end
      end
      for host = i, j do
        -- What comes in from the side only fills the lane on its side.
        local above, below = list[host][1], list[host][2]
        for k = i, j do
          if k < host then above = above + list[k][1] + list[k][2] end
          if k > host then below = below + list[k][1] + list[k][2] end
        end
        local lost = max(0, above - capacity) + max(0, below - capacity)
        if lost <= 1e-9 or not search.job.limit_to_belt then
          local cost = costs[i - 1] + values.join + lost / search.rate * values.output
            + (j - i) * values.bend + (list[j].y - list[i].y - (j - i)) * values.tile
          if cost < costs[j] - 1e-9 then costs[j], back[j] = cost, { i, host } end
        end
      end
    end
  end
  return costs[#list], back
end

-- Leads belts that are not full into a neighbour right after the last drill, where that is
-- worth it. A belt that comes in from the side fills the lane on its side, so this needs no
-- splitters. Changes `belts` and `turns`, and returns the column where the belts now end.
local function join_exits(search, plan, belts, turns, finish)
  local grid, field, closed, values = search.grid, search.field, search.closed, search.values
  local list, bodies = list_exits(search, plan, belts, finish), {}
  for _, drill in ipairs(plan.drills) do
    each_tile(grid, drill.x, drill.y, search.size, function(key) bodies[key] = true end)
  end
  local function is_open(key) return not closed[key] and not bodies[key] and not field.existing.no_belts[key] end
  local best, column, back = #list * values.join, nil, nil
  for x = finish + 1, min(finish + search.size + 1, grid.x1 - 1) do
    local is_clear = true
    for _, exit in ipairs(list) do
      local key = geometry.key(grid, x, exit.y)
      is_clear = is_clear and is_open(key) and not closed[key + 1]
    end
    if not is_clear then break end
    local cost, groups = group_exits(search, list, x, is_open)
    cost = cost + (x - finish) * #list * values.tile
    if cost < best - 1e-9 then best, column, back = cost, x, groups end
  end
  if not column then return finish end
  for _, exit in ipairs(list) do exit.belt.last = column end
  local j = #list
  while j > 0 do
    local first, host = back[j][1], back[j][2]
    for k = first, j do
      if k ~= host then list[k].belt.last = column - 1 end
    end
    for y = list[first].y, list[host].y - 1 do
      turns[#turns + 1] = { x = column, y = y, kind = "belt", direction = SOUTH }
    end
    for y = list[j].y, list[host].y + 1, -1 do
      turns[#turns + 1] = { x = column, y = y, kind = "belt", direction = NORTH }
    end
    j = first - 1
  end
  return column
end

-- Where all belts can end: the first column after the last drop where they are clear. The leads
-- need the room behind it to get to the other belts.
local function find_finish(search, plan, line_of)
  local last = -huge
  for _, belt in ipairs(plan.belts) do
    if belt.is_lead then return search.finish end
  end
  for _, belt in ipairs(plan.belts) do last = max(last, belt.last_drop, belt.least_last or -huge) end
  for x = last, search.finish do
    local is_clear = true
    for _, belt in ipairs(plan.belts) do
      if belt.last == search.finish then
        local key = geometry.key(search.grid, x, belt.y)
        if search.closed[key] or search.closed[key + 1] or line_of(search, belt.y).under[x] then is_clear = false end
      end
    end
    if is_clear then return x end
  end
  return search.finish
end

local function is_small(pole) return pole.size == 1 end

-- Where small poles may stand in the rows, see poles.start. Also marks what they must keep
-- clear of in `taken`.
local function list_rows(search, plan, laid, finish, taken)
  local grid, field, rows = search.grid, search.field, {}
  for _, belt in ipairs(laid.belts) do
    local row = rows[belt.y]
    if row then
      -- Two belts on one line. Nothing may stand between them.
      for x = min(row.last, belt.last), max(row.first, belt.first) do row.closed[x] = true end
    else
      row = { first = belt.first, last = belt.last, covered = {}, closed = {}, drops = {}, longest = search.longest }
      rows[belt.y] = row
    end
    row.first, row.last = min(row.first, belt.first), max(row.last, belt.last)
    if belt.joined then
      row.closed[belt.first] = true
      for _, from in ipairs(belt.joined) do row.closed[from.x] = true end
    end
    if belt.last ~= finish then row.closed[belt.last + 1] = true end
    for x = belt.first, belt.last do
      local key = geometry.key(grid, x, belt.y)
      if field.blocked[key] or field.existing.no_belts[key] then row.covered[x] = true end
      if field.existing.belt_lines.level[key] then row.closed[x] = true end
    end
  end
  for _, drill in ipairs(plan.drills) do
    local row = rows[drill.row]
    row.drops[drill.out] = true
    taken[geometry.key(grid, drill.out, drill.row)] = true
    if drill.inline then
      for x = drill.x, drill.x + search.size - 1 do row.covered[x] = true end
    end
  end
  for _, turn in ipairs(laid.turns) do
    taken[geometry.key(grid, turn.x, turn.y)] = true
    -- What a turn leads onto has to stay an open belt, because nothing can join the end of a tunnel.
    local row = rows[turn.y + (turn.direction == SOUTH and 1 or -1)]
    if row then row.closed[turn.x] = true end
  end
  return rows
end

-- Lays the belts of a plan from rows.build. Returns { drills, belts, turns, pieces, taken, rows },
-- or nil if they can't be laid. `taken` and `rows` say where poles may stand.
function auto_belts.lay_rows(search, plan, line_of)
  if #plan.drills == 0 then return nil end
  local finish = find_finish(search, plan, line_of)
  local laid = { drills = plan.drills, belts = {}, turns = {} }
  for i, turn in ipairs(plan.turns) do laid.turns[i] = turn end
  for i, belt in ipairs(plan.belts) do
    local copy = copy_of(belt)
    if belt.last == search.finish then
      copy.last = finish
    elseif not belt.is_joining then
      copy.last = belt.last_drop
    end
    laid.belts[i] = copy
  end
  finish = join_exits(search, plan, laid.belts, laid.turns, finish)
  laid.pieces = lay(search, laid, {})
  if not laid.pieces then return nil end
  if search.job.pole and is_small(search.job.pole) and search.longest >= 1 then
    laid.taken = auto_belts.find_taken(search, plan.drills, {})
    laid.rows = list_rows(search, plan, laid, finish, laid.taken)
  else
    laid.taken = auto_belts.find_taken(search, plan.drills, laid.pieces)
  end
  return laid
end

-- The pieces again, now under the poles. Returns nil if that can't be.
function auto_belts.lay_under(search, laid, placed)
  return lay(search, laid, auto_belts.tiles_of_poles(search, placed))
end

-- The same for ore that needs a fluid, without `taken` and `rows`: belts end after their last drill.
function auto_belts.lay_piped(search, plan, line_of)
  local last, laid = -huge, { drills = plan.drills, turns = plan.turns, belts = {} }
  for _, belt in ipairs(plan.belts) do last = max(last, belt.last_drop) end
  for i, belt in ipairs(plan.belts) do
    local copy = copy_of(belt)
    if belt.last == search.finish then
      local under = line_of(search, belt.y).under
      copy.last = min(belt.last, last)
      while copy.last > belt.last_drop and (under[copy.last] or under[copy.last + 1]) do copy.last = copy.last - 1 end
    else
      copy.last = belt.last_drop
    end
    laid.belts[i] = copy
  end
  laid.pieces = lay(search, laid, {})
  return laid.pieces and laid
end

-- Takes out the drills without power, by their number, and the belts that nothing drops on
-- any more. Returns false if a belt that others count on would be lost.
function auto_belts.remove(search, plan, lost)
  local kept, first, last, belts = {}, {}, {}, {}
  for i, drill in ipairs(plan.drills) do
    if not lost[i] then
      kept[#kept + 1] = drill
      first[drill.lane] = min(first[drill.lane] or huge, drill.out)
      last[drill.lane] = max(last[drill.lane] or -huge, drill.out)
    end
  end
  if #kept == 0 then return false end
  for _, belt in ipairs(plan.belts) do
    if belt.joined then
      belts[#belts + 1] = belt
    elseif first[belt.id] then
      belt.first, belt.last_drop = first[belt.id], last[belt.id]
      belts[#belts + 1] = belt
    elseif belt.is_joining then
      return false
    end
  end
  plan.drills, plan.belts = kept, belts
  return true
end

-- Takes out the last drills of a belt, so that it ends sooner. Returns false if none are left.
function auto_belts.shorten(plan, belt)
  local kept, last = {}, -huge
  for _, drill in ipairs(plan.drills) do
    if drill.lane ~= belt.id or drill.out ~= belt.last_drop then
      kept[#kept + 1] = drill
      if drill.lane == belt.id then last = max(last, drill.out) end
    end
  end
  plan.drills, belt.last_drop, belt.last = kept, last, last
  if last > -huge then return #kept > 0 end
  local belts = {}
  for _, other in ipairs(plan.belts) do
    if other ~= belt then belts[#belts + 1] = other end
  end
  plan.belts = belts
  return #kept > 0
end

-- The belts without a way out, for the `leads` of pockets.start.
function auto_belts.leads_of(plan)
  local leads = {}
  for _, belt in ipairs(plan.belts) do
    if belt.is_lead then leads[#leads + 1] = { y = belt.y, id = belt.id } end
  end
  return leads
end

-- Where small poles may stand in finished pieces of belt, see poles.start. Also returns the
-- pieces that flow east, by key.
function auto_belts.rows_of(search, drills, pieces)
  local grid, field, spec, size = search.grid, search.field, search.spec, search.size
  local rows, level, entered = {}, {}, {}
  for _, piece in ipairs(pieces) do
    local key, direction = geometry.key(grid, piece.x, piece.y), piece.direction or EAST
    if direction == EAST then
      level[key] = piece
      local row = rows[piece.y]
      if not row then
        row = { first = piece.x, last = piece.x, covered = {}, closed = {}, drops = {}, longest = search.longest }
        rows[piece.y] = row
      end
      row.first, row.last = min(row.first, piece.x), max(row.last, piece.x)
      if piece.from then row.closed[piece.x] = true end
    else
      entered[direction == SOUTH and key + grid.width or direction == NORTH and key - grid.width or key - 1] = true
    end
  end
  for y, row in pairs(rows) do
    local is_under = false
    for x = row.first, row.last do
      local key = geometry.key(grid, x, y)
      local piece = level[key]
      if piece then is_under = piece.kind == "tunnel-in" end
      -- A tunnel can already pass more than what is blocked: drills and other belts.
      if field.blocked[key] or field.existing.no_belts[key] or not piece and is_under then row.covered[x] = true end
      if field.existing.belt_lines.level[key] or entered[key] or not piece and not is_under then row.closed[x] = true end
    end
  end
  for _, drill in ipairs(drills) do
    local half = math.floor(size / 2)
    local x, y = drill.x - 1, drill.y + half
    if drill.facing == SOUTH then
      x, y = drill.x + spec.out_south, drill.y + size
    elseif drill.facing == NORTH then
      x, y = drill.x + spec.out_north, drill.y - 1
    elseif drill.facing == EAST then
      x = drill.x + size
    end
    if rows[y] then rows[y].drops[x] = true end
  end
  return rows, level
end

-- Leads finished pieces of belt under the poles that stand in them.
function auto_belts.pass_under(search, pieces, rows, level, placed)
  local grid, gone, changed = search.grid, {}, {}
  for _, pole in ipairs(placed) do
    local key, row = geometry.key(grid, pole.x, pole.y), rows[pole.y]
    if level[key] or row and pole.x > row.first and pole.x < row.last and not row.closed[pole.x] then
      local covered, first, last = row.covered, pole.x, pole.x
      covered[pole.x] = true
      while covered[first - 1] or covered[first - 2] do first = first - 1 end
      while covered[last + 1] or covered[last + 2] do last = last + 1 end
      local base = geometry.key(grid, 0, pole.y)
      for x = first, last do gone[base + x] = true end
      changed[base + first - 1], changed[base + last + 1] = "tunnel-in", "tunnel-out"
    end
  end
  local list = {}
  for _, piece in ipairs(pieces) do
    local key = geometry.key(grid, piece.x, piece.y)
    local is_level = level[key] == piece
    if not (is_level and gone[key]) then
      list[#list + 1] = {
        x = piece.x, y = piece.y, direction = piece.direction, from = piece.from,
        kind = is_level and changed[key] or piece.kind,
      }
    end
  end
  return list
end

return auto_belts
