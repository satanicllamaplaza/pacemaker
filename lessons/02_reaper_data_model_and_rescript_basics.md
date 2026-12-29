---
project: pacemaker
lesson: 02
title: REAPER Data Model and ReaScript Basics
topics: [reaper_media_items, reaper_takes, rescript_lifecycle, event_loop, lua_tables]
status: unread
updated: 2026-12-29
---

# Lesson 02: REAPER Data Model and ReaScript Basics

## Goal

Understand how REAPER represents tracks, items, and takes, how PaceMaker reads
and validates that data, and how a Lua ReaScript stays alive between frames.

## Big picture

REAPER exposes its project through a C-style API. A Lua ReaScript asks for
objects by pointer or index, reads properties by name, and calls functions to
change them. Items live on tracks; each item has one or more takes, position,
length, fade settings, and selection state.

PaceMaker only edits one item at a time, so it builds its state around the
selected item, its active take, the item's timeline position and length, and
the audio analysis derived from that take. Before every edit it re-checks those
identities because REAPER lets the user change the project while the script is
running.

## Key terms

- **Timeline time vs source time** — an item's `D_POSITION` and `D_LENGTH` are
  on the project timeline; a take's `D_STARTOFFS` is an offset into its media
  source.
- **Active take** — the take REAPER currently uses for an item. Its audio is
  what PaceMaker analyses.
- **Pointer validation** — checking that a stored REAPER object pointer still
  refers to a live object of the expected type before using it.
- **`reaper.defer`** — schedules a Lua function to run again on a later REAPER
  UI cycle. PaceMaker's main loop uses this instead of blocking.
- **Lua table** — the main data structure for records and lists; PaceMaker uses
  arrays of measurement and region records.

## Diagram

```text
Project
 └── Track
      └── MediaItem (D_POSITION, D_LENGTH, fades, selection)
           └── Take (active/inactive, audio or MIDI, D_STARTOFFS, D_PLAYRATE)
                └── audio source

PaceMaker state:
  item, take, item_start, item_length, measurements[], regions[]
```

## How it works in this project

### Items and takes

PaceMaker reads item properties through `reaper.GetMediaItemInfo_Value` and
take properties through `reaper.GetMediaItemTakeInfo_Value`. The most important
fields are:

| Property | Where | Meaning |
| --- | --- | --- |
| `D_POSITION` | item | Start on the project timeline |
| `D_LENGTH` | item | Length on the timeline |
| `D_FADEINLEN`, `D_FADEOUTLEN` | item | Fade lengths in seconds |
| `D_STARTOFFS` | take | Start offset into the source media |
| `D_PLAYRATE` | take | Playback rate (affects how timeline trims map to source offsets) |
| `B_REVERSE` | take | Whether the take is reversed |

The main script requires `CountSelectedMediaItems(0) == 1`, checks
`TakeIsMIDI(take)` before analysis, and uses `ValidatePtr2(0, ptr, "MediaItem*")`
before trusting stored item pointers. Trimming walks every take on the item,
refuses MIDI, reversed, or stretch-marked takes, and keeps every take's source
offset aligned with the timeline trim.

### Lua tables as the data model

Analysis results live in plain Lua arrays. Each measurement record holds
`offset`, `rms`, `rms_db`, and `peak`; each region record holds start/end
offsets, nominal boundaries, raw boundaries, and length. This keeps the audio
analysis separate from REAPER object pointers: regions use item-relative
seconds, so they can still be interpreted after the item is moved (as long as
its length and content are unchanged).

### Script lifecycle and the event loop

The script is a single Lua chunk executed from top to bottom: it loads settings,
scans the current selection, calls `gfx.init`, defines `main_loop`, and calls
`main_loop()` once. Each pass handles input, updates selection analysis and
external commands, redraws the window, and calls `reaper.defer(main_loop)` to
run again later.

There are no worker threads. A long analysis therefore runs synchronously
inside one loop pass and temporarily stops window redraws. PaceMaker mitigates
this with the 60-second scan limit, incremental heartbeat updates used by the
Action scripts, and checks that keep the analysis safe if selection changes
afterward.

## Why we chose it / tradeoffs

- **Item-relative analysis:** storing measurement offsets relative to the item
  makes trim and cut math independent of the item's current timeline position.
- **Pointer re-validation:** because the user can delete or replace items while
  a Lua script is running, checking selection, active take, and length before
  each edit is safer than assuming state is still valid.
- **`defer` loop instead of blocking UI:** REAPER remains responsive between
  frames, and the script can close cleanly when `gfx.getchar()` returns a
  negative value.
- **Lua-only implementation:** no external dependencies; the whole tool runs
  inside REAPER's Lua environment.

## Common gotchas

- Item length can change after analysis. PaceMaker treats a length difference
  larger than `0.000001` seconds as stale and refuses the edit.
- Moving an item does not invalidate item-relative offsets, but its timeline
  position must be refreshed before calculating split points.
- A take's source offset is not the same as its item's timeline position.
- `reaper.defer` callbacks must schedule themselves again; forgetting the final
  `defer` call ends the script after one frame.
- Lua arrays are 1-based; REAPER sample buffers and chunk indices also start at
  1 in Lua, which matters when reading audio windows.

## Check yourself

- What is the difference between `D_POSITION` on an item and `D_STARTOFFS` on a
  take?
- Why does PaceMaker validate a stored `MediaItem*` pointer again right before
  editing?
- Why can a long scan briefly freeze the floating window even though the script
  uses `reaper.defer`?
- Why are region offsets stored in item-relative seconds instead of project
  timeline seconds?

## Optional hands-on

In REAPER's Action List, run a small test ReaScript that prints the selected
item's `D_POSITION`, `D_LENGTH`, and `D_STARTOFFS` values. Move the item on the
timeline and compare which values change and which stay the same.
