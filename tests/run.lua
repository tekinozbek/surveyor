-- Tests the planner. Run from the mod's root folder:
--
--   lua5.2 tests/run.lua         the quick set, which stops at the first failure
--   lua5.2 tests/run.lua full    everything, for before a release or after a big change
--
-- Add a number to choose how many processes share the work. It is the number of processor
-- cores otherwise. What failed last time runs first. It works on Windows, Linux and macOS.

package.path = "./?.lua;" .. package.path

local ON_WINDOWS = package.config:sub(1, 1) == "\\"
local FAILED_FILE = "tests/.failed" -- the names of the cases that failed last time

local set, processes, part, stop_file = arg[1] or "quick", tonumber(arg[2]), tonumber(arg[3]), arg[4]
if set ~= "quick" and set ~= "full" then
  print("Usage: lua5.2 tests/run.lua [quick|full] [processes]")
  os.exit(false)
end

local function read_lines(path)
  local lines, file = {}, io.open(path)
  if file then
    for line in file:lines() do lines[#lines + 1] = line end
    file:close()
  end
  return lines
end

local function write_lines(path, lines)
  local file = assert(io.open(path, "w"))
  for _, line in ipairs(lines) do file:write(line, "\n") end
  file:close()
end

-- The cases to run: the ones that failed last time, then the rest in a mixed order, so that
-- the slow ones, which are next to each other in the list, get spread over the processes.
local function list_cases()
  local failed_before = {}
  for _, name in ipairs(read_lines(FAILED_FILE)) do failed_before[name] = true end
  local first, rest = {}, {}
  for _, case in ipairs(require("tests.cases")) do
    if failed_before[case.name] then
      first[#first + 1] = case
    elseif case.quick or set == "full" then
      rest[#rest + 1] = case
    end
  end
  local random = require("tests.support").noise(7)
  for i = #rest, 2, -1 do
    local k = math.floor(random() * i) + 1
    rest[i], rest[k] = rest[k], rest[i]
  end
  for _, case in ipairs(rest) do first[#first + 1] = case end
  return first
end

-- Runs every case that falls to this process. report: called with the name and what is
-- wrong, if anything. It returns true to stop.
local function run_part(cases, index, count, report)
  for i = index, #cases, count do
    local ok, fault = xpcall(cases[i].run, debug.traceback)
    if not ok then fault = fault or "error" end
    if report(cases[i].name, fault) then return end
  end
end

local function is_stopped() return #read_lines(stop_file) > 0 end

-- A process that shares the work prints one line per case, for the one that started it.
if part then
  -- Each line goes out in one piece, so that lines from different processes don't mix.
  io.stdout:setvbuf("full", 8192)
  run_part(list_cases(), part, processes, function(name, fault)
    print((fault and "FAIL" or "PASS") .. "\t" .. name .. "\t" .. tostring(fault or ""):gsub("\n", "\\n"):sub(1, 3000))
    io.stdout:flush()
    if fault and set == "quick" then write_lines(stop_file, { "stop" }) end
    return is_stopped()
  end)
  os.exit(true)
end

local function count_cores()
  if ON_WINDOWS then return tonumber(os.getenv("NUMBER_OF_PROCESSORS")) or 1 end
  local pipe = io.popen("getconf _NPROCESSORS_ONLN 2>/dev/null")
  local count = pipe and tonumber(pipe:read("*l") or "")
  if pipe then pipe:close() end
  return count or 1
end

-- A name for a temporary file. Some builds of Lua for Windows leave out the folder.
local function name_temporary_file()
  local name = os.tmpname()
  local folder = ON_WINDOWS and os.getenv("TEMP")
  return folder and folder .. "\\" .. name:match("[^\\/]+$") or name
end

-- The shell command that starts every process and prints what they all print.
local function join_processes(interpreter)
  if ON_WINDOWS then
    return string.format('for /l %%i in (1,1,%d) do @start /b "" "%s" tests/run.lua %s %d %%i "%s" 2>&1',
      processes, interpreter, set, processes, stop_file)
  end
  local commands = {}
  for i = 1, processes do
    commands[i] = string.format("'%s' tests/run.lua %s %d %d '%s' 2>&1 &", interpreter, set, processes, i, stop_file)
  end
  return table.concat(commands, " ") .. " wait"
end

local cases = list_cases()
local started = os.time()
local passed, failures, has_run = 0, {}, {}

local function report(name, fault)
  has_run[name] = true
  if not fault then
    passed = passed + 1
    return false
  end
  failures[#failures + 1] = name
  print("FAIL  " .. name .. ": " .. fault)
  return set == "quick"
end

processes = processes or count_cores()
if processes == 1 then
  run_part(cases, 1, 1, report)
else
  stop_file = name_temporary_file()
  local pipe = assert(io.popen(join_processes(arg[-1] or "lua5.2")))
  for line in pipe:lines() do
    local result, name, fault = line:match("^(%u+)\t([^\t]*)\t(.*)$")
    if result then
      report(name, result == "FAIL" and fault:gsub("\\n", "\n") or nil)
    else
      print(line)
    end
  end
  pipe:close()
  os.remove(stop_file)
end

local left = #cases - passed - #failures
local remembered = {}
for _, name in ipairs(failures) do remembered[#remembered + 1] = name end
local failed_before = {}
for _, name in ipairs(read_lines(FAILED_FILE)) do failed_before[name] = true end
for _, case in ipairs(cases) do
  if failed_before[case.name] and not has_run[case.name] then remembered[#remembered + 1] = case.name end
end
if #remembered > 0 then write_lines(FAILED_FILE, remembered) else os.remove(FAILED_FILE) end

print(string.format("%s set: %d passed, %d failed%s, in %d seconds.", set, passed, #failures,
  left > 0 and ", " .. left .. " not run" or "", os.difftime(os.time(), started)))
-- Without a failure every case has to have run, or a process has died.
os.exit(#failures == 0 and left == 0)
