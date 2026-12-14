-- Tunable White control for eibPort Lua Script block
--
-- Input mapping
-- in1: staircase timer sunrise active (1/true)
-- in2: staircase timer sunset active (1/true)
-- in3: current second (0-59), synchronized with in9/in10
-- in4: twilight duration in minutes (configured: 35)
-- in5: Präsenz (GA 7/0/0), STEINEL Control Pro / Flur
-- in6: Präsenz (GA 7/1/1), Wohnzimmer
-- in7: Sperren_AT_FLUR_BAD_KiZi (GA 1/6/0); lock state for presence detectors.
--      A state change resends the current color temperature; it does not gate ramps.
--      Configured as lock with ON and release with OFF (1 = locked, 0 = released).
-- in8: weather signal (OpenWeather JSON body or weather main string)
-- in9: current hour of day (0-23)
-- in10: current minute of day (0-59)
-- in11: BadOeinAusLED (GA 1/5/4, DPT 1.001)
-- in12: Präsenz (GA 7/6/2), Atelier / STEINEL Wandschalter AT (1 bit)
-- in13: Szenennummer (GA 0/0/1, Szene). A change to one of SCENE_TRIGGER_NUMBERS
--       resends the current color temperature on out1.
--
-- Output mapping
-- out1: FARBTEMPERATUR_DALI_ZENTRAL (GA 0/0/2) and
--       Farbtemperatur_HUE_ZENTRAL (GA 0/0/3), absolute color temperature in Kelvin
-- out2: Flur_Hue_Farbtemperatur (GA 1/0/2), absolute color temperature in Kelvin

-- The whole script runs inside one function: the eibPort wraps this file in its own code and
-- Lua allows only 200 local variables per function, so top-level locals here must stay out of that budget.
local function tw_main()

local RESEND_LAST_ON_PRESENCE_IDLE = true
local PRESENCE_LOCK_ACTIVE_LOW = false

local NIGHT_KELVIN = 2000
local DAY_KELVIN = 5600
local MIN_KELVIN = 2000
local MAX_KELVIN = 6500
local STEP_KELVIN = 5
local CURVE_STRENGTH_SUNRISE = 8
local CURVE_STRENGTH_SUNSET = 8
local DEFAULT_DURATION_MIN = 45
local TICK_SECONDS = 1
local CALC_INTERVAL_SECONDS = 5
local DAY_SECONDS = 24 * 60 * 60
local SEND_DELTA_KELVIN = 10
local WEATHER_TRACK_STEP_KELVIN = 10
-- While any room is in use (in5/in6/in11/in12) and the script is idle, the current value is re-sent this often
local REFRESH_INTERVAL_SECONDS = 60

-- Scene numbers (as delivered on in13) whose activation resends the current value on out1
local SCENE_TRIGGER_NUMBERS = { [6] = true, [7] = true, [8] = true, [9] = true, [10] = true, [11] = true, [12] = true }

local STATE_KEY_PREFIX = "tw_"

local function tw_log(msg)
  BT:log("Tunable White: " .. tostring(msg))
end

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

local function round_step(v, step)
  if step <= 1 then
    return math.floor(v + 0.5)
  end
  return math.floor((v / step) + 0.5) * step
end

local function as_bool(v)
  if v == nil then
    return false
  end
  if v == true then
    return true
  end
  if v == false then
    return false
  end
  if type(v) == "number" then
    return v ~= 0
  end
  if type(v) == "string" then
    local s = string.lower(v)
    return s == "1" or s == "true" or s == "on"
  end
  return false
end

local function as_number(v, fallback)
  local n = tonumber(v)
  if n == nil then
    return fallback
  end
  return n
end

local function normalize_kelvin(v, fallback)
  local kelvin = clamp(as_number(v, fallback), MIN_KELVIN, MAX_KELVIN)
  kelvin = round_step(kelvin, STEP_KELVIN)
  return clamp(kelvin, MIN_KELVIN, MAX_KELVIN)
end

local function should_send_delta(last_sent_k, next_k)
  if last_sent_k == nil or last_sent_k == 0 then
    return true
  end
  return math.abs(next_k - last_sent_k) >= SEND_DELTA_KELVIN
end

-- Scene number 0-63 from a scene value; nil if missing, invalid or out of range (e.g. learn commands)
local function parse_scene_number(v)
  local n = tonumber(v)
  if n == nil or n ~= n or n < 0 or n >= 64 then
    return nil
  end
  return math.floor(n)
end

local function normalize_weather_main(v, fallback)
  local default_main = fallback or "Clear"
  if v == nil then
    return default_main
  end

  local s = tostring(v)
  s = s:gsub("^%s+", "")
  s = s:gsub("%s+$", "")
  s = s:gsub('^"+', "")
  s = s:gsub('"+$', "")

  if s == "" then
    return default_main
  end

  local weather_block = s:match('"weather"%s*:%s*%[%s*%{(.-)%}%s*%]')
  if weather_block ~= nil then
    local main = weather_block:match('"main"%s*:%s*"([^"]+)"')
    if main ~= nil and main ~= "" then
      return main
    end
  end

  local direct_main = s:match('"main"%s*:%s*"([^"]+)"')
  if direct_main ~= nil and direct_main ~= "" then
    return direct_main
  end

  return s
end

local function weather_day_offset(weather_main)
  local main = string.lower(tostring(weather_main or ""))

  if main == "clear" then
    return 700
  end
  if main == "clouds" then
    return 250
  end
  if main == "mist" or main == "haze" or main == "fog" or main == "smoke" then
    return 75
  end
  if main == "drizzle" or main == "rain" or main == "squall" then
    return -350
  end
  if main == "thunderstorm" or main == "tornado" then
    return -500
  end
  if main == "snow" then
    return -100
  end
  if main == "dust" or main == "sand" or main == "ash" then
    return -50
  end

  return 0
end

local function weather_day_kelvin(weather_main)
  local kelvin = DAY_KELVIN + weather_day_offset(weather_main)
  return normalize_kelvin(kelvin, DAY_KELVIN)
end

local function prop_get(props, key, fallback)
  local value = props[STATE_KEY_PREFIX .. key]
  if value == nil then
    return fallback
  end
  return value
end

local function prop_set(props, key, value)
  props[STATE_KEY_PREFIX .. key] = value
end

local function save_state(st, props)
  prop_set(props, "mode", st.mode)
  prop_set(props, "duration_s", st.duration_s)
  prop_set(props, "start_k", st.start_k)
  prop_set(props, "target_k", st.target_k)
  prop_set(props, "last_k", st.last_k)
  prop_set(props, "last_sent_k", st.last_sent_k)
  prop_set(props, "elapsed_s", st.elapsed_s)
  prop_set(props, "start_time_sod", st.start_time_sod)
  prop_set(props, "last_weather_main", st.last_weather_main)
  prop_set(props, "last_weather_day_k", st.last_weather_day_k)
  prop_set(props, "prev_presence_flur", st.prev_presence_flur)
  prop_set(props, "prev_presence_wohn", st.prev_presence_wohn)
  prop_set(props, "prev_presence_atelier", st.prev_presence_atelier)
  prop_set(props, "prev_bad_on", st.prev_bad_on)
  prop_set(props, "prev_presence_unlocked", st.prev_presence_unlocked)
  prop_set(props, "prev_scene", st.prev_scene)
  prop_set(props, "prev_second", st.prev_second)
  prop_set(props, "prev_sunrise_active", st.prev_sunrise_active)
  prop_set(props, "prev_sunset_active", st.prev_sunset_active)
  prop_set(props, "calc_accum_s", st.calc_accum_s)
  prop_set(props, "refresh_accum_s", st.refresh_accum_s)
  prop_set(props, "weather_eff_day_k", st.weather_eff_day_k)
  prop_set(props, "day_phase", st.day_phase)
end

local function load_state(props)
  local st = {}
  st.mode = tostring(prop_get(props, "mode", "idle"))
  if st.mode ~= "sunrise" and st.mode ~= "sunset" then
    st.mode = "idle"
  end

  st.duration_s = as_number(prop_get(props, "duration_s", DEFAULT_DURATION_MIN * 60), DEFAULT_DURATION_MIN * 60)
  st.start_k = as_number(prop_get(props, "start_k", NIGHT_KELVIN), NIGHT_KELVIN)
  st.target_k = as_number(prop_get(props, "target_k", DAY_KELVIN), DAY_KELVIN)
  st.last_k = as_number(prop_get(props, "last_k", NIGHT_KELVIN), NIGHT_KELVIN)
  st.last_sent_k = as_number(prop_get(props, "last_sent_k", 0), 0)
  st.elapsed_s = as_number(prop_get(props, "elapsed_s", 0), 0)
  st.start_time_sod = as_number(prop_get(props, "start_time_sod", nil), nil)
  st.last_weather_main = tostring(prop_get(props, "last_weather_main", "Clear"))
  st.last_weather_day_k = as_number(prop_get(props, "last_weather_day_k", DAY_KELVIN), DAY_KELVIN)
  st.prev_presence_flur = as_bool(prop_get(props, "prev_presence_flur", false))
  st.prev_presence_wohn = as_bool(prop_get(props, "prev_presence_wohn", false))
  st.prev_presence_atelier = as_bool(prop_get(props, "prev_presence_atelier", false))
  st.prev_bad_on = as_bool(prop_get(props, "prev_bad_on", false))
  st.prev_presence_unlocked = as_bool(
    prop_get(props, "prev_presence_unlocked", prop_get(props, "prev_auto_enabled", false))
  )
  st.prev_scene = as_number(prop_get(props, "prev_scene", -1), -1)
  st.prev_second = as_number(prop_get(props, "prev_second", nil), nil)
  st.prev_sunrise_active = as_bool(prop_get(props, "prev_sunrise_active", false))
  st.prev_sunset_active = as_bool(prop_get(props, "prev_sunset_active", false))
  st.calc_accum_s = as_number(prop_get(props, "calc_accum_s", 0), 0)
  st.refresh_accum_s = math.max(0, as_number(prop_get(props, "refresh_accum_s", 0), 0))
  st.weather_eff_day_k = as_number(prop_get(props, "weather_eff_day_k", 0), 0)
  st.day_phase = tostring(prop_get(props, "day_phase", ""))

  st.duration_s = math.max(60, math.floor(st.duration_s + 0.5))
  st.start_k = normalize_kelvin(st.start_k, NIGHT_KELVIN)
  st.target_k = normalize_kelvin(st.target_k, DAY_KELVIN)
  st.last_k = normalize_kelvin(st.last_k, NIGHT_KELVIN)
  st.last_sent_k = clamp(st.last_sent_k, 0, MAX_KELVIN)
  st.last_weather_day_k = normalize_kelvin(st.last_weather_day_k, DAY_KELVIN)
  st.elapsed_s = math.max(0, st.elapsed_s)
  st.calc_accum_s = clamp(st.calc_accum_s, 0, CALC_INTERVAL_SECONDS - 1)
  if st.weather_eff_day_k > 0 then
    st.weather_eff_day_k = normalize_kelvin(st.weather_eff_day_k, DAY_KELVIN)
  end

  return st
end

local function curve_value(progress, mode, strength)
  local p = clamp(progress, 0, 1)
  if strength <= 0 then
    return p
  end

  local c = strength
  local denom = math.log(1 + c)

  if mode == "sunrise" then
    return math.log(1 + c * p) / denom
  end

  if mode == "sunset" then
    return math.log(1 + c * p) / denom
  end

  return p
end

local function curve_kelvin_for_time(day_peak_kelvin, hour_in, minute_in)
  -- unified day/night curve; reused continuously so sunrise/sunset ramps join it without a seam
  local dt = os.date("*t")
  if dt == nil or dt.yday == nil then
    return nil
  end

  local hour = hour_in + minute_in / 60
  local season = 0.5 + 0.5 * math.cos((2 * math.pi * (dt.yday - 172)) / 365)

  local dawn_hour = 8.0 - 3.0 * season
  local dusk_hour = 16.0 + 5.0 * season

  local brightness = 0
  if hour > dawn_hour and hour < dusk_hour then
    local p = clamp((hour - dawn_hour) / (dusk_hour - dawn_hour), 0, 1)
    brightness = math.sin(math.pi * p)
  end

  local effective_day_peak = as_number(day_peak_kelvin, DAY_KELVIN)
  effective_day_peak = clamp(effective_day_peak, MIN_KELVIN, MAX_KELVIN)

  local seasonal_day_peak = effective_day_peak + 300 * season
  seasonal_day_peak = clamp(seasonal_day_peak, MIN_KELVIN, MAX_KELVIN)

  local kelvin = NIGHT_KELVIN + (seasonal_day_peak - NIGHT_KELVIN) * (brightness ^ 0.85)

  return normalize_kelvin(kelvin, day_peak_kelvin)
end

local function is_daytime(hour_in)
  local dt = os.date("*t")
  if dt == nil or dt.yday == nil then
    return hour_in >= 8 and hour_in < 18
  end

  local season = 0.5 + 0.5 * math.cos((2 * math.pi * (dt.yday - 172)) / 365)
  local dawn_hour = 8.0 - 3.0 * season
  local dusk_hour = 16.0 + 5.0 * season
  return hour_in >= dawn_hour and hour_in < dusk_hour
end

local function current_kelvin_for_state(st, elapsed)
  local progress = clamp(elapsed / st.duration_s, 0, 1)
  local curve_strength = CURVE_STRENGTH_SUNSET
  if st.mode == "sunrise" then
    curve_strength = CURVE_STRENGTH_SUNRISE
  end

  local k = curve_value(progress, st.mode, curve_strength)
  local current_kelvin = st.start_k + (st.target_k - st.start_k) * k

  current_kelvin = normalize_kelvin(current_kelvin, st.last_k)

  return current_kelvin, progress
end

local function current_kelvin_for_output(st)
  if st.mode ~= "idle" then
    return current_kelvin_for_state(st, st.elapsed_s)
  end

  local current_kelvin = st.last_k
  if current_kelvin == nil or current_kelvin == 0 then
    current_kelvin = st.last_sent_k
  end
  return normalize_kelvin(current_kelvin, NIGHT_KELVIN)
end

local function begin_ramp(st, mode, duration_s, weather_main, weather_day_k, start_time_sod)
  st.mode = mode
  st.duration_s = math.max(60, math.floor(duration_s + 0.5))
  st.elapsed_s = 0
  st.start_time_sod = start_time_sod

  local effective_weather_main = normalize_weather_main(weather_main, st.last_weather_main)
  local effective_weather_day_k = normalize_kelvin(weather_day_k, DAY_KELVIN)
  local fallback_start_k = NIGHT_KELVIN
  if mode == "sunset" then
    fallback_start_k = effective_weather_day_k
  end

  local current_start_k = st.last_k
  if current_start_k == nil or current_start_k == 0 then
    current_start_k = st.last_sent_k
  end
  current_start_k = normalize_kelvin(current_start_k, fallback_start_k)
  st.start_k = current_start_k

  if mode == "sunrise" then
    st.target_k = effective_weather_day_k
    tw_log("Sonnenaufgang gestartet (Ist-Start): " .. tostring(st.start_k) .. " K -> " .. tostring(st.target_k) .. " K (Wetter: " .. tostring(effective_weather_main) .. ")")
  else
    st.target_k = NIGHT_KELVIN
    tw_log("Sonnenuntergang gestartet (Ist-Start): " .. tostring(st.start_k) .. " K -> " .. tostring(st.target_k) .. " K (Wetter: " .. tostring(effective_weather_main) .. ")")
  end

  st.last_k = st.start_k
end

local function finalize_ramp(st)
  st.last_k = st.target_k
  st.start_time_sod = nil
  if st.mode == "sunrise" then
    st.day_phase = "day"
  elseif st.mode == "sunset" then
    st.day_phase = "night"
  end
  st.mode = "idle"
  st.elapsed_s = 0
  tw_log("Rampe beendet bei " .. tostring(st.target_k) .. " K (" .. tostring(st.day_phase) .. ")")
end

local in1 = BT:getInValue("in1")
local in2 = BT:getInValue("in2")
local in3 = BT:getInValue("in3")
local in4 = BT:getInValue("in4")
local in5 = BT:getInValue("in5")
local in6 = BT:getInValue("in6")
local in7 = BT:getInValue("in7")
local in8 = BT:getInValue("in8")
local in9 = BT:getInValue("in9")
local in10 = BT:getInValue("in10")
local in11 = BT:getInValue("in11")
local in12 = BT:getInValue("in12")
local in13 = BT:getInValue("in13")

local sunrise_active = as_bool(in1)
local sunset_active = as_bool(in2)
local current_second = clamp(math.floor(as_number(in3, 0)), 0, 59)
local presence_flur = as_bool(in5)
local presence_wohn = as_bool(in6)
local presence_atelier = as_bool(in12)
local bad_on = as_bool(in11)
local presence_unlocked = as_bool(in7)
if PRESENCE_LOCK_ACTIVE_LOW then
  presence_unlocked = not presence_unlocked
end

local duration_min = as_number(in4, DEFAULT_DURATION_MIN)
duration_min = clamp(duration_min, 1, 240)
local duration_s = math.floor(duration_min * 60 + 0.5)

local current_hour = clamp(math.floor(as_number(in9, 0)), 0, 23)
local current_minute = clamp(math.floor(as_number(in10, 0)), 0, 59)
local current_time_sod = current_hour * 60 * 60 + current_minute * 60 + current_second

local props = BT:getProperties()
local st = load_state(props)
local fresh_state = st.last_sent_k == 0

-- Count distinct second values only for the slower weather-target tracking.
local tick_event = false
if st.prev_second ~= nil and current_second ~= st.prev_second then
  st.calc_accum_s = st.calc_accum_s + TICK_SECONDS
  if st.calc_accum_s >= CALC_INTERVAL_SECONDS then
    st.calc_accum_s = st.calc_accum_s - CALC_INTERVAL_SECONDS
    tick_event = true
  end
end

-- Upgrade an active ramp saved by an older script version without changing its current output.
if st.mode ~= "idle" and st.start_time_sod == nil then
  st.start_k = st.last_k
  st.elapsed_s = 0
  st.start_time_sod = current_time_sod
  tw_log("Aktive Rampe übernommen; Fortschritt läuft ab aktuellem Wert weiter")
end

local weather_main = normalize_weather_main(in8, st.last_weather_main)
local weather_day_k = weather_day_kelvin(weather_main)

if weather_main ~= st.last_weather_main or weather_day_k ~= st.last_weather_day_k then
  tw_log("Wetter: " .. tostring(weather_main) .. ", Tagesziel: " .. tostring(weather_day_k) .. " K")
end

st.last_weather_main = weather_main
st.last_weather_day_k = weather_day_k

-- smoothly track the weather target so daytime color never jumps
if st.weather_eff_day_k == nil or st.weather_eff_day_k == 0 then
  st.weather_eff_day_k = weather_day_k
elseif tick_event then
  local step = clamp(weather_day_k - st.weather_eff_day_k, -WEATHER_TRACK_STEP_KELVIN, WEATHER_TRACK_STEP_KELVIN)
  st.weather_eff_day_k = normalize_kelvin(st.weather_eff_day_k + step, weather_day_k)
end

local send_kelvin = nil
local force_send = false
local send_kelvin_flur = nil

local presence_flur_rising = presence_flur and (not st.prev_presence_flur)
local presence_wohn_rising = presence_wohn and (not st.prev_presence_wohn)
local presence_flur_falling = (not presence_flur) and st.prev_presence_flur
local presence_wohn_falling = (not presence_wohn) and st.prev_presence_wohn
local presence_atelier_rising = presence_atelier and (not st.prev_presence_atelier)
local presence_atelier_falling = (not presence_atelier) and st.prev_presence_atelier
local presence_falling = presence_flur_falling or presence_wohn_falling or presence_atelier_falling
local presence_trigger = presence_flur_rising or presence_wohn_rising or presence_atelier_rising
local bad_on_rising = bad_on and (not st.prev_bad_on)
local presence_lock_changed = (presence_unlocked ~= st.prev_presence_unlocked) and (not fresh_state)

-- Only an actual change of the scene number counts, not a repeated telegram of the same scene
local scene_number = parse_scene_number(in13)
local scene_trigger = scene_number ~= nil
  and scene_number ~= st.prev_scene
  and SCENE_TRIGGER_NUMBERS[scene_number] == true
  and (not fresh_state)
if scene_number ~= nil then
  st.prev_scene = scene_number
end

-- Any room in use; the refresh timer only runs while this is true
local any_room_active = presence_flur or presence_wohn or presence_atelier or bad_on
if not any_room_active then
  st.refresh_accum_s = 0
elseif tick_event then
  st.refresh_accum_s = st.refresh_accum_s + CALC_INTERVAL_SECONDS
end

if sunrise_active and sunset_active then
  tw_log("Konflikt: Sonnenaufgang und Sonnenuntergang gleichzeitig aktiv, normale Ausgabe ausgesetzt")
  if presence_lock_changed then
    if st.mode ~= "idle" and st.start_time_sod ~= nil then
      st.elapsed_s = (current_time_sod - st.start_time_sod) % DAY_SECONDS
    end
    local current_kelvin = current_kelvin_for_output(st)
    st.last_k = current_kelvin
    st.last_sent_k = current_kelvin
    BT:sendValue("out1", current_kelvin)
    BT:sendValue("out2", current_kelvin)
    tw_log("Sperrzustand geändert, aktueller Wert trotz Konflikt " .. tostring(current_kelvin) .. " K gesendet")
  end
  if bad_on_rising and not presence_lock_changed then
    local bad_kelvin = current_kelvin_for_output(st)
    st.last_k = bad_kelvin
    st.last_sent_k = bad_kelvin
    BT:sendValue("out1", bad_kelvin)
    tw_log("Bad eingeschaltet, globaler Wert trotz Konflikt zwangsweise " .. tostring(bad_kelvin) .. " K gesendet")
  elseif scene_trigger and not presence_lock_changed then
    local scene_kelvin = current_kelvin_for_output(st)
    st.last_k = scene_kelvin
    st.last_sent_k = scene_kelvin
    BT:sendValue("out1", scene_kelvin)
    tw_log("Szene " .. tostring(scene_number) .. ", globaler Wert trotz Konflikt zwangsweise " .. tostring(scene_kelvin) .. " K gesendet")
  end
  st.prev_presence_flur = presence_flur
  st.prev_presence_wohn = presence_wohn
  st.prev_presence_atelier = presence_atelier
  st.prev_bad_on = bad_on
  st.prev_presence_unlocked = presence_unlocked
  st.prev_second = current_second
  st.prev_sunrise_active = sunrise_active
  st.prev_sunset_active = sunset_active
  save_state(st, props)
  BT:saveProperties()
  BT:exit()
end

if fresh_state and st.mode == "idle" and (not sunrise_active) and (not sunset_active) then
  if st.day_phase == "" then
    if is_daytime(current_hour + current_minute / 60) then
      st.day_phase = "day"
    else
      st.day_phase = "night"
    end
  end
  local initial_kelvin = NIGHT_KELVIN
  if st.day_phase == "day" then
    initial_kelvin = st.weather_eff_day_k
  end
  send_kelvin = initial_kelvin
  force_send = true
  st.last_k = initial_kelvin
  tw_log("Initialisierung bei Deployment (" .. st.day_phase .. "), zentral " .. tostring(initial_kelvin) .. " K")
end

-- On the first run after deployment, an already active timer is the start
-- point for this script even if the persisted edge state is stale.
local sunrise_rising = sunrise_active and ((not st.prev_sunrise_active) or fresh_state)
local sunset_rising = sunset_active and ((not st.prev_sunset_active) or fresh_state)

if sunrise_rising then
  st.day_phase = "day"
  begin_ramp(st, "sunrise", duration_s, weather_main, st.weather_eff_day_k, current_time_sod)
elseif sunset_rising then
  st.day_phase = "night"
  if fresh_state then
    st.last_k = st.weather_eff_day_k
  end
  begin_ramp(st, "sunset", duration_s, weather_main, st.weather_eff_day_k, current_time_sod)
end

-- keep sunrise target tracking the smoothed weather day target
if st.mode == "sunrise" then
  st.target_k = st.weather_eff_day_k
end

if st.mode ~= "idle" and st.start_time_sod ~= nil then
  st.elapsed_s = (current_time_sod - st.start_time_sod) % DAY_SECONDS
end

if (not presence_falling) and st.mode ~= "idle" then
  local current_kelvin, progress = current_kelvin_for_state(st, st.elapsed_s)

  st.last_k = current_kelvin

  if presence_flur_rising then
    send_kelvin = current_kelvin
    send_kelvin_flur = current_kelvin
    force_send = true
    tw_log("Präsenz Flur, zentraler und Flur-Wert " .. tostring(current_kelvin) .. " K gesendet")
  elseif presence_wohn_rising then
    send_kelvin = current_kelvin
    force_send = true
    tw_log("Präsenz Wohnzimmer, zentraler Wert " .. tostring(current_kelvin) .. " K gesendet")
  elseif presence_atelier_rising then
    send_kelvin = current_kelvin
    force_send = true
    tw_log("Präsenz Atelier, zentraler Wert " .. tostring(current_kelvin) .. " K gesendet")
  elseif should_send_delta(st.last_sent_k, current_kelvin) then
    send_kelvin = current_kelvin
    tw_log("Zentral " .. tostring(current_kelvin) .. " K")
  end

  if progress >= 1 then
    send_kelvin = st.target_k
    force_send = true
    tw_log("Zentral " .. tostring(st.target_k) .. " K")
    finalize_ramp(st)
  end
elseif st.mode == "idle" and tick_event and (not presence_falling) and (not presence_trigger) then
  local target_idle_k = NIGHT_KELVIN
  if st.day_phase == "day" then
    target_idle_k = st.weather_eff_day_k
  end
  st.last_k = target_idle_k

  local refresh_due = any_room_active and st.refresh_accum_s >= REFRESH_INTERVAL_SECONDS
  if refresh_due then
    st.refresh_accum_s = 0
    send_kelvin = target_idle_k
    send_kelvin_flur = target_idle_k
    force_send = true
    tw_log("Idle Auffrischung (" .. st.day_phase .. "), zentral und Flur " .. tostring(target_idle_k) .. " K")
  elseif should_send_delta(st.last_sent_k, target_idle_k) then
    send_kelvin = target_idle_k
    tw_log("Idle Tick (" .. st.day_phase .. "), zentral " .. tostring(target_idle_k) .. " K")
  end
elseif presence_falling then
  tw_log("Präsenz AUS erkannt, keine Farbänderung")
elseif presence_trigger and st.mode == "idle" and RESEND_LAST_ON_PRESENCE_IDLE then
  local resend_kelvin = st.last_k
  if resend_kelvin == nil or resend_kelvin == 0 then
    resend_kelvin = st.last_sent_k
  end
  resend_kelvin = normalize_kelvin(resend_kelvin, NIGHT_KELVIN)

  if presence_flur_rising then
    send_kelvin_flur = resend_kelvin
    tw_log("Präsenz Flur ohne aktive Rampe, zentraler und Flur-letzter Wert " .. tostring(resend_kelvin) .. " K gesendet")
  elseif presence_wohn_rising then
    tw_log("Präsenz Wohnzimmer ohne aktive Rampe, zentraler letzter Wert " .. tostring(resend_kelvin) .. " K gesendet")
  elseif presence_atelier_rising then
    tw_log("Präsenz Atelier ohne aktive Rampe, zentraler letzter Wert " .. tostring(resend_kelvin) .. " K gesendet")
  end

  send_kelvin = resend_kelvin
  force_send = true
end

if bad_on_rising and not presence_lock_changed then
  send_kelvin = current_kelvin_for_output(st)
  st.last_k = send_kelvin
  force_send = true
  tw_log("Bad eingeschaltet, globaler Wert " .. tostring(send_kelvin) .. " K zwangsweise gesendet")
end

if scene_trigger and not presence_lock_changed then
  send_kelvin = current_kelvin_for_output(st)
  st.last_k = send_kelvin
  force_send = true
  tw_log("Szene " .. tostring(scene_number) .. ", globaler Wert " .. tostring(send_kelvin) .. " K zwangsweise gesendet")
end

if presence_lock_changed then
  send_kelvin = current_kelvin_for_output(st)
  send_kelvin_flur = send_kelvin
  st.last_k = send_kelvin
  force_send = true
  tw_log("Sperrzustand geändert, zentraler und Flur-Wert " .. tostring(send_kelvin) .. " K gesendet")
end

if send_kelvin ~= nil and ((not presence_falling) or bad_on_rising or scene_trigger or presence_lock_changed) then
  if force_send or should_send_delta(st.last_sent_k, send_kelvin) then
    BT:sendValue("out1", send_kelvin)
    st.last_sent_k = send_kelvin
  end
end

if send_kelvin_flur ~= nil and ((not presence_falling) or presence_lock_changed) then
  BT:sendValue("out2", send_kelvin_flur)
end

st.prev_presence_flur = presence_flur
st.prev_presence_wohn = presence_wohn
st.prev_presence_atelier = presence_atelier
st.prev_bad_on = bad_on
st.prev_presence_unlocked = presence_unlocked
st.prev_second = current_second
st.prev_sunrise_active = sunrise_active
st.prev_sunset_active = sunset_active

save_state(st, props)
BT:saveProperties()

end

tw_main()