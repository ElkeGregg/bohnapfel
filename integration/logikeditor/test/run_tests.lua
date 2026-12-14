-- Run: lua test\run_tests.lua   (from the logikeditor directory)
local dir = (debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or "."
package.path = dir .. "/?.lua;" .. package.path
local Sim = require("sim")

local failures, passed = {}, 0

local function test(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  if ok then
    passed = passed + 1
    print("PASS  " .. name)
  else
    failures[#failures + 1] = name
    print("FAIL  " .. name .. "\n      " .. tostring(err):gsub("\n", "\n      "))
  end
end

local function eq(actual, expected, what)
  if actual ~= expected then
    error(string.format("%s: expected %s, got %s", what or "value", tostring(expected), tostring(actual)), 2)
  end
end

local function check(cond, msg)
  if not cond then
    error(msg or "check failed", 2)
  end
end

local function check_valid_kelvin(v, what)
  check(type(v) == "number", (what or "value") .. " is not a number: " .. tostring(v))
  check(v >= 2000 and v <= 6500, (what or "value") .. " out of range: " .. tostring(v))
  check(v % 5 == 0, (what or "value") .. " not a 5 K step: " .. tostring(v))
end

local NOON, NIGHT_2AM = 12 * 3600, 2 * 3600

-- Sim at `sod` after a short warm-up so that the deployment initialisation has happened
-- (the 5 s calculation tick phase depends on the number of runs, hence `warmup`)
local function warm_sim(sod, inputs, yday, warmup)
  local sim = Sim.new({ sod = sod, inputs = inputs, yday = yday })
  sim:run(warmup or 12)
  sim.sent = {}
  return sim
end

test("deployment at noon (summer) initialises to weather day target", function()
  local sim = Sim.new({ sod = NOON })
  sim:step()
  eq(sim:values("out1")[1], 6300, "initial out1 (5600 + 700 for Clear)")
end)

test("deployment at night initialises to 2000 K", function()
  local sim = Sim.new({ sod = NIGHT_2AM })
  sim:step()
  eq(sim:values("out1")[1], 2000, "initial out1")
end)

test("deployment in winter late afternoon counts as night", function()
  local sim = Sim.new({ sod = 17 * 3600, yday = 355 })
  sim:step()
  eq(sim:values("out1")[1], 2000, "initial out1")
end)

for _, c in ipairs({
  { "Clouds", 5850 }, { "Rain", 5250 }, { "Thunderstorm", 5100 }, { "Unbekannt", 5600 },
  { '{"coord":{},"weather":[{"id":500,"main":"Rain","description":"x"}],"base":"s"}', 5250 },
  { '"Snow"', 5500 }, { "", 6300 }, { "  Fog ", 5675 },
}) do
  test("weather input -> day target: " .. c[1]:sub(1, 30), function()
    local sim = Sim.new({ sod = NOON, inputs = { in8 = c[1] } })
    sim:step()
    eq(sim:values("out1")[1], c[2], "initial out1")
  end)
end

test("sunset ramp: monotonic falling, 10 K deltas, ends at 2000 K", function()
  local sim = warm_sim(18 * 3600)
  sim:run(35 * 60, function(s) s.inputs.in2 = 1 end)
  sim:run(120, function(s) s.inputs.in2 = 0 end)
  local v = sim:values("out1")
  check(#v > 10, "too few sends: " .. #v)
  for i, x in ipairs(v) do
    check_valid_kelvin(x, "out1[" .. i .. "]")
    if i > 1 then
      check(x <= v[i - 1], "not monotonic at " .. i)
    end
    if i > 1 and i < #v then
      check(v[i - 1] - x >= 10, "delta < 10 K at " .. i)
    end
  end
  eq(v[#v], 2000, "final out1")
  eq(#sim:values("out2"), 0, "out2 sends without presence")
end)

test("sunrise ramp: monotonic rising, ends at weather day target", function()
  local sim = warm_sim(4 * 3600, { in8 = "Clouds" })
  sim:run(35 * 60, function(s) s.inputs.in1 = 1 end)
  sim:run(120, function(s) s.inputs.in1 = 0 end)
  local v = sim:values("out1")
  check(#v > 10, "too few sends: " .. #v)
  for i, x in ipairs(v) do
    check_valid_kelvin(x, "out1[" .. i .. "]")
    if i > 1 then
      check(x >= v[i - 1], "not monotonic at " .. i)
    end
  end
  eq(v[#v], 5850, "final out1")
end)

test("ramp duration follows in4", function()
  local sim = warm_sim(18 * 3600, { in4 = 10 })
  local start_t = sim.t
  sim:run(15 * 60, function(s) s.inputs.in2 = 1 end)
  local last = sim.sent[#sim.sent]
  eq(last.value, 2000, "final value")
  local took = last.t - start_t
  check(took >= 10 * 60 - 1 and took <= 10 * 60 + 1, "ramp ended after " .. took .. " s instead of 600 s")
end)

-- Presence rising edge while idle must resend the current value, independent of
-- the 5 s calculation tick that happens to coincide with the edge.
for offset = 0, 4 do
  test("presence Flur rising edge (idle) resends to out1+out2, tick offset " .. offset, function()
    local sim = warm_sim(NOON, nil, nil, 20 + offset)
    sim.inputs.in5 = 1
    sim:step()
    sim.inputs.in5 = 0
    sim:run(3)
    eq(#sim:values("out2"), 1, "out2 sends")
    eq(sim:values("out2")[1], 6300, "out2 value")
    eq(#sim:values("out1"), 1, "out1 sends")
  end)
end

for offset = 0, 4 do
  test("presence Wohnzimmer rising edge (idle) resends to out1, tick offset " .. offset, function()
    local sim = warm_sim(NOON, nil, nil, 20 + offset)
    sim.inputs.in6 = 1
    sim:step()
    eq(#sim:values("out1"), 1, "out1 sends")
    eq(#sim:values("out2"), 0, "out2 sends")
  end)
end

test("presence falling edge sends nothing", function()
  local sim = warm_sim(NOON, { in5 = 1 })
  sim:run(10)
  sim.sent = {}
  sim.inputs.in5 = 0
  sim:run(10)
  eq(#sim.sent, 0, "sends after presence off")
end)

test("idle refresh every ~60 s while room is in use (in7=0, unlocked)", function()
  local sim = warm_sim(NOON, { in6 = 1 })
  sim:run(600)
  local n = sim:count("out1")
  check(n >= 8 and n <= 11, "refresh sends in 600 s: " .. n)
end)

test("no refresh when no room is in use", function()
  local sim = warm_sim(NOON)
  sim:run(600)
  eq(sim:count("out1"), 0, "sends")
end)

test("in7 ON locks and OFF releases; both state changes resend current Kelvin", function()
  local sim = warm_sim(NOON, { in6 = 1, in7 = 0 })
  sim.inputs.in7 = 1
  sim:step()
  eq(sim:count("out1"), 1, "lock out1 send")
  eq(sim:count("out2"), 1, "lock out2 send")
  eq(sim:values("out1")[1], 6300, "lock Kelvin")
  sim.inputs.in7 = 0
  sim:step()
  eq(sim:count("out1"), 2, "release out1 send")
  eq(sim:count("out2"), 2, "release out2 send")
end)

test("presence lock does not suppress idle weather color updates", function()
  local sim = warm_sim(NOON, { in7 = 1 })
  sim.inputs.in8 = "Rain"
  sim:run(20)
  check(sim:count("out1") > 0, "weather update sends while presence detectors are locked")
  check(sim:values("out1")[#sim:values("out1")] < 6300,
    "weather-adjusted Kelvin changes while locked")
end)

test("presence lock does not stop a sunset ramp", function()
  local sim = warm_sim(NOON, { in7 = 1 })
  sim.inputs.in2 = 1
  sim:run(120)
  check(sim:count("out1") > 1, "ramp sends while presence detectors are locked")
  check(sim:values("out1")[#sim:values("out1")] < sim:values("out1")[1],
    "sunset ramp changes Kelvin while locked")
end)

test("Atelier (in12) and Bad (in11) trigger sends", function()
  local sim = warm_sim(NOON)
  sim.inputs.in12 = 1
  sim:run(6)
  check(sim:count("out1") >= 1, "no send for Atelier")
  sim.sent = {}
  sim.inputs.in11 = 1
  sim:run(6)
  check(sim:count("out1") >= 1, "no send for Bad")
end)

test("conflict (in1 and in2 active) suppresses output except Bad rising", function()
  local sim = warm_sim(NOON)
  sim.inputs.in1, sim.inputs.in2 = 1, 1
  sim:run(30)
  eq(#sim.sent, 0, "sends during conflict")
  sim.inputs.in11 = 1
  sim:run(3)
  eq(sim:count("out1"), 1, "Bad rising sends during conflict")
end)

test("scene change to 6..12 (in13) resends current value on out1 only", function()
  local sim = warm_sim(NOON)
  sim.inputs.in13 = 1
  sim:run(6)
  eq(#sim.sent, 0, "sends for non-trigger scene 1")
  for scene = 6, 12 do
    sim.inputs.in13 = scene
    sim:step()
    eq(sim:count("out1"), 1, "out1 sends for scene " .. scene)
    check_valid_kelvin(sim:values("out1")[1], "scene out1")
    sim.sent = {}
    sim:run(2)
    eq(sim:count("out1"), 0, "resend without change, scene " .. scene)
    sim.inputs.in13 = 1
    sim:run(2)
    sim.sent = {}
  end
  eq(#sim:values("out2"), 0, "out2 sends for scene")
  sim.inputs.in13 = 13
  sim:run(3)
  eq(#sim.sent, 0, "sends for non-trigger scene 13")
end)

test("scene trigger also sends during conflict", function()
  local sim = warm_sim(NOON, { in13 = 1 })
  sim.inputs.in1, sim.inputs.in2 = 1, 1
  sim:run(5)
  sim.inputs.in13 = 7
  sim:run(3)
  eq(sim:count("out1"), 1, "scene sends during conflict")
end)

test("deployment (state wiped) while ramp is running stays sane", function()
  local sim = warm_sim(18 * 3600)
  sim:run(15 * 60, function(s) s.inputs.in2 = 1 end)
  sim.saved = {}
  sim:run(10 * 60, function(s) s.inputs.in2 = 1 end)
  for i, x in ipairs(sim:values("out1")) do
    check_valid_kelvin(x, "out1[" .. i .. "]")
  end
end)

test("input type fuzz: no Lua errors, outputs always valid", function()
  math.randomseed(42)
  local pool = { 0, 1, true, false, "", "1", "0", "on", "abc", 35, -5, 1e9, 0.5, 59, 99, "12" }
  local weather = { "Clear", "Rain", "", "garbage", 123, '{"weather":[{"main":"Snow"}]}', "{" }
  local function pick(t)
    return t[math.random(#t)]
  end
  local sim = Sim.new({ sod = NOON, clock_inputs = false })
  for i = 1, 20000 do
    for _, k in ipairs({ "in1", "in2", "in3", "in4", "in5", "in6", "in7", "in9", "in10", "in11", "in12" }) do
      if math.random() < 0.05 then
        local v = pick(pool)
        sim.inputs[k] = v
      end
    end
    if math.random() < 0.01 then
      sim.inputs.in8 = pick(weather)
    end
    if math.random() < 0.002 then
      sim.saved = {}
    end
    sim:step()
  end
  for i, s in ipairs(sim.sent) do
    check_valid_kelvin(s.value, s.out .. " send #" .. i)
  end
end)

print(string.format("\n%d passed, %d failed", passed, #failures))
os.exit(#failures == 0 and 0 or 1)
