require("user.secrets")

-- =============================================================================
-- SECTION 1 — MODULE TABLE
-- =============================================================================

-- Public module table — registered as a global so event scripts can call
-- sigenergy.Process()
local E = {}
sigenergy = E

-- =============================================================================
-- SECTION 2 — CONFIGURATION
-- =============================================================================

-- C-Bus network index that owns all Sigenergy user params (0 = first/only network).
local CBUS_NETWORK = 0

-- C-Bus Measurement Application (app 228) device ID for Sigenergy.
-- Must match the Device ID configured in the C-Bus project under
-- Applications → Measurement.  Channels 0–7 are used (see safeMeasure calls below).
local MEAS_DEVICE = 20

-- Name of the C-Bus user param used as a debug-logging toggle.
-- Set it to true/1 in the C-Bus project to enable verbose output.
local DEBUG_PARAM = "Debug Logging"

-- LogicMachine group address for each Modbus object polled from the Sigenergy
-- inverter.  These are the GAs you assign when configuring the Modbus TCP Master
-- slave in LogicMachine → Settings → Protocols → Modbus TCP Master.
-- Update every value to match your actual LM project configuration before deploying.
local GA = {
  -- Plant level (slave 247) — Sigenergy_Plant_Lite.json
  PV_POWER          = "1/100/0",   -- Photovoltaic Power        kW × 1000 (int32)
  GRID_POWER        = "1/100/1",   -- Grid Active Power         kW × 1000 (int32, +import/−export)
  BATTERY_POWER     = "1/100/2",   -- [ESS] Power               kW × 1000 (int32, +charge/−discharge)
  LOAD_POWER        = "1/100/3",   -- Total Load Power          kW × 1000 (int32)
  BATTERY_SOC       = "1/100/4",   -- [ESS] SOC                 % × 10    (uint16)
  BATTERY_SOH       = "1/100/5",   -- [ESS] SOH                 % × 10    (uint16)
  BATTERY_CAP       = "1/100/6",   -- [ESS] Rated Energy Capacity kWh × 100 (uint32)
  BATTERY_TEMP      = "1/100/7",   -- [ESS] Average Cell Temp   °C × 10   (int16)
  PV_DAILY          = "1/100/8",   -- PV Total Daily Generation kWh × 100 (uint32)
  TOTAL_IMPORT      = "1/100/9",   -- Total Imported Energy     kWh × 100 (uint32)
  TOTAL_EXPORT      = "1/100/10",  -- Total Exported Energy     kWh × 100 (uint32)
  TOTAL_CHARGE      = "1/100/11",  -- Total Charged Energy of ESS  kWh × 100
  TOTAL_DISCH       = "1/100/12",  -- Total Discharged Energy of ESS kWh × 100
  EMS_MODE          = "1/100/13",  -- EMS Work Mode             uint16 code
  GRID_STATUS       = "1/100/14",  -- On/Off Grid Status        uint16 code
  PLANT_STATE       = "1/100/15",  -- Plant Running State       uint16 bitmask
  ALARM1            = "1/100/16",  -- Merged Alarm 1            uint16
  ALARM2            = "1/100/17",  -- Merged Alarm 2            uint16

  -- Inverter level (slave 1–246) — Sigenergy_Inverter_Lite.json
  INV_BATT_SOC      = "1/200/0",   -- [ESS] Battery SOC         % × 10
  INV_BATT_SOH      = "1/200/1",   -- [ESS] Battery SOH         % × 10
  INV_BATT_TEMP     = "1/200/2",   -- [ESS] Average Cell Temp   °C × 10
  INV_BATT_POWER    = "1/200/3",   -- [ESS] Charge/Discharge Power kW × 1000
  INV_DAILY_CHARGE  = "1/200/4",   -- [ESS] Daily Charge Energy kWh × 100
  INV_DAILY_DISCH   = "1/200/5",   -- [ESS] Daily Discharge Energy kWh × 100
  INV_PV_POWER      = "1/200/6",   -- PV Power                  kW × 1000
  INV_PV_DAILY      = "1/200/7",   -- PV Daily Generation       kWh × 100
  INV_POWER         = "1/200/8",   -- Inverter Active Power     kW × 1000
  VOLTAGE_A         = "1/200/9",   -- Phase A Voltage           V × 100
  CURRENT_A         = "1/200/10",  -- Phase A Current           A × 100
  FREQ              = "1/200/11",  -- Grid Frequency            Hz × 100
  INV_ALARM1        = "1/200/12",  -- Inverter Alarm 1          uint16
  INV_ALARM2        = "1/200/13",  -- Inverter Alarm 2          uint16
}

-- Minimum PV power (W) below which self-consumption and solar fraction
-- are treated as nil (no solar active — avoids noisy division near zero).
local MIN_PV_POWER_FOR_RATIO_W = 50

-- =============================================================================
-- SECTION 3 — ID MAPS / LOOKUP TABLES
-- =============================================================================

-- EMS Work Mode code → human-readable label (Sigenergy Modbus Protocol §3.2)
local EMS_MODE_LABEL = {
  [0] = "Maximise Self Consumption",
  [1] = "Feed-in Priority",
  [2] = "Backup",
  [3] = "Charge from Grid",
  [4] = "Time-of-Use",
  [5] = "Peak Shaving",
}

-- On/Off Grid Status code → label
local GRID_STATUS_LABEL = {
  [0] = "On Grid",
  [1] = "Off Grid",
}

-- Plant Running State bitmask → labels
local PLANT_STATE_BITS = {
  [0x0001] = "Standby",
  [0x0002] = "Running",
  [0x0004] = "Fault",
  [0x0008] = "Maintenance",
}

-- =============================================================================
-- SECTION 4 — MODULE STATE
-- =============================================================================

local _missingParamWarned  = {}
local _missingObjectWarned = {}

-- =============================================================================
-- SECTION 5 — LOGGING HELPERS
-- =============================================================================

local function isDebuggingEnabled()
  local ok, val = pcall(GetUserParam, 0, DEBUG_PARAM)
  return ok and toboolean(val) or false
end

local function debuglog(str, dbg)
  if dbg then log(str) end
end

-- =============================================================================
-- SECTION 6 — C-BUS I/O HELPERS
-- =============================================================================

local function safeGetUserParam(network, name)
  local ok, val = pcall(GetUserParam, network, name)
  return ok and val or nil
end

local function safeSetUserParam(network, name, value, dbg)
  if value == nil then return end
  local ok = pcall(SetUserParam, network, name, value)
  if not ok then
    local key = tostring(network) .. ":" .. name
    if dbg or not _missingParamWarned[key] then
      log("SIGENERGY: UserParam '" .. name .. "' does not exist on network "
          .. tostring(network) .. " – skipping write")
      _missingParamWarned[key] = true
    end
  end
end

-- Write a C-Bus Measurement Application value (app 228).
-- Silently skips nil values; warns once per channel on error.
local MEAS_UNIT_WATTS   = 0x1B   -- Watts
local MEAS_UNIT_WH      = 0x1C   -- Watt-hours
local MEAS_UNIT_PERCENT = 0x1A   -- %

local function safeMeasure(channel, value, unitCode, dbg)
  if value == nil then return end
  local ok, err = pcall(SetCBusMeasurement,
                        CBUS_NETWORK, MEAS_DEVICE, channel, value, unitCode)
  if not ok then
    local key = "meas:" .. channel
    if dbg or not _missingParamWarned[key] then
      log("SIGENERGY: SetCBusMeasurement ch=" .. channel
          .. " — " .. tostring(err)
          .. " (add Device " .. MEAS_DEVICE .. " Ch " .. channel
          .. " to app 228 in C-Bus project)")
      _missingParamWarned[key] = true
    end
  end
end

-- Read a LogicMachine data object by GA string.
-- Returns nil (and warns once) if the object is missing or unset.
local function safeGetObject(ga, label, dbg)
  local ok, val = pcall(grp.getvalue, ga)
  if not ok or val == nil then
    if dbg or not _missingObjectWarned[ga] then
      log("SIGENERGY: LM object '" .. ga .. "' (" .. label
          .. ") not found — check Modbus TCP Master configuration in LogicMachine")
      _missingObjectWarned[ga] = true
    end
    return nil
  end
  return tonumber(val)
end

-- =============================================================================
-- SECTION 7 — UTILITY FUNCTIONS
-- =============================================================================

-- Safely divide a by b; returns nil if b is zero or either is nil.
local function safeDivide(a, b)
  if a == nil or b == nil or b == 0 then return nil end
  return a / b
end

-- Round a number to one decimal place.
local function round1(n)
  if n == nil then return nil end
  return math.floor(n * 10 + 0.5) / 10
end

-- Clamp n to [lo, hi].
local function clamp(n, lo, hi)
  if n == nil then return nil end
  return math.max(lo, math.min(hi, n))
end

-- Decode a bitmask integer against a bit→label table.
-- Returns a comma-separated string of active labels, or "None".
local function decodeBitmask(value, bitMap)
  if value == nil then return nil end
  local parts = {}
  local sortedBits = {}
  for bit in pairs(bitMap) do sortedBits[#sortedBits + 1] = bit end
  table.sort(sortedBits)
  for _, bit in ipairs(sortedBits) do
    if (math.floor(value) % (bit * 2)) >= bit then
      parts[#parts + 1] = bitMap[bit]
    end
  end
  return #parts > 0 and table.concat(parts, ", ") or "None"
end

-- Append a formatted two-column row to a lines table (for debug output).
local function debugRow(lines, label, value)
  lines[#lines + 1] = string.format("  %-34s %s", label, tostring(value))
end

-- =============================================================================
-- SECTION 8 — DERIVED VALUE FUNCTIONS
-- =============================================================================

-- Self-consumption %: fraction of PV generation consumed on-site (not exported).
-- Formula: (PV − max(0, GridExport)) / PV × 100
-- Grid export = −gridW when gridW is negative.  Clamped to [0, 100].
local function calcSelfConsumptionPct(pvW, gridW)
  if pvW == nil or pvW < MIN_PV_POWER_FOR_RATIO_W then return nil end
  local exportW = (gridW ~= nil) and math.max(0, -gridW) or 0
  local pct = safeDivide(pvW - exportW, pvW)
  if pct == nil then return nil end
  return round1(clamp(pct * 100, 0, 100))
end

-- Solar fraction %: fraction of total house load met by solar generation.
-- Formula: min(PV, Load) / Load × 100.  Clamped to [0, 100].
local function calcSolarFractionPct(pvW, loadW)
  if pvW == nil or loadW == nil or loadW < MIN_PV_POWER_FOR_RATIO_W then return nil end
  local pct = safeDivide(math.min(pvW, loadW), loadW)
  if pct == nil then return nil end
  return round1(clamp(pct * 100, 0, 100))
end

-- Net solar position (W): positive = solar surplus, negative = grid dependency.
-- Useful as an automation trigger — e.g. run loads when > 500 W surplus.
local function calcNetSolarW(pvW, loadW)
  if pvW == nil or loadW == nil then return nil end
  return math.floor(pvW - loadW)
end

-- Estimated remaining battery energy (kWh) from SOC and rated capacity.
local function calcBatteryRemainingKwh(socPct, ratedKwh)
  if socPct == nil or ratedKwh == nil then return nil end
  return round1((socPct / 100) * ratedKwh)
end

-- Battery power direction label.
local function calcBatteryDirection(batteryW)
  if batteryW == nil then return nil end
  if     batteryW >  50 then return "Charging"
  elseif batteryW < -50 then return "Discharging"
  else                        return "Idle" end
end

-- Grid power direction label.
local function calcGridDirection(gridW)
  if gridW == nil then return nil end
  if     gridW >  50 then return "Importing"
  elseif gridW < -50 then return "Exporting"
  else                     return "Balanced" end
end

-- Summarise active plant alarms.  Returns "None" when both words are zero.
local function calcAlarmText(alarm1, alarm2)
  local a1 = alarm1 or 0
  local a2 = alarm2 or 0
  if a1 == 0 and a2 == 0 then return "None" end
  return string.format("Alarm 0x%04X / 0x%04X", math.floor(a1), math.floor(a2))
end

-- =============================================================================
-- SECTION 9 — MODBUS OBJECT READER
-- =============================================================================

-- Read all LM Modbus objects and scale raw register integers to real-world values.
-- The LM Modbus module stores the raw register value (the integer on the wire).
-- Scaling follows value_multiplier from the register profile JSON:
--   kW fields: raw ÷ 1000 = kW → × 1000 = W  (net: identity — raw IS watts)
--   % fields:  raw ÷ 10   = %
--   kWh fields: raw ÷ 100 = kWh
--   °C fields:  raw ÷ 10  = °C
--   V fields:   raw ÷ 100 = V
--   A fields:   raw ÷ 100 = A
--   Hz fields:  raw ÷ 100 = Hz
local function readObjects(dbg)
  local function get(gaKey, label) return safeGetObject(GA[gaKey], label, dbg) end
  local function kw(gaKey, label)  -- raw int32 in kW×1000 → W
    local r = get(gaKey, label)
    return r ~= nil and (r / 1000 * 1000) or nil   -- ÷1000 kW, ×1000 W = identity
  end
  local function pct(gaKey, label)   local r = get(gaKey, label); return r ~= nil and r / 10   or nil end
  local function kwh(gaKey, label)   local r = get(gaKey, label); return r ~= nil and r / 100  or nil end
  local function degc(gaKey, label)  local r = get(gaKey, label); return r ~= nil and r / 10   or nil end
  local function volt(gaKey, label)  local r = get(gaKey, label); return r ~= nil and r / 100  or nil end
  local function amp(gaKey, label)   local r = get(gaKey, label); return r ~= nil and r / 100  or nil end
  local function hz(gaKey, label)    local r = get(gaKey, label); return r ~= nil and r / 100  or nil end

  return {
    -- Plant power flows (W — signed: positive = generation/import/charge)
    pvPowerW       = kw  ("PV_POWER",       "Photovoltaic Power"),
    gridPowerW     = kw  ("GRID_POWER",      "Grid Active Power"),
    batteryPowerW  = kw  ("BATTERY_POWER",   "[ESS] Power"),
    loadPowerW     = kw  ("LOAD_POWER",      "Total Load Power"),

    -- Battery state
    batterySOC     = pct ("BATTERY_SOC",     "[ESS] SOC"),
    batterySOH     = pct ("BATTERY_SOH",     "[ESS] SOH"),
    batteryTempC   = degc("BATTERY_TEMP",    "[ESS] Avg Cell Temp"),
    batteryCapKwh  = kwh ("BATTERY_CAP",     "[ESS] Rated Energy Capacity"),

    -- Energy totals
    pvDailyKwh     = kwh ("PV_DAILY",        "PV Total Daily Generation"),
    totalImportKwh = kwh ("TOTAL_IMPORT",    "Total Imported Energy"),
    totalExportKwh = kwh ("TOTAL_EXPORT",    "Total Exported Energy"),
    totalChargeKwh = kwh ("TOTAL_CHARGE",    "Total Charged Energy of ESS"),
    totalDischKwh  = kwh ("TOTAL_DISCH",     "Total Discharged Energy of ESS"),

    -- Status codes (raw integers — decoded to labels in MapValues)
    emsMode        = get ("EMS_MODE",        "EMS Work Mode"),
    gridStatus     = get ("GRID_STATUS",     "On/Off Grid Status"),
    plantState     = get ("PLANT_STATE",     "Plant Running State"),
    alarm1         = get ("ALARM1",          "Merged Alarm 1"),
    alarm2         = get ("ALARM2",          "Merged Alarm 2"),

    -- Inverter-level detail
    invBattSOC     = pct ("INV_BATT_SOC",    "Inv [ESS] Battery SOC"),
    invBattSOH     = pct ("INV_BATT_SOH",    "Inv [ESS] Battery SOH"),
    invBattTempC   = degc("INV_BATT_TEMP",   "Inv [ESS] Avg Cell Temp"),
    invBattPowerW  = kw  ("INV_BATT_POWER",  "Inv [ESS] Charge/Discharge Power"),
    invDailyChargeKwh = kwh("INV_DAILY_CHARGE", "Inv Daily Charge Energy"),
    invDailyDischKwh  = kwh("INV_DAILY_DISCH",  "Inv Daily Discharge Energy"),
    invPvPowerW    = kw  ("INV_PV_POWER",    "Inv PV Power"),
    invPvDailyKwh  = kwh ("INV_PV_DAILY",    "Inv PV Daily Generation"),
    invPowerW      = kw  ("INV_POWER",       "Inverter Active Power"),
    voltageV       = volt("VOLTAGE_A",       "Phase A Voltage"),
    currentA       = amp ("CURRENT_A",       "Phase A Current"),
    freqHz         = hz  ("FREQ",            "Grid Frequency"),
    invAlarm1      = get ("INV_ALARM1",      "Inverter Alarm 1"),
    invAlarm2      = get ("INV_ALARM2",      "Inverter Alarm 2"),
  }
end

-- =============================================================================
-- SECTION 10 — VALUE MAPPER
-- =============================================================================

-- Translate the raw scaled readings into all UserParam values, computing
-- derived values and decoding status codes into labels.
local function mapValues(r)
  local v = {}

  -- Pass-through scaled readings
  v.pvPowerW       = r.pvPowerW
  v.gridPowerW     = r.gridPowerW
  v.batteryPowerW  = r.batteryPowerW
  v.loadPowerW     = r.loadPowerW
  v.batterySOC     = r.batterySOC
  v.batterySOH     = r.batterySOH
  v.batteryTempC   = r.batteryTempC
  v.batteryCapKwh  = r.batteryCapKwh
  v.pvDailyKwh     = r.pvDailyKwh
  v.totalImportKwh = r.totalImportKwh
  v.totalExportKwh = r.totalExportKwh
  v.totalChargeKwh = r.totalChargeKwh
  v.totalDischKwh  = r.totalDischKwh
  v.voltageV       = r.voltageV
  v.currentA       = r.currentA
  v.freqHz         = r.freqHz
  v.invDailyChargeKwh = r.invDailyChargeKwh
  v.invDailyDischKwh  = r.invDailyDischKwh
  v.invPvDailyKwh     = r.invPvDailyKwh

  -- Decoded status labels
  local emsModeCode  = r.emsMode  ~= nil and math.floor(r.emsMode)  or nil
  local gridStatCode = r.gridStatus ~= nil and math.floor(r.gridStatus) or nil
  v.emsModeLabel    = EMS_MODE_LABEL[emsModeCode]
                      or (emsModeCode  ~= nil and ("Mode " .. emsModeCode)  or nil)
  v.gridStatusLabel = GRID_STATUS_LABEL[gridStatCode]
                      or (gridStatCode ~= nil and ("Status " .. gridStatCode) or nil)
  v.plantStateLabel = r.plantState ~= nil
                      and decodeBitmask(math.floor(r.plantState), PLANT_STATE_BITS) or nil
  v.alarmText       = calcAlarmText(r.alarm1, r.alarm2)
  v.invAlarmText    = calcAlarmText(r.invAlarm1, r.invAlarm2)

  -- Derived values
  v.netSolarW             = calcNetSolarW(r.pvPowerW, r.loadPowerW)
  v.batteryRemainingKwh   = calcBatteryRemainingKwh(r.batterySOC, r.batteryCapKwh)
  v.batteryDirection      = calcBatteryDirection(r.batteryPowerW)
  v.gridDirection         = calcGridDirection(r.gridPowerW)
  v.selfConsumptionPct    = calcSelfConsumptionPct(r.pvPowerW, r.gridPowerW)
  v.solarFractionPct      = calcSolarFractionPct(r.pvPowerW, r.loadPowerW)

  return v
end

-- =============================================================================
-- SECTION 11 — PROCESS (event entry point)
-- =============================================================================

-- Called by event scripts whenever a trigger GA updates.
-- Reads all current LM Modbus objects, computes derived values, and writes
-- UserParams + Measurement Application channels.
function E.Process()
  local dbg     = isDebuggingEnabled()   -- cached once; passed to all helpers
  local nowtext = os.date("%d %b %Y, %H:%M")

  local raw  = readObjects(dbg)
  local vals = mapValues(raw)

  -- ── UserParam writes ───────────────────────────────────────────────────────
  -- Power flows
  safeSetUserParam(CBUS_NETWORK, "Solar_PV_Power_W",          vals.pvPowerW,           dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Battery_Power_W",     vals.batteryPowerW,      dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Grid_Power_W",        vals.gridPowerW,         dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Load_Power_W",        vals.loadPowerW,         dbg)

  -- Battery state
  safeSetUserParam(CBUS_NETWORK, "Solar_Battery_SOC",         vals.batterySOC,         dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Battery_SOH",         vals.batterySOH,         dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Battery_Temp_C",      vals.batteryTempC,       dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Battery_Cap_kWh",     vals.batteryCapKwh,      dbg)

  -- Energy totals
  safeSetUserParam(CBUS_NETWORK, "Solar_PV_Daily_kWh",        vals.pvDailyKwh,         dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Total_Import_kWh",    vals.totalImportKwh,     dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Total_Export_kWh",    vals.totalExportKwh,     dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Total_Charge_kWh",    vals.totalChargeKwh,     dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Total_Disch_kWh",     vals.totalDischKwh,      dbg)

  -- Inverter detail
  safeSetUserParam(CBUS_NETWORK, "Solar_Voltage_V",           vals.voltageV,           dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Current_A",           vals.currentA,           dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Frequency_Hz",        vals.freqHz,             dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Daily_Charge_kWh",    vals.invDailyChargeKwh,  dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Daily_Disch_kWh",     vals.invDailyDischKwh,   dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Inv_PV_Daily_kWh",    vals.invPvDailyKwh,      dbg)

  -- Status labels
  safeSetUserParam(CBUS_NETWORK, "Solar_EMS_Mode",            vals.emsModeLabel,       dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_OnGrid",              vals.gridStatusLabel,    dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Plant_State",         vals.plantStateLabel,    dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Alarm",               vals.alarmText,          dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Inv_Alarm",           vals.invAlarmText,       dbg)

  -- Derived values
  safeSetUserParam(CBUS_NETWORK, "Solar_Net_Solar_W",         vals.netSolarW,          dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Battery_Remaining_kWh", vals.batteryRemainingKwh, dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Battery_Direction",   vals.batteryDirection,   dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_Grid_Direction",      vals.gridDirection,      dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_SelfConsumption_Pct", vals.selfConsumptionPct, dbg)
  safeSetUserParam(CBUS_NETWORK, "Solar_SolarFraction_Pct",   vals.solarFractionPct,   dbg)

  -- Timestamp
  safeSetUserParam(CBUS_NETWORK, "Solar_LastUpdated",         nowtext,                 dbg)

  -- ── Measurement Application writes (app 228, Device MEAS_DEVICE) ──────────
  -- Ch 0: PV Power (W)
  safeMeasure(0, vals.pvPowerW,              MEAS_UNIT_WATTS,   dbg)
  -- Ch 1: Battery Power (W) — positive = charging, negative = discharging
  safeMeasure(1, vals.batteryPowerW,         MEAS_UNIT_WATTS,   dbg)
  -- Ch 2: Grid Power (W) — positive = importing, negative = exporting
  safeMeasure(2, vals.gridPowerW,            MEAS_UNIT_WATTS,   dbg)
  -- Ch 3: House Load Power (W)
  safeMeasure(3, vals.loadPowerW,            MEAS_UNIT_WATTS,   dbg)
  -- Ch 4: Battery SOC (%)
  safeMeasure(4, vals.batterySOC,            MEAS_UNIT_PERCENT, dbg)
  -- Ch 5: Battery SOH (%)
  safeMeasure(5, vals.batterySOH,            MEAS_UNIT_PERCENT, dbg)
  -- Ch 6: PV Daily Generation (Wh — Measurement App uses Wh; profile stores kWh)
  safeMeasure(6, vals.pvDailyKwh ~= nil and (vals.pvDailyKwh * 1000) or nil,
                                             MEAS_UNIT_WH,      dbg)
  -- Ch 7: Self-Consumption (%)
  safeMeasure(7, vals.selfConsumptionPct,    MEAS_UNIT_PERCENT, dbg)

  -- ── Debug table ────────────────────────────────────────────────────────────
  if dbg then
    local SEP   = string.rep("-", 46)
    local lines = {
      "SIGENERGY values @ " .. nowtext, SEP,
      string.format("  %-34s %s", "Parameter", "Value"), SEP,
      "  --- Power Flows ---",
    }
    debugRow(lines, "PV Power (W)",                vals.pvPowerW)
    debugRow(lines, "Battery Power (W)",           vals.batteryPowerW)
    debugRow(lines, "Grid Power (W)",              vals.gridPowerW)
    debugRow(lines, "Load Power (W)",              vals.loadPowerW)
    debugRow(lines, "Net Solar (W)",               vals.netSolarW)
    lines[#lines + 1] = "  --- Battery ---"
    debugRow(lines, "Battery SOC (%)",             vals.batterySOC)
    debugRow(lines, "Battery SOH (%)",             vals.batterySOH)
    debugRow(lines, "Battery Temp (°C)",           vals.batteryTempC)
    debugRow(lines, "Battery Direction",           vals.batteryDirection)
    debugRow(lines, "Battery Remaining (kWh)",     vals.batteryRemainingKwh)
    debugRow(lines, "Battery Capacity (kWh)",      vals.batteryCapKwh)
    lines[#lines + 1] = "  --- Energy Totals ---"
    debugRow(lines, "PV Daily (kWh)",              vals.pvDailyKwh)
    debugRow(lines, "Daily Charge (kWh)",          vals.invDailyChargeKwh)
    debugRow(lines, "Daily Discharge (kWh)",       vals.invDailyDischKwh)
    debugRow(lines, "Total Import (kWh)",          vals.totalImportKwh)
    debugRow(lines, "Total Export (kWh)",          vals.totalExportKwh)
    debugRow(lines, "Total Charged (kWh)",         vals.totalChargeKwh)
    debugRow(lines, "Total Discharged (kWh)",      vals.totalDischKwh)
    lines[#lines + 1] = "  --- Inverter Detail ---"
    debugRow(lines, "Phase A Voltage (V)",         vals.voltageV)
    debugRow(lines, "Phase A Current (A)",         vals.currentA)
    debugRow(lines, "Grid Frequency (Hz)",         vals.freqHz)
    debugRow(lines, "Inverter PV Daily (kWh)",     vals.invPvDailyKwh)
    lines[#lines + 1] = "  --- Status ---"
    debugRow(lines, "EMS Mode",                    vals.emsModeLabel)
    debugRow(lines, "Grid Status",                 vals.gridStatusLabel)
    debugRow(lines, "Plant State",                 vals.plantStateLabel)
    debugRow(lines, "Plant Alarm",                 vals.alarmText)
    debugRow(lines, "Inverter Alarm",              vals.invAlarmText)
    lines[#lines + 1] = "  --- Derived ---"
    debugRow(lines, "Grid Direction",              vals.gridDirection)
    debugRow(lines, "Self-Consumption (%)",        vals.selfConsumptionPct)
    debugRow(lines, "Solar Fraction (%)",          vals.solarFractionPct)
    lines[#lines + 1] = SEP
    log(table.concat(lines, "\n"))
  end
end
