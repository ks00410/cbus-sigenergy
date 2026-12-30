-- Offline test for user_library_sigenergy.lua 3.0.0. Run: lua test/test_sigenergy.lua (from the repo root)
local pass, fail = 0, 0
local function check(name, got, want)
  local ok = (type(want) == "number" and type(got) == "number" and math.abs(got - want) < 1e-6) or got == want
  if ok then pass = pass + 1 else fail = fail + 1; print("FAIL " .. name .. ": got " .. tostring(got) .. " want " .. tostring(want)) end
end

-- mock controller
local ups, writes, meas, logs = {}, {}, {}, {}
function GetUserParam(net, name) if name == "Debug Logging" then return false end return ups[name] end
function SetUserParam(net, name, v) writes[name] = v; ups[name] = v end   -- the controller keeps what was written
function SetCBusMeasurement(net, dev, ch, v, u) meas[ch] = v end
function toboolean(v) return v and true or false end
function log(s) logs[#logs + 1] = s end
local store = {}
storage = { get = function(k) return store[k] end, set = function(k, v) store[k] = v end }
local clock = "2026-12-29"
local real_date = os.date
os.date = function(fmt) if fmt == "%Y-%m-%d" then return clock end if fmt == "%Y-%m" then return clock:sub(1, 7) end return real_date(fmt) end

dofile("user_library_sigenergy.lua")
local S = sigenergy

-- pure functions
check("self-sufficiency", S.selfSufficiency(20, 5), 75)
check("self-sufficiency, no load", S.selfSufficiency(0, 1), nil)
check("self-sufficiency clamped", S.selfSufficiency(10, 12), 0)
check("self-consumption", S.selfConsumption(10, 2.5), 75)
check("self-consumption, no PV", S.selfConsumption(0, 0), nil)
check("time left discharging", S.timeLeft(12, -3), 4)
check("time left charging", S.timeLeft(12, 2), 0)
check("time left idle", S.timeLeft(12, -0.01), 0)
check("battery word", S.batteryDirection(-1.2), "Discharging")
check("battery idle", S.batteryDirection(0.03), "Idle")
check("grid word", S.gridDirection(-0.5), "Exporting")
check("grid balanced", S.gridDirection(0.02), "Balanced")
check("baseline", S.sinceBaseline(105, 100), 5)
check("baseline reset", S.sinceBaseline(5, 100), nil)

-- a day: start at midnight, then values grow
local function feed(pv, load, imp, exp, batt, grid)
  local keep = ups
  ups = { Solar_PV_Power_kW = 1, Solar_Load_Power_kW = 2, Solar_Grid_Power_kW = grid or 0.5, Solar_Battery_Power_kW = batt or -1.5,
          Solar_Battery_Avail_kWh = 12, Solar_PV_Daily_kWh = pv, Solar_Load_Daily_kWh = load,
          Solar_TotalImport_kWh = imp, Solar_TotalExport_kWh = exp }
  for k, v in pairs(keep) do if ups[k] == nil then ups[k] = v end end   -- derived values written earlier stay on the bus
  writes = {}; S.Process()
end
feed(0, 0, 1000, 500)                             -- first run of the day: the baseline
check("import today at start", writes.Solar_GridImport_Today_kWh, 0)
feed(10, 20, 1005, 502.5)
check("import today", writes.Solar_GridImport_Today_kWh, 5)
check("export today", writes.Solar_GridExport_Today_kWh, 2.5)
check("self-sufficiency today", writes.Solar_SelfSufficiency_Pct, 75)
check("self-consumption today", writes.Solar_SelfConsumption_Pct, 75)
check("time left", ups.Solar_Battery_TimeLeft_h, 8)
check("battery word", ups.Solar_Battery_Direction, "Discharging")
check("grid word", ups.Solar_Grid_Direction, "Importing")
check("PV month (first day)", writes.Solar_PV_Month_kWh, 10)
check("import month (first day)", writes.Solar_GridImport_Month_kWh, 5)
check("app 228 channel 7", meas[7], 75)
for _, n in ipairs({ "Solar_PV_Power_kW", "Solar_Load_Power_kW", "Solar_Grid_Power_kW", "Solar_Battery_Power_kW", "Solar_PV_Daily_kWh",
                     "Solar_TotalImport_kWh", "Solar_Battery_Avail_kWh" }) do
  check("never writes the bound input " .. n, writes[n], nil)
end

-- next day: yesterday's totals move into the month, the baselines roll
clock = "2026-12-30"
feed(0, 0, 1005, 502.5)
check("new day import restarts", writes.Solar_GridImport_Today_kWh, 0)
check("month keeps yesterday's PV", ups.Solar_PV_Month_kWh, 10)
check("month keeps yesterday's import", ups.Solar_GridImport_Month_kWh, 5)
feed(4, 8, 1007, 503.5)
check("day 2 import", writes.Solar_GridImport_Today_kWh, 2)
check("month PV = 10 + 4", writes.Solar_PV_Month_kWh, 14)
check("month import = 5 + 2", writes.Solar_GridImport_Month_kWh, 7)
check("month load = 20 + 8", writes.Solar_Load_Month_kWh, 28)

-- inverter counter reset mid-day: no negative import, a new baseline
feed(5, 9, 3, 1)
check("counter reset gives 0, not negative", writes.Solar_GridImport_Today_kWh, 0)
feed(5, 9, 4, 1.5)
check("counts on from the new baseline", writes.Solar_GridImport_Today_kWh, 1)

-- new month: totals start again (December's last day is not carried into January)
clock = "2027-01-01"
feed(0, 0, 4, 1.5)
check("new month PV", writes.Solar_PV_Month_kWh, 0)
check("new month import", writes.Solar_GridImport_Month_kWh, 0)
feed(3, 6, 5, 2)
check("January PV", writes.Solar_PV_Month_kWh, 3)

-- missing inputs: no crash, nothing written for what cannot be computed
ups = {}; writes = {}; logs = {}; S.Process(); S.Process()
check("no import without totals", writes.Solar_GridImport_Today_kWh, nil)
check("missing inputs warn once each (9)", #logs, 9)

-- change-only writes (3.1.0): the same inputs twice write nothing the second time
ups = {}; feed(10, 20, 1005, 502.5); feed(10, 20, 1005, 502.5)
local n = 0 for _ in pairs(writes) do n = n + 1 end
check("same inputs again: no derived value rewritten", n, 0)
feed(12, 20, 1005, 502.5)
check("a changed input rewrites what depends on it", writes.Solar_PV_Month_kWh ~= nil, true)

print(string.format("%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
