-- Simulates a full day and writes every sent value to test\out\day.csv
-- Run: lua test\run_day.lua [yday] [weather]
local dir = (debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or "."
package.path = dir .. "/?.lua;" .. package.path
local Sim = require("sim")

local yday = tonumber(arg and arg[1]) or 172
local weather = arg and arg[2] or "Clear"

local sim = Sim.new({ sod = 0, yday = yday, inputs = { in8 = weather } })

-- Timers/presence as the KNX installation would drive them
local function drive(s)
  local sod = s.sod
  s.inputs.in1 = (sod >= 6 * 3600 and sod < 6 * 3600 + 35 * 60) and 1 or 0
  s.inputs.in2 = (sod >= 20 * 3600 and sod < 20 * 3600 + 35 * 60) and 1 or 0
  s.inputs.in5 = ((sod >= 7 * 3600 and sod < 7 * 3600 + 120) or (sod >= 21 * 3600 and sod < 21 * 3600 + 120)) and 1 or 0
  s.inputs.in6 = (sod >= 18 * 3600 and sod < 22 * 3600) and 1 or 0
end

sim:run(86400, function(s) drive(s) end)

os.execute('mkdir "' .. dir:gsub("/", "\\") .. '\\out" 2>nul')
local f = assert(io.open(dir .. "/out/day.csv", "w"))
f:write("time,out,kelvin\n")
for _, s in ipairs(sim.sent) do
  f:write(string.format("%s,%s,%d\n", Sim.hms(s.sod), s.out, s.value))
end
f:close()

print(string.format("yday=%d weather=%s: %d sends (out1=%d, out2=%d), see test\\out\\day.csv",
  yday, weather, #sim.sent, sim:count("out1"), sim:count("out2")))
