---
project: pacemaker
lesson: 11
title: Action List Bridge, Packaging, and Testing
topics: [command_bridge, heartbeat, deduplication, rescript_lifecycle, testing_destructive_operations, packaging]
status: unread
updated: 2026-12-29
---

# Lesson 11: Action List Bridge, Packaging, and Testing

## Goal

Understand how the five Action List scripts send commands to the running main
script, how heartbeat and timestamp handling keep shortcuts safe, and how the
tool is packaged and tested as a REAPER distribution.

## Big picture

REAPER's Action List treats each loaded Lua file as a separate script with its
own action entry. To assign keyboard shortcuts to PaceMaker operations, the
project provides five tiny scripts in [`Actions/`](../Actions/):

- `PaceMaker_Rescan.lua`
- `PaceMaker_Trim_Clip_Edges.lua`
- `PaceMaker_Cut_and_Scoot.lua`
- `PaceMaker_Sentence_Spacing.lua`
- `PaceMaker_Paragraph_Spacing.lua`

Each action script does not perform editing itself. It checks whether the main
PaceMaker window is running via a heartbeat, writes a timestamped command into
REAPER's ExtState storage, and returns. The main script polls that command slot
each frame, deduplicates it, and runs the corresponding internal action with the
same availability and safety guards as the buttons.

This design keeps one source of truth for editing logic while letting the user
bind shortcuts freely. It also gives a clean failure mode: if the main window
isn't running, the shortcut script shows a message instead of attempting an
edit from a separate context.

## Key terms

- **ExtState** — REAPER's key/value storage. PaceMaker uses a shared section
  name and non-persistent keys for live communication.
- **Heartbeat** — a timestamp the main script refreshes periodically. The action
  scripts treat the main script as running only when this timestamp is recent
  (within 2 seconds).
- **Command message** — a string like `CUT_AND_SCOOT|1700000000.123456789`
  written to the command key.
- **Deduplication** — the main script remembers the last message string so the
  same command is not executed repeatedly on every frame.
- **Action List** — REAPER's list of scripts/actions where each `Actions/*.lua`
  file is loaded separately and assigned a shortcut.

## Diagram

```text
Action List shortcut pressed
        │
        ▼
Actions/PaceMaker_*.lua
  ├── GetExtState("running") == "1"?
  ├── heartbeat age <= 2.0 s?
  │       └── no → ShowMessageBox("PaceMaker is not running...")
  ├── message = COMMAND .. "|" .. formatted current time
  └── SetExtState("command", message, persistent=false)
                             │
                             ▼
PaceMaker.lua main loop
  ├── process_external_command()
  │     ├── message != last_command_message?
  │     ├── parse command before "|"
  │     └── run RESCAN / TRIM_EDGES / CUT_AND_SCOOT / SPACING
  ├── update_command_heartbeat() each frame
  └── heartbeat updates during long scans/refinement too
```

## How it works in this project

### The Action scripts

Each file in [`Actions/`](../Actions/) is about 22 lines and follows the same
pattern:

1. Define the shared section `"PaceMaker_v15"` and a command name (for example
   `TRIM_EDGES`).
2. Read `running` and `heartbeat` with `reaper.GetExtState`.
3. Compare `reaper.time_precise()` with the stored heartbeat. If `running` is not
   `"1"` or the heartbeat is more than 2.0 seconds old, show a message box and
   return.
4. Build a command message with a `%.9f` timestamp appended:
   `command .. "|" .. string.format("%.9f", now)`.
5. Write it with `reaper.SetExtState(section, "command", message, false)`.

The timestamp is the deduplication mechanism: pressing the same shortcut twice
produces two different message strings, so the main script treats the second as
a new command. The action scripts do not call any editing functions themselves.

### Heartbeat and command processing in the main script

`update_command_heartbeat()` writes `running = "1"` and a fresh
`time_precise()` heartbeat with persistent `false`. It runs:

- once at startup;
- every main-loop frame;
- every 32 windows during the initial audio scan;
- every 16 regions during intelligent boundary refinement.

That coverage keeps the 2-second freshness check valid even while a scan blocks
the normal frame loop for a moment.

`process_external_command()` reads the command key each frame. If it is empty or
equals `last_command_message`, it does nothing. Otherwise it stores the message,
extracts the command with `message:match("^([^|]+)")`, and dispatches:

| Command | Main-script action |
| --- | --- |
| `RESCAN` | Force a fresh scan of the selected item |
| `TRIM_EDGES` | Ensure analysis, then Trim Clip Edges |
| `CUT_AND_SCOOT` | Ensure analysis, then Cut & Scoot |
| `SENTENCE_SPACING` | Apply the sentence pause preset |
| `PARAGRAPH_SPACING` | Apply the paragraph pause preset |

The dispatch calls the same handlers used by the buttons, so all validation,
undo, rollback, rescan, and status-message behavior is shared.

At startup the script clears any stale `command` value from a previous
interrupted run. On exit (`gfx.getchar() < 0`) it sets `running = "0"`, clears
the heartbeat and command, destroys any accessor, and quits `gfx`.

### Packaging and installation

PaceMaker is pure Lua with no build step:

- Main script: [`PaceMaker.lua`](../PaceMaker.lua).
- Action shortcut scripts: [`Actions/`](../Actions/).
- Documentation: [`README.md`](../README.md) and this `lessons/` directory.
- Version constants at the top of the main script (`SCRIPT_NAME`,
  `VERSION = "1.0"`).

Installation in REAPER:

1. Extract the folder somewhere convenient.
2. In **Actions → Show action list**, choose **New action → Load ReaScript** and
   load `PaceMaker.lua`.
3. Run the main script once; leave its floating window open.
4. Load each Lua file in `Actions/` the same way.
5. Assign keyboard shortcuts to the five Action List scripts.

The main script must remain running for shortcuts to work; the action scripts
warn otherwise. The action scripts only communicate through ExtState and do not
need to be kept in a particular place, though keeping the repository together is
recommended.

### Testing a destructive audio tool

PaceMaker edits audio and relies on REAPER's undo system, so testing should
happen on duplicated items or a copied project. Important checks:

- automatic analysis after changing selection;
- the 60-second refusal message and no partial analysis;
- each of the five Action List commands;
- Trim Clip Edges and Cut & Scoot on short, edge-case items;
- one undo point per trim, Cut & Scoot, and spacing move;
- rollback behavior when an edit cannot complete (for example unsupported takes
  or forced failures);
- spacing preset text entry and persistence across a REAPER restart;
- selection clearing when zero or multiple items are selected.

## Why we chose it / tradeoffs

- **Five small bridge scripts instead of duplicating logic:** editing rules live
  only in the main script; shortcut scripts are thin command senders.
- **Heartbeat liveness check:** an Action List script cannot know whether the
  main window exists; a recent heartbeat is a simple, reliable signal. Without
  it, a shortcut could silently write a command no one observes.
- **Timestamped messages:** ExtState is level-based, not an event queue. A
  timestamp makes repeated identical commands distinguishable.
- **Non-persistent bridge keys:** commands and heartbeat are session state and
  should not survive REAPER restarts; only settings are persistent.
- **Same section name for settings and commands:** keeps a single compatibility
  namespace (`PaceMaker_v15`) so existing shortcut scripts and saved settings
  continue to work across updates.

## Common gotchas

- The Action List scripts only work while `PaceMaker.lua` is running and its
  heartbeat is fresher than 2 seconds.
- If you press a shortcut and nothing happens, check that the command key is
  being cleared by the main script and that the script is running, not just
  loaded in the Action List.
- Do not change the shared section name without updating every Actions script;
  existing user shortcuts and saved settings depend on it.
- A stale command left from a crashed run is cleared at next startup.
- Testing must use duplicates or project copies; undo rollback is a safety net,
  not permission to test on irreplaceable audio.
- The tool does not resolve collisions with later clips after spacing moves;
  verify arrangement results manually.

## Check yourself

- Why can't the Action List shortcut scripts perform edits directly?
- How does the main script distinguish two presses of the same shortcut?
- How does the script decide that the main PaceMaker window is still running?
- Which keys are persistent and which are session-only, and why?
- What should you test before trusting PaceMaker on an important recording?

## Optional hands-on

Load `PaceMaker.lua` in REAPER's Action List and run it. Then load one
`Actions/*.lua` script, assign a shortcut, and press it while the main window is
open. Close the main window, press the shortcut again, and confirm the warning
message appears. Run the main script on a duplicated item and check the undo
history shows one point for a trim and one for a Cut & Scoot.
