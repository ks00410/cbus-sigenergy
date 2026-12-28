# cbus-sigenergy

C-Bus / LogicMachine integration for Sigenergy SigenStor and SigenHybrid systems. It adds the values LogicMachine cannot compute itself, and feeds the C-Bus Measurement Application.

**Version 2.0.0** (2026-12-29). Requires the [sigenergy-modbus-profile](https://github.com/ks00410/sigenergy-modbus-profile) **2.0.0** profiles.

---

## What this library does

LogicMachine's Modbus master polls the inverter and writes each register to a data object. With the 2.0.0 profiles those objects already hold real values (kW, %, kWh). That part needs no code.

This library adds only what LogicMachine cannot do natively:

| Job | Why LogicMachine can't do it alone |
|---|---|
| **Derived values:** self-consumption %, solar fraction %, net solar W, battery remaining kWh | They combine several registers and need a guard against division near zero |
| **Direction words:** battery Charging / Discharging / Idle, grid Importing / Exporting / Balanced | They need a dead band so noise doesn't flicker |
| **Self-consumption on app 228 channel 7** | A derived value, so it can't be a plain Modbus binding |
| **Timestamp** of the last update | For "data as of" displays |

It does **not** copy Modbus values anywhere, and it does **not** scale anything. Bind each Modbus mapping straight to the User Parameter or app 228 channel you want (for example `Solar_PV_Power_W` bound to the PV Power register, or Measurement channel 0 bound to the same register). Earlier versions copied both, and that was removed in 2.0.0.

### Why it's event-driven

`script_event_power.lua` fires when grid power changes, and `script_event_battery.lua` fires when SOC changes. Both call the same `sigenergy.Process()`. Grid power changes all day and SOC changes overnight, so something always fires and the derived values stay current without a timer.

---

## Files

| File | Purpose |
|---|---|
| `user_library_sigenergy.lua` | Library, uploaded as user library `sigenergy` |
| `script_event_power.lua` | Event script, bound to Grid Active Power |
| `script_event_battery.lua` | Event script, bound to [ESS] SOC |

---

## Setup

### 1. Enable Modbus TCP on the inverter

In the MySigen app: System Settings > Communication > Modbus TCP. Note the IP address and the inverter's slave address (plant data is always slave 247).

### 2. Add the Modbus devices

LogicMachine: Settings > Protocols > Modbus TCP Master. Add the **2.0.0 profiles** as devices:

- `Sigenergy_Plant.json`, slave **247**, poll 5 s
- `Sigenergy_Inverter.json`, slave **1** (or your inverter's address), poll 5 s

Bind the registers you need to data objects. The library expects these group addresses (change them in `GA` if yours differ):

| GA | Register | Address | Unit |
|---|---|---|---|
| `1/100/0` | Photovoltaic Power | 30035 | kW |
| `1/100/1` | Grid Active Power | 30005 | kW (+import / -export) |
| `1/100/2` | [ESS] Power | 30037 | kW (+charge / -discharge) |
| `1/100/3` | Total Load Power | 30284 | kW |
| `1/100/4` | [ESS] SOC | 30014 | % |
| `1/100/5` | [ESS] SOH | 30087 | % |
| `1/100/6` | [ESS] Rated Energy Capacity | 30083 | kWh |
| `1/100/8` | PV Total Daily Generation | 30272 | kWh |

Set each object's datatype to **float (14)** before binding, or the decimals are lost. Check the LogicMachine Modbus error log after the first poll; it should be empty.

### 3. Upload the library

Scripting > User Libraries > New. Name `sigenergy`, paste `user_library_sigenergy.lua`.

### 4. Create the event scripts

Scripting > Event Scripts > New, trigger "on change":

| Script | Trigger GA |
|---|---|
| `script_event_power.lua` | `1/100/1` (Grid Active Power) |
| `script_event_battery.lua` | `1/100/4` ([ESS] SOC) |

### 5. Measurement Application (app 228)

Only one channel is written by the library: add **Device 20, channel 7** (self-consumption, %). If you also want PV, battery, grid, load, SOC or SOH on app 228 (for wall displays), bind those Modbus mappings to Measurement objects directly in the Modbus mapping form. The library does not copy them.

### 6. User Parameters the library writes

Create these on network 0 (the library writes nothing else):

| Parameter | Type | Meaning |
|---|---|---|
| `Solar_Net_Solar_W` | Number | PV minus load (W). Positive is surplus |
| `Solar_Battery_Remaining_kWh` | Number | SOC x rated capacity (kWh) |
| `Solar_SelfConsumption_Pct` | Number | Share of PV used on site (%) |
| `Solar_SolarFraction_Pct` | Number | Share of load met by solar (%) |
| `Solar_Battery_Direction` | String | Charging / Discharging / Idle |
| `Solar_Grid_Direction` | String | Importing / Exporting / Balanced |
| `Solar_LastUpdated` | String | Time of the last update |

The library also reads `Debug Logging` (Boolean, network 0). Set it to `true` to log a value table on each event.

---

## Derived values

| Value | Formula | Notes |
|---|---|---|
| Self-consumption % | (PV - export) / PV x 100 | Export is the negative grid power. Nil when PV is under 50 W |
| Solar fraction % | min(PV, load) / load x 100 | Nil when load is under 50 W |
| Net solar W | PV - load | Automation trigger for extra loads |
| Battery remaining kWh | SOC / 100 x rated kWh | Uses rated capacity, not usable. The inverter reserves part of it |
| Battery and grid direction | Sign with a 50 W dead band | Avoids flicker at zero |

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `LM object '1/100/x' not found` in the log | Group address differs from `GA` | Match the GA table or edit `GA` |
| `UserParam ... does not exist` | Parameter not created | Create it (section 6) |
| `SetCBusMeasurement ch=7` error | Device 20 channel 7 missing | Add it in app 228 (section 5) |
| Values stuck overnight | No event fires | The SOC event covers this; check that it is bound |
| Modbus error log filling up | Profile is v1, or a 64-bit counter is bound as uint32 | Use the 2.0.0 profiles |

---

## Changelog

- **2.0.0 (2026-12-29):** trimmed. Removed the Modbus-to-User-Parameter copy (about 30 writes), the scaling, the enum label tables and the register-to-GA duplicates, and Measurement channels 0-6. The profiles now provide real-value objects, so nothing here scales. Kept: derived values, direction words, app 228 channel 7, the timestamp and the debug log. Measurement channels 0-6 were plain copies of Modbus values and are no longer written; bind them in the Modbus mapping. Requires the sigenergy-modbus-profile 2.0.0 profiles.
- 1.0.0: initial event-driven integration (3a5ca2c).
