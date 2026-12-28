-- How much work the searches of the planner are, so that each tick gets about the same share.
--
-- All parts of the planner count in the same unit: 1000 of them are roughly 60,000 Lua instructions.
-- The count depends only on the job, never on the clock, so that every player in a multiplayer game
-- does the same work in the same tick.

local effort = {}

-- What each search counts by itself, and what one of those is in the unit from above.
local SEARCHES = {
  -- `aside` is work that must not make the search end sooner.
  { name = "pockets", count = "spent", work = 16 }, { name = "pockets", count = "aside", work = 1 },
  { name = "poles", count = "spent", work = 0.6 },
  { name = "pipes", count = "looked", work = 7 }, { name = "check", count = "spent", work = 14 },
  { name = "through", count = "spent", work = 24 }, -- ways that may go where drills are
}

-- For a step of any search, besides what it counts.
local STEP_WORK = 200

-- Notes how far the searches in `owner` are, before a step. owner: a table that has some of them
-- under the names from above.
function effort.read(owner)
  local list = {}
  for _, kind in ipairs(SEARCHES) do
    local search = owner[kind.name]
    -- A list of placed poles may be there under the same name.
    if search and search[kind.count] then list[#list + 1] = { search = search, before = search[kind.count], kind = kind } end
  end
  return list
end

-- How much work these searches did since then, or nil if there was none.
function effort.since(list)
  if #list == 0 then return nil end
  local work = STEP_WORK
  for _, entry in ipairs(list) do
    work = work + (entry.search[entry.kind.count] - entry.before) * entry.kind.work
  end
  return work
end

-- Does `owner` still have the same searches, so that nothing else was done than to go on with them?
function effort.goes_on(list, owner)
  for _, entry in ipairs(list) do
    if not owner or owner[entry.kind.name] ~= entry.search then return false end
  end
  return #list > 0
end

return effort
