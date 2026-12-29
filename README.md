# cbus-sigenergy

C-Bus / LogicMachine integration for Sigenergy SigenStor and SigenHybrid systems. It computes the energy values LogicMachine cannot work out natively, and the dashboard shows them as plain values.

**Version 3.0.0** (2026-12-29). Requires the [sigenergy-modbus-profile](https://github.com/ks00410/sigenergy-modbus-profile) **2.0.0** profiles.

---

## What this library does

The LogicMachine Modbus module polls the inverter and writes each register to an object in real units (kW, %, kWh). Live power, battery state, today's PV and lifetime totals all come from there, with no code.

Some values need a calculation, and those are this library's whole job:

| Value | Parameter | How |
|---|---|---|
| Grid imported today | `Solar_GridImport_Today_kWh` | Lifetime import minus the value at midnight (the inverter has no daily register) |
| Grid exported today | `Solar_GridExport_Today_kWh` | Lifetime export minus the value at midnight |
| Self-sufficiency today | `Solar_SelfSufficiency_Pct` | `1 - import today / load today` |
| Self-consumption today | `Solar_SelfConsumption_Pct` | `(PV today - export today) / PV today` |
| Battery time left | `Solar_Battery_TimeLeft_h` | Energy available / discharge power; 0 when not discharging |
| Battery direction | `Solar_Battery_Direction` | Charging / Discharging / Idle (50 W dead band) |
| Grid direction | `Solar_Grid_Direction` | Importing / Exporting / Balanced (50 W dead band) |
| This month | `Solar_PV_Month_kWh`, `Solar_Load_Month_kWh`, `Solar_GridImport_Month_kWh`, `Solar_GridExport_Month_kWh` | Completed days this month plus today; starts again on the 1st |
| Last updated | `Solar_LastUpdated` | Time of the last update |
| Self-consumption on app 228 | Device 20 channel 7 | The one Measurement value that is derived |

It never reads Modbus itself and never writes a parameter that a Modbus mapping is bound to, so there is exactly one writer per value.

Midnight baselines and the month totals are kept in `storage`, so a restart does not lose them. An inverter counter that goes backwards (a firmware reset) restarts today's count from zero instead of showing a negative value.

### Why it is event-driven

`script_event_power.lua` fires when grid power changes, and `script_event_battery.lua` when SOC changes. Both call `sigenergy.Process()`. Grid power changes all day and SOC overnight, so the values stay current without a timer.

---

## Files

| File | Purpose |
|---|---|
| `user_library_sigenergy.lua` | Library, uploaded as user library `sigenergy` |
| `script_event_power.lua` | Event script, bound to `Solar_Grid_Power_kW` |
| `script_event_battery.lua` | Event script, bound to `Solar_Battery_SOC` |
| `test/test_sigenergy.lua` | Offline test with a mocked controller (`lua test/test_sigenergy.lua`) |

---

## Setup

### 1. Modbus devices

Add the 2.0.0 profiles as devices (Settings > Protocols > Modbus TCP Master): `Sigenergy_Plant.json` on slave 247 and `Sigenergy_Inverter.json` on the inverter's slave address, poll 5 s. Check the Modbus error log stays empty.

### 2. Inputs: bind these registers (all floats, real units)

| Parameter | Register | Unit |
|---|---|---|
| `Solar_PV_Power_kW` | 30035 | kW |
| `Solar_Load_Power_kW` | 30284 | kW |
| `Solar_Grid_Power_kW` | 30005 | kW (+ import / - export) |
| `Solar_Battery_Power_kW` | 30037 | kW (+ charge / - discharge) |
| `Solar_Battery_SOC` | 30014 | % |
| `Solar_Battery_Avail_kWh` | 30066 | kWh |
| `Solar_PV_Daily_kWh` | 30272 | kWh |
| `Solar_Load_Daily_kWh` | 30092 | kWh |
| `Solar_TotalImport_kWh` | 30216 | kWh (U64) |
| `Solar_TotalExport_kWh` | 30220 | kWh (U64) |

Set each object's datatype to float (14) before binding. Do not give the counter mappings a default value: a failed read must leave the object unchanged, not write 0.

### 3. Outputs: create these User Parameters (network 0)

| Parameter | Type | Unit |
|---|---|---|
| `Solar_GridImport_Today_kWh`, `Solar_GridExport_Today_kWh` | float (14) | kWh |
| `Solar_SelfSufficiency_Pct`, `Solar_SelfConsumption_Pct` | uint (12) | % |
| `Solar_Battery_TimeLeft_h` | float (14) | h |
| `Solar_PV_Month_kWh`, `Solar_Load_Month_kWh`, `Solar_GridImport_Month_kWh`, `Solar_GridExport_Month_kWh` | float (14) | kWh |
| `Solar_Battery_Direction`, `Solar_Grid_Direction`, `Solar_LastUpdated` | string (255) | |

`Debug Logging` (Boolean) logs a one-line summary on each event when true.

### 4. Upload and bind

1. Scripting > User Libraries > New, name `sigenergy`, paste `user_library_sigenergy.lua`.
2. Scripting > Event Scripts: `script_event_power.lua` on `Solar_Grid_Power_kW`, `script_event_battery.lua` on `Solar_Battery_SOC`, trigger "on change".
3. Optional: Measurement device 20 channel 7 in app 228 for self-consumption.

The first day after install is partial: the baselines are taken on the first event, not at midnight.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `UserParam 'X' has no value` | An input is not bound or not polled yet | Check the binding in section 2 |
| `UserParam 'X' does not exist` | An output was not created | Create it (section 3) |
| `SetCBusMeasurement ch=7` error | Device 20 channel 7 missing | Add it in app 228, or ignore |
| Today's import or export looks small on the first day | Baseline taken at install, not midnight | Correct from the next midnight |
| Values stuck overnight | No event fires | Check the SOC event script is bound |

---

## Changelog

- **3.0.0 (2026-12-29):** reworked to the dashboard's data plan. Reads the native objects by User Parameter name. New: today's grid import and export (midnight baseline), self-sufficiency, self-consumption from today's energy, battery time left, this month's PV, home, import and export. Removed: solar fraction, net solar W, battery remaining kWh (register 30066 gives energy available natively). Offline test added (46 checks).
- 2.0.0 (2026-12-29): trimmed; no scaling, no copying of Modbus values.
- 1.0.0: initial event-driven integration.
