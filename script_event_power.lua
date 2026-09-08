-- Event script: Sigenergy — Power Flow Trigger
-- =============================================================================
-- Bind this script to the "Grid Active Power" LM data object (GA 1/100/1 by
-- default — update to match your LogicMachine Modbus configuration).
--
-- Trigger condition: "on change" (default LM event trigger)
--
-- Grid Active Power changes continuously during normal operation — it fluctuates
-- as load and generation shift.  Because it flows 24/7 (importing or exporting),
-- this event fires reliably day and night, providing a real-time heartbeat for
-- all power-flow derived values.
--
-- When the Modbus TCP Master polls the Sigenergy plant registers, all plant-level
-- GAs (PV Power, Battery Power, Load Power, etc.) are updated in the same scan
-- cycle.  By the time this event fires, all dependent values are already current.
-- =============================================================================

require("user.sigenergy")

sigenergy.Process()
