-- Local simulator for eibPort Lua script blocks (BT API mock + virtual clock).
--
-- The script is re-executed once per simulated second, like on the eibPort.
-- The only state carried between runs is what the script stores via
-- BT:getProperties() / BT:saveProperties().

local Sim = {}
Sim.__index = Sim

local EXIT = {}

local function this_dir()
  local src = debug.getinfo(1, "S").source:gsub("^@", "")
  return src:match("^(.*)[/\\][^/\\]*$") or "."
end

Sim.default_script = this_dir() .. "/../tunable_white_eibport.lua"

local function copy(t)
  local c = {}
  for k, v in pairs(t) do
    c[k] = v
  end
  return c
end

-- opts: script, sod (start second of day), yday, inputs (overrides), clock_inputs (default true)
function Sim.new(opts)
  opts = opts or {}
  local sim = setmetatable({}, Sim)

  sim.sod = opts.sod or 12 * 3600
  sim.yday = opts.yday or 172
  sim.t = 0
  sim.clock_inputs = opts.clock_inputs ~= false
  sim.inputs = {
    in1 = 0, in2 = 0, in4 = 35, in5 = 0, in6 = 0,
    in7 = 0, -- active low: 0 = automatic light system unlocked
    in8 = "Clear", in11 = 0, in12 = 0,
  }
  for k, v in pairs(opts.inputs or {}) do
    sim.inputs[k] = v
  end
  sim.saved = {}
  sim.sent = {}
  sim.logs = {}

  local BT = {}
  function BT:getInValue(name)
    local v = sim.inputs[name]
    if v == nil and sim.clock_inputs then
      if name == "in3" then
        return sim.sod % 60
      elseif name == "in9" then
        return math.floor(sim.sod / 3600)
      elseif name == "in10" then
        return math.floor(sim.sod / 60) % 60
      end
    end
    return v
  end
  function BT:sendValue(name, value)
    sim.sent[#sim.sent + 1] = { t = sim.t, sod = sim.sod, out = name, value = value }
  end
  function BT:getProperties()
    -- A copy: modifications that are not saved are lost, like on the device
    sim.props = copy(sim.saved)
    return sim.props
  end
  function BT:saveProperties()
    sim.saved = copy(sim.props)
  end
  function BT:log(msg)
    sim.logs[#sim.logs + 1] = { t = sim.t, sod = sim.sod, msg = tostring(msg) }
  end
  function BT:exit()
    error(EXIT, 0)
  end

  local fake_os = setmetatable({
    date = function(fmt, ...)
      if fmt == "*t" then
        return {
          hour = math.floor(sim.sod / 3600),
          min = math.floor(sim.sod / 60) % 60,
          sec = sim.sod % 60,
          yday = sim.yday,
        }
      end
      return os.date(fmt, ...)
    end,
  }, { __index = os })

  local env = setmetatable({ BT = BT, os = fake_os }, { __index = _G })
  sim.chunk = assert(loadfile(opts.script or Sim.default_script, "t", env))
  return sim
end

-- Runs the script once, then advances the clock by one second.
function Sim:step()
  local ok, err = xpcall(self.chunk, function(e)
    if e == EXIT then
      return e
    end
    return debug.traceback(tostring(e), 2)
  end)
  if not ok and err ~= EXIT then
    error(err, 0)
  end
  self.t = self.t + 1
  self.sod = self.sod + 1
  if self.sod >= 86400 then
    self.sod = 0
    self.yday = self.yday % 365 + 1
  end
end

-- Runs `seconds` steps; `before(sim, i)` can change inputs before each step.
function Sim:run(seconds, before)
  for i = 1, seconds do
    if before then
      before(self, i)
    end
    self:step()
  end
end

function Sim:values(out)
  local v = {}
  for _, s in ipairs(self.sent) do
    if s.out == out then
      v[#v + 1] = s.value
    end
  end
  return v
end

function Sim:count(out, since_t)
  local n = 0
  for _, s in ipairs(self.sent) do
    if s.out == out and s.t >= (since_t or 0) then
      n = n + 1
    end
  end
  return n
end

function Sim.hms(sod)
  return string.format("%02d:%02d:%02d", math.floor(sod / 3600), math.floor(sod / 60) % 60, sod % 60)
end

return Sim
