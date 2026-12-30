-- =============================================================================
-- user_library_sigenergy.lua  (User Library "sigenergy")
-- Version 3.1.0 (2026-12-30). Change-only writes: a User Parameter is written only when its value changed (each write is a bus event). See README "What this library does".
--
-- Purpose: only the values LogicMachine cannot provide natively. Every input is
-- a native object bound to a Sigenergy register by the Modbus module (2.0.0
-- profiles: floats in real units). This library never reads Modbus itself and
-- never writes a name a Modbus object is bound to.
--
-- Writes (User Parameters, network 0):
--   Solar_GridImport_Today_kWh  Solar_GridExport_Today_kWh   (lifetime minus a midnight baseline)
--   Solar_SelfSufficiency_Pct   Solar_SelfConsumption_Pct    (from today's energy)
--   Solar_Battery_TimeLeft_h                                  (energy available / discharge power)
--   Solar_Battery_Direction     Solar_Grid_Direction          (words, 50 W dead band)
--   Solar_PV_Month_kWh  Solar_Load_Month_kWh  Solar_GridImport_Month_kWh  Solar_GridExport_Month_kWh
--   Solar_LastUpdated
-- and app 228 device 20 channel 7 (self-consumption, the one derived Measurement value).
--
-- Triggered by script_event_power.lua and script_event_battery.lua, which both
-- call sigenergy.Process().
-- Platform: C-Bus 5500AC (LogicMachine), LuaJIT 5.1
-- =============================================================================

local E = {}
sigenergy = E

-- =============================================================================
-- CONFIGURATION
-- =============================================================================

local CBUS_NETWORK = 0                 -- network that owns the User Parameters
local MEAS_DEVICE  = 20                -- app 228 device for channel 7
local DEBUG_PARAM  = "Debug Logging"   -- User Parameter: true logs a value table

-- Native inputs: User Parameters bound to the Sigenergy registers (2.0.0 profiles).
-- Values are real-world: power in kW, energy in kWh, SOC in %.
local IN = {
  PV_KW        = "Solar_PV_Power_kW",          -- 30035
  LOAD_KW      = "Solar_Load_Power_kW",        -- 30284
  GRID_KW      = "Solar_Grid_Power_kW",        -- 30005 (+ import / - export)
  BATT_KW      = "Solar_Battery_Power_kW",     -- 30037 (+ charge / - discharge)
  BATT_AVAIL   = "Solar_Battery_Avail_kWh",    -- 30066 (energy available to discharge)
  PV_TODAY     = "Solar_PV_Daily_kWh",         -- 30272
  LOAD_TODAY   = "Solar_Load_Daily_kWh",       -- 30092
  IMPORT_TOTAL = "Solar_TotalImport_kWh",      -- 30216 (lifetime, U64)
  EXPORT_TOTAL = "Solar_TotalExport_kWh",      -- 30220 (lifetime, U64)
}

-- Below this power (W) the direction words read Idle / Balanced.
local DEAD_BAND_W = 50

-- storage keys (persist across restarts)
local K_DAY  = "sigenergy_day"          -- "YYYY-MM-DD" the baselines belong to
local K_IMP0 = "sigenergy_imp0"         -- lifetime import at midnight
local K_EXP0 = "sigenergy_exp0"         -- lifetime export at midnight
local K_MON  = "sigenergy_month"        -- "YYYY-MM" the month totals belong to
local K_MSUM = "sigenergy_month_sum"    -- {pv=, load=, imp=, exp=}: completed days this month
local K_LAST = "sigenergy_last_day"     -- {pv=, load=, imp=, exp=}: the latest values seen today

-- =============================================================================
-- STATE AND LOGGING
-- =============================================================================

local _warned = {}

local function isDebuggingEnabled()
  local ok, val = pcall(GetUserParam, CBUS_NETWORK, DEBUG_PARAM)
  return ok and toboolean(val) or false
end

local function warnOnce(key, msg, dbg)
  if dbg or not _warned[key] then
    log("SIGENERGY: " .. msg)
    _warned[key] = true
  end
end

-- =============================================================================
-- C-BUS I/O
-- =============================================================================

local function readParam(name, dbg)
  local ok, val = pcall(GetUserParam, CBUS_NETWORK, name)
  local n = ok and tonumber(val) or nil
  if n == nil then warnOnce("r:" .. name, "UserParam '" .. name .. "' has no value - check the Modbus binding", dbg) end
  return n
end

-- Change-only write support (2026-12-30): a write that would not change the value is skipped. Every write is a bus event and can fire
-- event scripts, and most derived values do not change between triggers.
local function sameValue(a, b)
  if a == nil or b == nil then return false end
  if a == true then a = 1 elseif a == false then a = 0 end
  if b == true then b = 1 elseif b == false then b = 0 end
  local na, nb = tonumber(a), tonumber(b)
  if na and nb then return math.abs(na - nb) < 0.0005 end
  return tostring(a) == tostring(b)
end

local function writeParam(name, value, dbg)
  if value == nil then return end
  local okr, cur = pcall(GetUserParam, CBUS_NETWORK, name)
  if okr and cur ~= nil and sameValue(cur, value) then return end
  local ok = pcall(SetUserParam, CBUS_NETWORK, name, value)
  if not ok then warnOnce("w:" .. name, "UserParam '" .. name .. "' does not exist - skipping write", dbg) end
end

local MEAS_UNIT_PERCENT = 0x1A

local function measure(channel, value, dbg)
  if value == nil then return end
  local ok, err = pcall(SetCBusMeasurement, CBUS_NETWORK, MEAS_DEVICE, channel, value, MEAS_UNIT_PERCENT)
  if not ok then
    warnOnce("m:" .. channel, "SetCBusMeasurement ch=" .. channel .. " - " .. tostring(err)
      .. " (add Device " .. MEAS_DEVICE .. " Ch " .. channel .. " to app 228)", dbg)
  end
end

-- =============================================================================
-- DERIVED VALUES (pure functions, tested offline)
-- =============================================================================

local function round(n, d)
  if n == nil then return nil end
  local m = 10 ^ (d or 0)
  return math.floor(n * m + 0.5) / m
end

local function clamp(n, lo, hi) return math.max(lo, math.min(hi, n)) end

-- Today's amount from a lifetime counter and its midnight baseline. A counter that went backwards
-- (inverter reset) returns nil, and the caller takes a new baseline.
function E.sinceBaseline(total, base)
  if total == nil or base == nil then return nil end
  if total < base then return nil end
  return total - base
end

-- Self-sufficiency today: share of today's load not bought from the grid.
function E.selfSufficiency(loadToday, importToday)
  if loadToday == nil or importToday == nil or loadToday <= 0 then return nil end
  return round(clamp((1 - importToday / loadToday) * 100, 0, 100), 0)
end

-- Self-consumption today: share of today's PV used on site.
function E.selfConsumption(pvToday, exportToday)
  if pvToday == nil or exportToday == nil or pvToday <= 0 then return nil end
  return round(clamp((pvToday - exportToday) / pvToday * 100, 0, 100), 0)
end

-- Hours left at the present discharge rate; 0 when the battery is not discharging.
function E.timeLeft(availKwh, battKw)
  if availKwh == nil or battKw == nil then return nil end
  if battKw >= -DEAD_BAND_W / 1000 then return 0 end
  return round(availKwh / -battKw, 1)
end

function E.batteryDirection(battKw)
  if battKw == nil then return nil end
  local w = battKw * 1000
  if w > DEAD_BAND_W then return "Charging" elseif w < -DEAD_BAND_W then return "Discharging" end
  return "Idle"
end

function E.gridDirection(gridKw)
  if gridKw == nil then return nil end
  local w = gridKw * 1000
  if w > DEAD_BAND_W then return "Importing" elseif w < -DEAD_BAND_W then return "Exporting" end
  return "Balanced"
end

-- Roll the day and month. `st` is storage-like (get/set). `now` = {day="YYYY-MM-DD", month="YYYY-MM"}.
-- `v` = today's values {pv=, load=, impTotal=, expTotal=}. Returns today's import and export and the month
-- sums (completed days plus today), and updates storage. Pure apart from `st`.
function E.roll(st, now, v)
  local day, mon = st.get(K_DAY), st.get(K_MON)
  local msum = st.get(K_MSUM) or { pv = 0, load = 0, imp = 0, exp = 0 }
  local last = st.get(K_LAST)

  if day ~= now.day then
    -- a new day: the last values seen yesterday are yesterday's totals; add them to the month they belong to
    if day ~= nil and last ~= nil and mon == string.sub(day, 1, 7) then
      msum = { pv = msum.pv + (last.pv or 0), load = msum.load + (last.load or 0),
               imp = msum.imp + (last.imp or 0), exp = msum.exp + (last.exp or 0) }
    end
    st.set(K_DAY, now.day)
    st.set(K_IMP0, v.impTotal)
    st.set(K_EXP0, v.expTotal)
  end
  if mon ~= now.month then
    msum = { pv = 0, load = 0, imp = 0, exp = 0 }
    st.set(K_MON, now.month)
  end

  local imp0, exp0 = st.get(K_IMP0), st.get(K_EXP0)
  if imp0 == nil and v.impTotal ~= nil then imp0 = v.impTotal; st.set(K_IMP0, imp0) end
  if exp0 == nil and v.expTotal ~= nil then exp0 = v.expTotal; st.set(K_EXP0, exp0) end
  local imp = E.sinceBaseline(v.impTotal, imp0)
  local exp = E.sinceBaseline(v.expTotal, exp0)
  if imp == nil and v.impTotal ~= nil then st.set(K_IMP0, v.impTotal); imp = 0 end   -- counter reset: start again
  if exp == nil and v.expTotal ~= nil then st.set(K_EXP0, v.expTotal); exp = 0 end

  st.set(K_LAST, { pv = v.pv, load = v.load, imp = imp, exp = exp })
  st.set(K_MSUM, msum)
  local function add(a, b) if b == nil then return nil end return (a or 0) + b end
  return {
    impToday = imp, expToday = exp,
    pvMonth = add(msum.pv, v.pv), loadMonth = add(msum.load, v.load),
    impMonth = add(msum.imp, imp), expMonth = add(msum.exp, exp),
  }
end

-- =============================================================================
-- PROCESS (event entry point)
-- =============================================================================

local STORE = { get = function(k) return storage.get(k) end, set = function(k, v) storage.set(k, v) end }

function E.Process()
  local dbg = isDebuggingEnabled()

  local pvKw   = readParam(IN.PV_KW, dbg)
  local loadKw = readParam(IN.LOAD_KW, dbg)
  local gridKw = readParam(IN.GRID_KW, dbg)
  local battKw = readParam(IN.BATT_KW, dbg)
  local avail  = readParam(IN.BATT_AVAIL, dbg)
  local pvDay  = readParam(IN.PV_TODAY, dbg)
  local ldDay  = readParam(IN.LOAD_TODAY, dbg)
  local impTot = readParam(IN.IMPORT_TOTAL, dbg)
  local expTot = readParam(IN.EXPORT_TOTAL, dbg)

  local r = E.roll(STORE, { day = os.date("%Y-%m-%d"), month = os.date("%Y-%m") },
                   { pv = pvDay, load = ldDay, impTotal = impTot, expTotal = expTot })

  local selfSuff = E.selfSufficiency(ldDay, r.impToday)
  local selfCons = E.selfConsumption(pvDay, r.expToday)

  writeParam("Solar_GridImport_Today_kWh", round(r.impToday, 2), dbg)
  writeParam("Solar_GridExport_Today_kWh", round(r.expToday, 2), dbg)
  writeParam("Solar_SelfSufficiency_Pct", selfSuff, dbg)
  writeParam("Solar_SelfConsumption_Pct", selfCons, dbg)
  writeParam("Solar_Battery_TimeLeft_h", E.timeLeft(avail, battKw), dbg)
  writeParam("Solar_Battery_Direction", E.batteryDirection(battKw), dbg)
  writeParam("Solar_Grid_Direction", E.gridDirection(gridKw), dbg)
  writeParam("Solar_PV_Month_kWh", round(r.pvMonth, 1), dbg)
  writeParam("Solar_Load_Month_kWh", round(r.loadMonth, 1), dbg)
  writeParam("Solar_GridImport_Month_kWh", round(r.impMonth, 1), dbg)
  writeParam("Solar_GridExport_Month_kWh", round(r.expMonth, 1), dbg)
  writeParam("Solar_LastUpdated", os.date("%d %b %Y, %H:%M"), dbg)

  measure(7, selfCons, dbg)   -- app 228 device 20 channel 7

  if dbg then
    log(string.format("SIGENERGY: pv %s load %s kW, import %s / export %s kWh today, self-sufficient %s%%, self-consumed %s%%, battery %s, grid %s",
      tostring(pvKw), tostring(loadKw), tostring(r.impToday), tostring(r.expToday), tostring(selfSuff), tostring(selfCons),
      tostring(E.batteryDirection(battKw)), tostring(E.gridDirection(gridKw))))
  end
end

return E
