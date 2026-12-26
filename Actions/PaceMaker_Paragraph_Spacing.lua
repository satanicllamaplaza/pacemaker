-- Pace-Maker Action: PARAGRAPH_SPACING
-- Add this file to REAPER's Action List and assign any shortcut you like.

local section = "PaceMaker_v15"
local command = "PARAGRAPH_SPACING"

local running = reaper.GetExtState(section, "running") == "1"
local heartbeat = tonumber(reaper.GetExtState(section, "heartbeat"))
local now = reaper.time_precise()

if not running or not heartbeat or (now - heartbeat) > 2.0 then
    reaper.ShowMessageBox(
        "Pace-Maker is not running.\n\nOpen the main Pace-Maker script (PaceMaker.lua) first, then try this action again.",
        "Pace-Maker",
        0
    )
    return
end

-- A timestamp makes repeated presses of the same action distinct commands.
local message = command .. "|" .. string.format("%.9f", now)
reaper.SetExtState(section, "command", message, false)
