# cbus-sigenergy

C-Bus / LogicMachine integration for **Sigenergy** hybrid inverter and battery energy storage systems (SigenStor, SigenHybrid, SigenPV series).

Reads Modbus TCP register values polled by the LogicMachine built-in Modbus TCP Master module, computes derived values (self-consumption %, solar fraction, net solar position, battery remaining kWh), and writes results to C-Bus User Parameters and the C-Bus Measurement Application (app 228).

**Integration method:** Event-driven — scripts fire whenever the LogicMachine Modbus module delivers a fresh value from the inverter, with no separate polling timer.  
**Connectivity:** Fully local — Modbus TCP on the LAN, no internet required.  
**Platform:** Clipsal C-Bus 5500AC (SpaceLogic NAC / LogicMachine), Lua 5.1  

---

## Files

| File | Purpose |
|---|---|
| `user_library_sigenergy.lua` | Library — upload to LogicMachine as `user.sigenergy` |
| `script_event_power.lua` | Event script — bind to **Grid Active Power** GA |
| `script_event_battery.lua` | Event script — bind to **[ESS] SOC** GA |

---

## Prerequisites

### 1. Enable Modbus TCP on the Sigenergy inverter

Open the **MySigen** app → System Settings → Communication → Modbus TCP, and enable it.  
Note the inverter's IP address and the slave address configured for the inverter unit (typically `1`; plant-level data uses slave `247`).

### 2. Configure the LogicMachine Modbus TCP Master module

In the LogicMachine web interface:  
**Settings → Protocols → Modbus TCP Master → Add Slave**

Add **two slaves** — one for the plant (slave 247) and one for the inverter unit (slave 1 or as configured in MySigen):

#### Plant slave (slave 247) — `Sigenergy_Plant_Lite.json`

Configure the following input registers and assign each a LogicMachine group address.  The library uses `1/100/x` by default — update `GA` in `user_library_sigenergy.lua` if you use different GAs.

| GA offset | Register name | Address | Data type | Multiplier |
|---|---|---|---|---|
| `1/100/0` | Photovoltaic Power | 30035 | int32 | 1000 |
| `1/100/1` | Grid Active Power | 30005 | int32 | 1000 |
| `1/100/2` | [ESS] Power | 30037 | int32 | 1000 |
| `1/100/3` | Total Load Power | 30284 | int32 | 1000 |
| `1/100/4` | [ESS] SOC | 30014 | uint16 | 10 |
| `1/100/5` | [ESS] SOH | 30087 | uint16 | 10 |
| `1/100/6` | [ESS] Rated Energy Capacity | 30083 | uint32 | 100 |
| `1/100/7` | [ESS] Average Cell Temperature | 30286 | int16 | 10 |
| `1/100/8` | PV Total Daily Generation | 30272 | uint32 | 100 |
| `1/100/9` | Total Imported Energy | 30216 | uint32 | 100 |
| `1/100/10` | Total Exported Energy | 30220 | uint32 | 100 |
| `1/100/11` | Total Charged Energy of ESS | 30200 | uint32 | 100 |
| `1/100/12` | Total Discharged Energy of ESS | 30204 | uint32 | 100 |
| `1/100/13` | EMS Work Mode | 30003 | uint16 | 1 |
| `1/100/14` | On/Off Grid Status | 30009 | uint16 | 1 |
| `1/100/15` | Plant Running State | 30051 | uint16 | 1 |
| `1/100/16` | Merged Alarm 1 | 30027 | uint16 | 1 |
| `1/100/17` | Merged Alarm 2 | 30028 | uint16 | 1 |

#### Inverter slave (slave 1) — `Sigenergy_Inverter_Lite.json`

| GA offset | Register name | Address | Data type | Multiplier |
|---|---|---|---|---|
| `1/200/0` | [ESS] Battery SOC | 30601 | uint16 | 10 |
| `1/200/1` | [ESS] Battery SOH | 30602 | uint16 | 10 |
| `1/200/2` | [ESS] Average Cell Temperature | 30603 | int16 | 10 |
| `1/200/3` | [ESS] Charge/Discharge Power | 30599 | int32 | 1000 |
| `1/200/4` | [ESS] Daily Charge Energy | 30566 | uint32 | 100 |
| `1/200/5` | [ESS] Daily Discharge Energy | 30572 | uint32 | 100 |
| `1/200/6` | PV Power | 31035 | int32 | 1000 |
| `1/200/7` | PV Daily Generation | 31509 | uint32 | 100 |
| `1/200/8` | Inverter Active Power | 30587 | int32 | 1000 |
| `1/200/9` | Phase A Voltage | 31011 | uint32 | 100 |
| `1/200/10` | Phase A Current | 31017 | int32 | 100 |
| `1/200/11` | Grid Frequency | 31002 | uint16 | 100 |
| `1/200/12` | Inverter Alarm 1 | 30605 | uint16 | 1 |
| `1/200/13` | Inverter Alarm 2 | 30606 | uint16 | 1 |

**Recommended poll interval:** 5 seconds for power-flow registers; 60 seconds is sufficient for energy totals, but 5 seconds is fine for all registers in one pass.

### 3. Upload the library

In the LogicMachine web interface: **Scripting → User Libraries → New**  
- Name: `sigenergy`  
- Content: paste `user_library_sigenergy.lua`

### 4. Create the event scripts

In **Scripting → Event Scripts → New** for each script:

| Script | Trigger GA | Trigger condition |
|---|---|---|
| `script_event_power.lua` | `1/100/1` (Grid Active Power) | On change |
| `script_event_battery.lua` | `1/100/4` ([ESS] SOC) | On change |

### 5. Add Measurement Application objects

In **C-Bus Commission software → Applications → Measurement (228)**:  
Add Device **20**, Channels **0–7** with the following configuration:

| Channel | Parameter | Unit |
|---|---|---|
| 0 | PV Power | W |
| 1 | Battery Power | W |
| 2 | Grid Power | W |
| 3 | House Load Power | W |
| 4 | Battery SOC | % |
| 5 | Battery SOH | % |
| 6 | PV Daily Generation | Wh |
| 7 | Self-Consumption | % |

Positive W values = generation / import / charging.  
Negative W values = export / discharging.

### 6. Create C-Bus User Parameters

Create the following User Parameters in C-Bus Commission software (all on network 0):

**Number type:**

| Parameter name | Description |
|---|---|
| `Solar_PV_Power_W` | Current PV generation (W) |
| `Solar_Battery_Power_W` | Battery power — positive = charging, negative = discharging (W) |
| `Solar_Grid_Power_W` | Grid power — positive = importing, negative = exporting (W) |
| `Solar_Load_Power_W` | Total house load (W) |
| `Solar_Net_Solar_W` | PV minus load — positive = surplus, negative = deficit (W) |
| `Solar_Battery_SOC` | Battery state of charge (%) |
| `Solar_Battery_SOH` | Battery state of health (%) |
| `Solar_Battery_Temp_C` | Battery average cell temperature (°C) |
| `Solar_Battery_Cap_kWh` | Battery rated energy capacity (kWh) |
| `Solar_Battery_Remaining_kWh` | Estimated remaining battery energy (kWh) |
| `Solar_PV_Daily_kWh` | Today's PV generation (kWh) |
| `Solar_Total_Import_kWh` | All-time grid import (kWh) |
| `Solar_Total_Export_kWh` | All-time grid export (kWh) |
| `Solar_Total_Charge_kWh` | All-time battery charge energy (kWh) |
| `Solar_Total_Disch_kWh` | All-time battery discharge energy (kWh) |
| `Solar_Voltage_V` | Phase A grid voltage (V) |
| `Solar_Current_A` | Phase A current (A) |
| `Solar_Frequency_Hz` | Grid frequency (Hz) |
| `Solar_Daily_Charge_kWh` | Today's battery charge energy (kWh) |
| `Solar_Daily_Disch_kWh` | Today's battery discharge energy (kWh) |
| `Solar_Inv_PV_Daily_kWh` | Today's inverter-level PV generation (kWh) |
| `Solar_SelfConsumption_Pct` | Self-consumption % (PV used locally) |
| `Solar_SolarFraction_Pct` | Solar fraction % (load met by solar) |

**String type:**

| Parameter name | Description |
|---|---|
| `Solar_EMS_Mode` | EMS work mode label |
| `Solar_OnGrid` | Grid connection status label |
| `Solar_Plant_State` | Plant running state |
| `Solar_Battery_Direction` | "Charging" / "Discharging" / "Idle" |
| `Solar_Grid_Direction` | "Importing" / "Exporting" / "Balanced" |
| `Solar_Alarm` | Plant alarm text ("None" when clear) |
| `Solar_Inv_Alarm` | Inverter alarm text ("None" when clear) |
| `Solar_LastUpdated` | Timestamp of last successful update |

---

## Configuration

All tuneable values are at the top of `user_library_sigenergy.lua` in the `GA` table and the `CONFIGURATION` section.  The most important settings to review before deploying:

```lua
-- Group addresses — update to match your LM Modbus configuration
local GA = {
  PV_POWER  = "1/100/0",   -- must match the GA you assigned in LM Modbus TCP Master
  GRID_POWER = "1/100/1",
  ...
}

-- Minimum PV (W) for ratio calculations
local MIN_PV_POWER_FOR_RATIO_W = 50
```

---

## How it works

```
Sigenergy inverter
      │ Modbus TCP (port 502)
      ▼
LogicMachine Modbus TCP Master module  ← polls plant (slave 247) and inverter (slave 1–246)
      │ writes updated values to LM data objects (GAs)
      ▼
Event script fires (Grid Active Power changes / Battery SOC changes)
      │ require("user.sigenergy")
      ▼
sigenergy.Process()
  ├─ readObjects()    — reads all GAs, scales raw integers to real-world values
  ├─ mapValues()      — decodes status codes, computes derived values
  ├─ safeSetUserParam — writes 32 UserParams
  └─ safeMeasure      — writes 8 Measurement Application channels (app 228)
```

### Derived values explained

| Value | Formula | Use case |
|---|---|---|
| `Solar_SelfConsumption_Pct` | `(PV − export) / PV × 100` | How efficiently solar is being used locally |
| `Solar_SolarFraction_Pct` | `min(PV, Load) / Load × 100` | Energy independence metric |
| `Solar_Net_Solar_W` | `PV − Load` | Automation trigger — positive = surplus available for extra loads |
| `Solar_Battery_Remaining_kWh` | `SOC% × Rated kWh` | Practical battery level for display and decisions |

---

## Scaling note

The LogicMachine Modbus module stores the **raw register integer** in each LM data object (the value as transmitted on the wire).  The `value_multiplier` in the Sigenergy register profile JSON is the divisor required to convert to real-world units:

| Register type | Raw value | Divide by | Result |
|---|---|---|---|
| Power (kW field) | 5000 | 1000 | 5.0 kW = 5000 W |
| SOC (% field) | 875 | 10 | 87.5 % |
| Energy (kWh field) | 4250 | 100 | 42.50 kWh |
| Temperature (°C field) | 253 | 10 | 25.3 °C |

The library applies all scaling automatically in `readObjects()`.

---

## Register profile reference

Full register maps: [`sigenergy-modbus-profile`](https://github.com/ks00410/sigenergy-modbus-profile)  
Sigenergy Modbus Protocol V2.9 PDF is in the `references/` folder of that repository.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| All UserParams stay nil | LM Modbus not polled yet | Check LM Protocols → Modbus TCP Master → slave status |
| `LM object '1/100/x' not found` in log | GA mismatch | Update `GA` table in library to match your LM project |
| `UserParam 'Solar_x' does not exist` | Param not created | Add the param in C-Bus Commission software |
| `SetCBusMeasurement ch=x` error | Device 20 Ch x not in C-Bus project | Add in Commission → Applications → Measurement |
| Values stuck, event not firing | Grid power stabilised overnight | SOC trigger (`script_event_battery.lua`) covers overnight updates |
| Wrong values (×10 or ÷10 off) | LM configured to apply scaling itself | Set LM object scaling to ×1 — the library handles all scaling |

**Enable debug logging:** Set the `Debug Logging` User Parameter to `true` in the C-Bus project.  Each event fire will print a full value table to the LogicMachine script log.
