# Pace-Maker v1.0

Pace-Maker is a REAPER Lua tool for detecting quiet regions and tightening spoken-word audio.

## What's new in v1.0

- Automatically analyses the currently selected audio item.
- Waits 200 ms after a selection change before analysing, avoiding needless scans while quickly clicking around.
- Keeps a manual **RESCAN** button and a matching Action List command.
- Adds five REAPER Action List command scripts for user-assignable keyboard shortcuts.
- Remembers all detection, display, gap, and clip-spacing settings between sessions.
- Failed audio-accessor reads now stop analysis instead of being treated as silence.

Automatic analysis is read-only. It does not edit audio. Editing only happens when you deliberately run Trim Clip Edges or Cut & Scoot.

## Files

- `PaceMaker.lua` — main floating interface and analysis/editing engine.
- `Actions/` — five small REAPER scripts that send commands to the running main script.

## Installation

1. Extract this folder somewhere convenient.
2. In REAPER, open **Actions → Show action list**.
3. Choose **New action → Load ReaScript**.
4. Load `PaceMaker.lua`.
5. Run the main script. Leave its floating window open while using the shortcuts.
6. Repeat **New action → Load ReaScript** for each Lua file inside `Actions/`.
7. Assign keyboard shortcuts to those actions in the Action List.

The action scripts can be stored anywhere; keep the main script and action scripts together for easy management.

## Available actions

| Action | Behaviour |
|---|---|
| Pace-Maker - Rescan | Forces a fresh analysis of the one selected audio item. |
| Pace-Maker - Trim Clip Edges | Refreshes analysis if needed, then trims eligible quiet audio from the selected item's beginning/end. |
| Pace-Maker - Cut and Scoot | Refreshes analysis if needed, then removes detected internal quiet regions and reduces the gaps according to Remaining Gap. |
| Pace-Maker - Sentence Spacing | Moves the selected item to the configured sentence pause after the nearest preceding item on the same track. |
| Pace-Maker - Paragraph Spacing | Same operation using the paragraph pause value. |

## Suggested workflow

1. Run the main Pace-Maker script once.
2. Select one audio item in REAPER.
3. Wait briefly for the waveform and quiet-region highlights to update.
4. Press the shortcut for Trim Clip Edges or Cut & Scoot.
5. Select the next item and continue. Pace-Maker will analyse it automatically.

You do not need to click the Pace-Maker window to use its Action List shortcuts. The main script must remain running in the background.

## Selection and safety

- Pace-Maker requires exactly one selected media item for analysis and editing.
- Selecting no items or multiple items clears the current analysis and displays a status message.
- Automatic analysis never trims, splits, deletes, or moves media.
- Trim Clip Edges and Cut & Scoot operate only on the currently selected item after validating that the analysis matches it.
- Existing undo points and editing rollback behaviour are retained.
- Cut & Scoot continues to leave surviving pieces as separate items and does not use ripple editing.
- If the main script is not running, each action script displays a warning rather than attempting an edit.

## Persistent settings

These values are saved in REAPER's persistent ExtState storage:

- Maximum volume threshold
- Minimum region length
- Transition duration
- Waveform scale
- Remaining gap percentage
- Sentence pause
- Paragraph pause

## Important testing note

This version has been prepared from the supplied v1.4 source, but it has not been run inside REAPER in this environment. Test it first on a duplicated item or a copy of a project. In particular, verify automatic selection changes, each Action List command, and undo behaviour before using it on important recordings.
