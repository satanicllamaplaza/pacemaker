---
project: pacemaker
lesson: 01
title: What PaceMaker Does
topics: [audio_editing_workflow, non_destructive_editing, analysis_preview_edit, reaper_media_items, undo_model]
status: unread
updated: 2026-12-29
---

# Lesson 01: What PaceMaker Does

## Goal

Understand the problem PaceMaker solves in spoken-word audio editing and the
overall flow from selecting a clip to previewing quiet regions to performing a
deliberate edit.

## Big picture

Spoken-word recordings often contain long pauses, breaths, and room tone before
or between sentences. Tightening that audio by hand means repeatedly listening,
finding quiet spans, trimming edges, cutting internal gaps, and setting pauses
between clips. PaceMaker turns that into an inspect-then-act workflow:

1. Select one audio item in REAPER.
2. PaceMaker analyses it and draws quiet regions on a waveform preview.
3. Adjust detection settings if needed.
4. Run an edit explicitly: trim quiet clip edges, cut and compress internal
   gaps, or apply a sentence/paragraph spacing preset.

Analysis is read-only. Nothing in the project changes until the user runs an
editing action.

## Key terms

- **Media item** — a clip placed on a REAPER track, with a position and length
  on the project timeline.
- **Take** — an audio (or MIDI) source inside an item. An item can hold multiple
  takes; PaceMaker works on the active take for analysis and validates all takes
  before trimming.
- **Quiet region** — a span of audio whose short-window RMS level stays at or
  below the Maximum volume threshold long enough to matter.
- **Internal gap** — a quiet region that lies strictly inside the item, away
  from its absolute start/end. Cut & Scoot edits these.
- **Clip edge trim** — removing quiet audio from the very beginning and/or end
  of an item. Trim Clip Edges handles this; it ignores Minimum region length.
- **Spacing preset** — moving the selected item so it starts a configured pause
  after the nearest preceding clip on the same track.
- **Fade** — a short automatic fade applied at newly cut boundaries so edits do
  not click.

## Diagram

```text
PaceMaker.lua (main floating window)
  ├── selection monitor ──► audio analysis ──► waveform preview + quiet regions
  │                                             │
  │                     ┌───────────────────────┼───────────────────────┐
  │                     ▼                       ▼                       ▼
  │               Trim Clip Edges          Cut & Scoot          Spacing presets
  │                                                     (move item after previous clip)
  │
  └── Action List bridge ◄── Actions/*.lua (keyboard shortcuts)
```

## How it works in this project

- [`PaceMaker.lua`](../PaceMaker.lua) contains the floating window, analysis
  engine, preview, and all editing actions.
- [`Actions/`](../Actions/) contains five small scripts that send commands to
  the running main script. They never edit audio themselves.
- The workflow and current feature set are summarized in the
  [project README](../README.md).
- The main script analyses the one selected audio item automatically, with a
  short delay after selection changes. It refuses items longer than 60 seconds.
- The waveform preview shows peak bars plus orange highlights for editable
  internal regions and clip-edge trim regions.
- Editing buttons are enabled only when the current analysis and selection make
  the operation valid. Destructive edits create one undo point and re-scan
  afterward.

## Why we chose it / tradeoffs

- **Single selected item:** analysis, preview, and edits stay unambiguous. Multi
  item editing would require coordinating many analyses and user intentions.
- **Read-only analysis first:** the user sees exactly what would change before
  committing an edit; analysis never trims, splits, deletes, or moves media.
- **60-second limit:** prevents a long file from freezing REAPER while Lua reads
  samples in the main script loop.
- **No ripple editing:** Cut & Scoot and spacing presets move items directly
  instead of changing project ripple state, which keeps behavior predictable.
- **Separate pieces after Cut & Scoot:** surviving audio remains editable as
  individual items rather than one complex take with edits hidden inside it.
- **Explicit commands:** the five Action List scripts let the user assign
  shortcuts, but the main script must be running so safety checks and the
  heartbeat still apply.

## Common gotchas

- Selecting nothing or several items clears the analysis; exactly one audio
  item is required.
- A MIDI take, a clip longer than 60 seconds, or an item with an unsupported
  take layout (for example reversed audio or stretch markers) will be refused
  or left untouched.
- The waveform highlight is a preview based on current settings. Changing a
  slider rebuilds the regions and changes what the next edit will do.
- The tool edits the selected item only. It does not resolve collisions with
  later clips when moving an item.
- Test on a duplicated item or a copy of a project before using it on important
  recordings.

## Check yourself

- Why is the analysis pass described as read-only, and which actions actually
  change the project?
- What is the difference between an internal gap region and a clip-edge trim
  region?
- Why does PaceMaker refuse clips longer than 60 seconds?
- Which script performs the edit: the Action List shortcut script or the main
  `PaceMaker.lua` script?

## Optional hands-on

Open the [project README](../README.md), select one short audio item in REAPER,
and follow the suggested workflow. Watch the waveform highlights change after
moving the Maximum volume or Transition duration slider.
