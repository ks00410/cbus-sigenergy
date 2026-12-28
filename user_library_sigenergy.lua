-- =============================================================================
-- user_library_sigenergy.lua  (User Library "sigenergy")
-- Version 2.0.0 (2026-12-29): trimmed. See README "What this library does".
--
-- Purpose: only values LogicMachine cannot provide natively.
--   * Derived values: self-consumption %, solar fraction %, net solar W,
--     battery remaining kWh, battery and grid direction words, timestamp.
--   * App 228 channel 7 (self-consumption), the one Measurement value that is derived.
--
-- Not done here (v2.0.0): no scaling and no copying of Modbus values, including the
-- Measurement channels for raw values (bind those natively in the Modbus mapping). The
-- Sigenergy 2.0.0 profiles make the LogicMachine objects real-world floats
-- (kW, %, kWh), so C-Bus User Parameters are bound to those objects directly.
-- This library writes only names that no Modbus object is bound to.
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
local MEAS_DEVICE  = 20                -- app 228 device id (see README)
local DEBUG_PARAM  = "Debug Logging"   -- User Parameter: true enables the log table

-- LogicMachine data objects bound to the Sigenergy Modbus profile (2.0.0).
-- Values are real-world: power in kW, energy in kWh, SOC and SOH in %.
-- Update the group addresses to match your LogicMachine Modbus configuration.
local GA = {
  PV_POWER        = "1/100/0",   -- Photovoltaic Power (kW)
  GRID_POWER      = "1/100/1",   -- Grid Active Power (kW, +import / -export)
  BATTERY_POWER   = "1/100/2",   -- [ESS] Power (kW, +charge / -discharge)
  LOAD_POWER      = "1/100/3",   -- Total Load Power (kW)
  BATTERY_SOC     = "1/100/4",   -- [ESS] SOC (%)
  BATTERY_SOH     = "1/100/5",   -- [ESS] SOH (%)
  BATTERY_CAP     = "1/100/6",   -- [ESS] Rated Energy Capacity (kWh)
  PV_DAILY        = "1/100/8",   -- PV Total Daily Generation (kWh)
}

-- Below this PV or load (W) the ratios are meaningless and are reported as nil.
local MIN_PV_POWER_FOR_RATIO_W = 50

-- =============================================================================
-- STATE AND LOGGING
-- =============================================================================

local _missingParamWarned  = {}
local _missingObjectWarned = {}

local function isDebuggingEnabled()
  local ok, val = pcall(GetUserParam, CBUS_NETWORK, DEBUG_PARAM)
  return ok and toboolean(val) or false
end

-- =============================================================================
-- C-BUS I/O
-- =============================================================================

local function safeSetUserParam(name, value, dbg)
  if value == nil then return end
  local ok = pcall(SetUserParam, CBUS_NETWORK, name, value)
  if not ok then
    local key = name
    if dbg or not _missingParamWarned[key] then
      log("SIGENERGY: UserParam '" .. name .. "' does not exist on network "
          .. CBUS_NETWORK .. " - skipping write")
      _missingParamWarned[key] = true
    end
  end
end

-- Measurement Application units (app 228)
local MEAS_UNIT_PERCENT = 0x1A

local function safeMeasure(channel, value, unitCode, dbg)
  if value == nil then return end
  local ok, err = pcall(SetCBusMeasurement, CBUS_NETWORK, MEAS_DEVICE, channel, value, unitCode)
  if not ok then
    local key = "meas:" .. channel
    if dbg or not _missingParamWarned[key] then
      log("SIGENERGY: SetCBusMeasurement ch=" .. channel .. " - " .. tostring(err)
          .. " (add Device " .. MEAS_DEVICE .. " Ch " .. channel .. " to app 228)")
      _missingParamWarned[key] = true
    end
  end
end

-- Read a LogicMachine data object. Returns nil (warning once) if missing.
local function readObject(gaKey, label, dbg)
  local ga = GA[gaKey]
  local ok, val = pcall(grp.getvalue, ga)
  if not ok or val == nil then
    if dbg or not _missingObjectWarned[ga] then
      log("SIGENERGY: LM object '" .. ga .. "' (" .. label .. ") not found - check the Modbus TCP Master configuration")
      _missingObjectWarned[ga] = true
    end
    return nil
  end
  return tonumber(val)
end

-- =============================================================================
-- DERIVED VALUES
-- =============================================================================

local function round1(n)
  if n == nil then return nil end
  return math.floor(n * 10 + 0.5) / 10
end

local function clamp(n, lo, hi)
  return math.max(lo, math.min(hi, n))
end

-- Self-consumption %: share of PV used on site, i.e. (PV - export) / PV.
local function calcSelfConsumptionPct(pvW, gridW)
  if pvW == nil or pvW < MIN_PV_POWER_FOR_RATIO_W then return nil end
  local exportW = (gridW ~= nil) and math.max(0, -gridW) or 0
  return round1(clamp((pvW - exportW) / pvW * 100, 0, 100))
end

-- Solar fraction %: share of load met by solar, i.e. min(PV, load) / load.
local function calcSolarFractionPct(pvW, loadW)
  if pvW == nil or loadW == nil or loadW < MIN_PV_POWER_FOR_RATIO_W then return nil end
  return round1(clamp(math.min(pvW, loadW) / loadW * 100, 0, 100))
end

-- Net solar W: positive = surplus, negative = grid dependency.
local function calcNetSolarW(pvW, loadW)
  if pvW == nil or loadW == nil then return nil end
  return math.floor(pvW - loadW)
end

-- Remaining battery energy (kWh) from SOC and rated capacity.
local function calcBatteryRemainingKwh(socPct, ratedKwh)
  if socPct == nil or ratedKwh == nil then return nil end
  return round1(socPct / 100 * ratedKwh)
end

local function calcBatteryDirection(batteryW)
  if batteryW == nil then return nil end
  if     batteryW >  50 then return "Charging"
  elseif batteryW < -50 then return "Discharging"
  else                       return "Idle" end
end

local function calcGridDirection(gridW)
  if gridW == nil then return nil end
  if     gridW >  50 then return "Importing"
  elseif gridW < -50 then return "Exporting"
  else                    return "Balanced" end
end

-- =============================================================================
-- PROCESS (event entry point)
-- =============================================================================

function E.Process()
  local dbg = isDebuggingEnabled()
  local nowtext = os.date("%d %b %Y, %H:%M")

  -- Objects hold kW; the derived values and the app 228 channels use W.
  local function kwToW(v) return v ~= nil and v * 1000 or nil end
  local pvW   = kwToW(readObject("PV_POWER",      "Photovoltaic Power", dbg))
  local gridW = kwToW(readObject("GRID_POWER",    "Grid Active Power", dbg))
  local battW = kwToW(readObject("BATTERY_POWER", "[ESS] Power", dbg))
  local loadW = kwToW(readObject("LOAD_POWER",    "Total Load Power", dbg))
  local soc   = readObject("BATTERY_SOC",   "[ESS] SOC", dbg)
  local soh   = readObject("BATTERY_SOH",   "[ESS] SOH", dbg)
  local capK  = readObject("BATTERY_CAP",   "[ESS] Rated Energy Capacity", dbg)
  local pvDayK = readObject("PV_DAILY",     "PV Total Daily Generation", dbg)

  local netSolarW       = calcNetSolarW(pvW, loadW)
  local remainingKwh    = calcBatteryRemainingKwh(soc, capK)
  local battDirection   = calcBatteryDirection(battW)
  local gridDirection   = calcGridDirection(gridW)
  local selfConsumption = calcSelfConsumptionPct(pvW, gridW)
  local solarFraction   = calcSolarFractionPct(pvW, loadW)

  -- User Parameter writes: derived values only (no name bound to a Modbus object)
  safeSetUserParam("Solar_Net_Solar_W",            netSolarW,       dbg)
  safeSetUserParam("Solar_Battery_Remaining_kWh",  remainingKwh,    dbg)
  safeSetUserParam("Solar_Battery_Direction",      battDirection,   dbg)
  safeSetUserParam("Solar_Grid_Direction",         gridDirection,   dbg)
  safeSetUserParam("Solar_SelfConsumption_Pct",    selfConsumption, dbg)
  safeSetUserParam("Solar_SolarFraction_Pct",      solarFraction,   dbg)
  safeSetUserParam("Solar_LastUpdated",            nowtext,         dbg)

  -- Measurement Application: the only channel this library writes. Channels 0-6 (PV, battery, grid, load,
  -- SOC, SOH, PV today) are plain copies of Modbus values, so bind them natively in the Modbus mapping instead.
  safeMeasure(7, selfConsumption, MEAS_UNIT_PERCENT, dbg)  -- self-consumption (derived)

  if dbg then
    log(table.concat({
      "SIGENERGY @ " .. nowtext,
      "  PV W " .. tostring(pvW) .. "   Grid W " .. tostring(gridW) .. "   Battery W " .. tostring(battW) .. "   Load W " .. tostring(loadW),
      "  SOC " .. tostring(soc) .. "%   SOH " .. tostring(soh) .. "%   Rated kWh " .. tostring(capK),
      "  Net solar W " .. tostring(netSolarW) .. "   Remaining kWh " .. tostring(remainingKwh),
      "  Self-consumption " .. tostring(selfConsumption) .. "%   Solar fraction " .. tostring(solarFraction) .. "%",
      "  Battery " .. tostring(battDirection) .. "   Grid " .. tostring(gridDirection),
    }, "\n"))
  end
end
