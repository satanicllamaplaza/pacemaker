---
project: pacemaker
lesson: 10
title: Building the Floating UI with gfx
topics: [immediate_mode_ui, hit_testing, custom_layout, keyboard_input, reaper_gfx]
status: unread
updated: 2026-12-29
---

# Lesson 10: Building the Floating UI with gfx

## Goal

Understand how PaceMaker builds a complete resizable analysis window using
REAPER's immediate-mode `gfx` drawing API: layout, waveform preview, sliders,
buttons, checkboxes, hit-testing, keyboard text entry, and the draw loop.

## Big picture

PaceMaker has no HTML, Qt, or LVGL widget tree. Every frame, the script reads
the current window size and mouse/keyboard state, decides what each control
looks like, draws the entire window with `gfx` primitives, and schedules the
next frame with `reaper.defer`.

This is an **immediate-mode UI**: there are no persistent button or slider
objects. The UI's state lives in Lua variables (`threshold_db`, `active_slider`,
`preset_field_focus`, etc.), and `draw_*` functions derive visible state from
those variables every pass. Mouse clicks are matched against rectangles computed
by `get_layout()`.

The layout is built from the bottom up so that action buttons remain visible at
any supported window height, while the waveform preview absorbs leftover
vertical space.

## Key terms

- **Immediate-mode UI** — a UI style where the whole interface is drawn from
  current state each frame instead of retaining widget objects.
- **`gfx`** — REAPER's script graphics API for opening a window and drawing
  lines, rectangles, and text.
- **Layout rectangle** — computed coordinates (`get_layout()`) reused by both
  drawing and hit-testing so visuals and click areas line up.
- **Hit-testing** — checking whether a mouse position falls inside a control's
  rectangle (`point_inside()`).
- **Mouse edge detection** — comparing the current mouse button state with the
  previous frame's state to detect a new click rather than a held button.

## Diagram

```text
reaper.defer main_loop
  │
  ├── gfx.getchar() < 0? ──► save settings, clear heartbeat, cleanup, quit
  ├── clamp window to minimum 600×640
  ├── update_command_heartbeat()
  ├── update_selection_analysis()
  ├── process_external_command()
  ├── handle_mouse()
  ├── handle_preset_keyboard(character)
  ├── draw_gui()
  │      ├── draw_background()
  │      ├── draw_header()
  │      ├── draw_waveform(layout)
  │      ├── draw_controls(layout, availability)
  │      └── gfx.update()
  └── reaper.defer(main_loop)
```

## How it works in this project

The UI code is in [`PaceMaker.lua`](../PaceMaker.lua), starting with
`reaper.gfx` initialization near the end of the file and spread through the
`draw_*` and `handle_*` functions.

### Window setup and frame loop

```lua
gfx.init(SCRIPT_NAME .. " - v" .. VERSION, INITIAL_WIDTH, INITIAL_HEIGHT, 0)
```

The window opens at 1000×720 and is clamped to at least 600×640. The main loop:

1. Calls `gfx.getchar()`. A negative character result means the window was
   closed; the script saves settings, clears its running/heartbeat/command
   ExtState keys, destroys any accessor, quits `gfx`, and returns without
   deferring.
2. Processes heartbeat, selection analysis, and external Action List commands.
3. Handles mouse input and keyboard text entry.
4. Redraws the whole window via `draw_gui()`, ending with `gfx.update()`.
5. Calls `reaper.defer(main_loop)` to run again next frame.

### Bottom-up layout

`get_layout()` uses the current `gfx.w` and `gfx.h` with a 28 px margin:

- Action buttons (Rescan, Trim Clip Edges, Cut & Scoot) are 38 px tall and sit
  28 px from the bottom. They are always visible.
- Two preset groups (input field + APPLY button) sit just above the action
  buttons.
- The detection/boundary/fade settings block is anchored above the presets
  (294 px tall).
- The waveform preview occupies whatever vertical space remains between the
  header and the controls, down to a minimum of 30 px.

Widths are derived from `content_width` and shared gaps so controls line up at
different window sizes. Each control's rectangle is stored in the layout table
and reused by `handle_mouse()` for hit-testing.

### Drawing controls

- `draw_slider(label, value_text, x, y, w, normalized)` draws a label, track,
  filled portion, and value text. Slider normalized values map to their real
  ranges: threshold -80..-20 dBFS, minimum length 50..1000 ms, transition
  0..200 ms, waveform scale 0.5..12×, remaining gap 0..100%, fade 0..100 ms.
- `draw_button(label, x, y, w, h, enabled, highlighted)` uses different colors
  for enabled versus disabled; disabled buttons simply ignore clicks.
- `draw_checkbox(label, checked, helper_text)` draws the Intelligent boundaries
  toggle and its helper line.
- `draw_preset_group()` draws the sentence/paragraph millisecond field, cursor
  when focused, and its APPLY button.

### Waveform preview

`draw_waveform(layout)` draws:

1. A dark background rectangle and border.
2. Internal quiet regions as orange overlays spanning each region's offset/length
   proportion of the preview width.
3. Clip-edge trim previews from `calculate_edge_trim_amounts()`, using the same
   values the trim action will apply.
4. A center line.
5. A vertical peak bar for each measurement record: `peak * waveform_scale`
   clamped to 0..1, centered on the middle line.
6. A label, "WAVEFORM PREVIEW".

The preview therefore shows both detection regions and an actual waveform
sketch built from the same 10 ms measurement pass used for analysis.

### Mouse interaction

`handle_mouse()` computes `clicked = left_down and not previous_mouse_down` and
`previous_mouse_cap` stores the button state for the next frame. It uses
`point_inside(mouse_x, mouse_y, ...)` against layout rectangles:

- Sliders: clicking or dragging sets `active_slider`, whose normalized value is
  converted back to the setting. On release, settings are saved.
- Checkbox: toggles `intelligent_boundaries`, rebuilds regions, saves settings.
- Action buttons: call only when `availability.*` is true.
- Preset fields and APPLY buttons: manage focus and call
  `apply_clip_spacing_preset()`.
- Clicking elsewhere commits an active preset text field before switching
  focus.

### Keyboard text entry

`handle_preset_keyboard(character)` implements a small text field without a
widget library: digits append to `preset_field_buffer`, Backspace/Delete trims,
Enter commits, and Esc cancels. The cursor is drawn as a `"|"` at the right edge
of the focused field. Focus changes and clicks elsewhere go through
`commit_preset_field()`, which clamps and saves the value.

### Button availability

Each frame `draw_gui()` calls `get_action_availability()` and passes the flags
into `draw_controls()`. Buttons are drawn enabled only when the associated
operation is possible; clicks are also guarded in `handle_mouse()`. This keeps
the UI honest without doing expensive work just to draw a disabled control.

## Why we chose it / tradeoffs

- **Immediate mode over retained widgets:** PaceMaker needs only one custom
  window with a specific arrangement and waveform preview. Drawing it directly
  avoids a GUI toolkit and makes dynamic enabling and preview updates simple.
- **Shared layout for drawing and clicks:** defining rectangles once per frame
  avoids mismatches between where a button is drawn and where it can be
  clicked.
- **Bottom-up layout:** the critical action buttons never scroll off-screen when
  the user shrinks the window; only the waveform preview gets smaller.
- **Reuse of measurement and trim calculations:** the preview is not a separate
  approximation; it uses the same `measurements`, `regions`, and edge-trim
  functions as the editing actions.
- **Custom text field:** `gfx` has no native text-input widget, so the preset
  fields implement focus, buffering, commit, and cancel in a few small
  functions.

## Common gotchas

- Clicking a slider once starts a drag; settings are saved when the mouse is
  released, not on every mouse movement during the drag.
- `gfx.getchar()` consumes one character per frame; keyboard text entry only
  works while the window has focus.
- The preset field commits when focus changes, such as clicking the other field
  or elsewhere in the window.
- The waveform preview draws peak bars, not RMS bars. Peak controls the visual
  waveform; RMS controls quiet-region detection.
- Changing settings rebuilds regions and updates the preview immediately, even
  before an edit action is run.
- The minimum window size prevents controls from overlapping at small heights;
  resizing larger only gives the waveform more room.

## Check yourself

- What makes this UI "immediate mode" rather than a retained widget tree?
- Why does `get_layout()` need to be shared by both drawing and mouse handling?
- Where does the waveform preview get its bar heights, and where do the orange
  region highlights come from?
- How does the script know the difference between a new click and a held mouse
  button?
- What happens to an edited preset value when the user clicks outside the field
  versus presses Esc?

## Optional hands-on

Run PaceMaker, resize the window shorter and taller, and watch which region
absorbs the changing height. Drag the Maximum volume slider and observe the
orange region highlights change before any editing action is run. Click the
sentence pause field, type `500`, press Enter, and confirm the display updates.
