-- Routes one straight belt past its drills, tunnelling under obstacles. Drills can drop onto
-- the ends of a tunnel, but not onto what is covered.

local belts = {}

-- Blocked stretches of the row between first and last. Stretches one tile apart
-- are merged: that tile can't be both the end of one tunnel and the start of the next.
local function blocked_runs(is_blocked, first, last)
  local runs = {}
  for x = first, last do
    if is_blocked(x) then
      local previous = runs[#runs]
      if previous and x - previous.last <= 2 then
        previous.last = x
      else
        runs[#runs + 1] = { first = x, last = x }
      end
    end
  end
  return runs
end

-- drills: list with `out`, the x of the tile each drill drops onto.
-- finish: x where the belt should end, so neighbouring belts line up.
-- tunnel_distance: the underground belt's max distance, or nil without one.
-- is_closed: tells whether no tunnel can use or pass a tile. is_other: tells whether a tile has
-- a belt that was there before. The row must not end right before one, or it would lead into it.
-- Returns the drills that can be served and the belt pieces, west to east.
function belts.route(drills, finish, is_blocked, tunnel_distance, is_closed, is_other)
  local function can_tunnel(run)
    if not tunnel_distance or run.last - run.first + 1 > tunnel_distance - 1 then return false end
    for x = run.first - 1, run.last + 1 do
      if is_closed(x) then return false end
    end
    return true
  end

  while #drills > 0 do
    local first, last_out = math.huge, -math.huge
    for _, drill in ipairs(drills) do
      first = math.min(first, drill.out)
      last_out = math.max(last_out, drill.out)
    end

    local last = math.max(finish, last_out)
    local tunnels, unusable, cut = {}, {}, nil
    for _, run in ipairs(blocked_runs(is_blocked, first, last)) do
      local fits = run.last + 1 <= last and run.first - 1 >= first and can_tunnel(run)
      if fits then
        tunnels[#tunnels + 1] = run
        for x = run.first, run.last do unusable[x] = true end
      elseif run.first > last_out then
        last = run.first - 1 -- nothing left to collect past here, so stop short
        break
      else
        cut = run.last -- everything west of this is cut off from the exit
      end
    end

    while is_other(last + 1) do
      if last <= last_out then
        unusable[last_out] = true
        break
      end
      last = last - 1
      local run = tunnels[#tunnels]
      if run and run.last + 1 > last then
        last = run.first - 1 -- nothing comes up any more, so stop before the tunnel
        tunnels[#tunnels] = nil
      end
    end

    local kept = {}
    for _, drill in ipairs(drills) do
      if not unusable[drill.out] and not (cut and drill.out <= cut) then
        kept[#kept + 1] = drill
      end
    end

    if #kept == #drills then
      local pieces, x, index = {}, first, 1
      while x <= last do
        local run = tunnels[index]
        if run and x == run.first - 1 then
          pieces[#pieces + 1] = { x = x, kind = "tunnel-in" }
          pieces[#pieces + 1] = { x = run.last + 1, kind = "tunnel-out" }
          x, index = run.last + 2, index + 1
        else
          pieces[#pieces + 1] = { x = x, kind = "belt" }
          x = x + 1
        end
      end
      return kept, pieces
    end
    drills = kept
  end
  return {}, {}
end

return belts
