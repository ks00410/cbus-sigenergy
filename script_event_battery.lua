-- Event script: Sigenergy — Battery SOC Trigger
-- =============================================================================
-- Bind this script to the User Parameter Solar_Battery_SOC (tag 4000, object 4194308000), which the
-- Modbus module updates from Sigenergy register 30014.
--
-- Trigger condition: "on change" (default LM event trigger)
--
-- Why a second trigger?
-- During daylight hours, "Grid Active Power" (script_event_power.lua) fires on
-- every Modbus poll cycle because grid power fluctuates continuously.  Overnight,
-- however, the grid power value may stabilise (e.g. constant standby import) and
-- stop changing, meaning the power-flow event stops firing.
--
-- Battery SOC drains slowly but measurably throughout the night.  Binding this
-- second event to SOC ensures that battery state and all derived values (battery
-- direction, remaining kWh, self-consumption, etc.) continue to update overnight
-- even when grid power is constant.
--
-- Both scripts call the same sigenergy.Process() function — there is no duplicate
-- logic.  If both trigger simultaneously (SOC and grid power both change in the
-- same poll cycle), LM queues the events and Process() runs twice back-to-back,
-- which is harmless.
-- =============================================================================

require("user.sigenergy")

sigenergy.Process()
