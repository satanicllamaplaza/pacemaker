---
project: pacemaker
lesson: 09
title: Clip Spacing Presets and Persistent Settings
topics: [interval_query, settings_persistence, input_validation, text_input, transactional_edits]
status: unread
updated: 2026-12-29
---

# Lesson 09: Clip Spacing Presets and Persistent Settings

## Goal

Understand how PaceMaker finds the preceding clip on a track, moves the selected
clip to a configured sentence or paragraph pause, edits preset values from the
keyboard, and saves validated settings between REAPER sessions.

## Big picture

Two small workflows make PaceMaker practical during a long editing session:

1. **Clip spacing presets** — select a clip and apply a sentence pause or
   paragraph pause. PaceMaker finds the nearest preceding clip on the same track,
   moves the selected clip to start that many milliseconds after the preceding
   clip ends, and wraps the move in one undo point.
2. **Persistent settings** — detection thresholds, waveform scale, fades,
   spacing values, and the intelligent-boundaries checkbox are saved to REAPER's
   ExtState storage so the tool remembers them across runs. Settings are clamped
   to their valid ranges when loaded, so corrupt or old values cannot produce
   invalid behavior.

## Key terms

- **Preceding clip** — among items on the same track that start before the
  selected item, the one with the latest ending position (start + length).
- **Spacing preset** — the sentence or paragraph pause length in milliseconds
  used as the gap after the preceding clip.
- **ExtState** — REAPER's key/value storage API. PaceMaker uses persistent keys
  for settings and non-persistent keys for the live Action List command bridge.
- **Focus commit** — finishing a preset text edit when the user presses Enter or
  clicks outside the field.
- **Validation/clamping** — converting stored strings to numbers and limiting
  them to a known range with fallback defaults.

## Diagram

```text
CLIP SPACING PRESET
selected item on track
  │
  ├── scan all items on same track:
  │      candidate.start < selected.start?
  │      keep candidate with latest candidate.end
  │
  ├── target = preceding_end + pause_ms / 1000
  │
  ├── Undo_BeginBlock2 → set D_POSITION → Undo_EndBlock2
  │        (restore old position if setter fails)
  │
  └── rescan selected clip automatically

PERSISTENT SETTINGS
startup: GetExtState → tonumber → clamp → defaults
edits:   SetExtState(..., persistent = true)
```

## How it works in this project

The functions are `find_preceding_item()`, `apply_clip_spacing_preset()`,
`commit_preset_field()`, `handle_preset_keyboard()`, `save_settings()`, and
`load_settings()` in [`PaceMaker.lua`](../PaceMaker.lua).

### Finding the preceding clip

`find_preceding_item(selected_item, known_track)`:

1. Gets the selected item's track and position.
2. Iterates every item on that track except the selected item.
3. Keeps candidates whose `candidate_start < selected_position`.
4. Among those, picks the one with the greatest `candidate_end`
   (`candidate_start + candidate_length`).

This handles overlapping or out-of-order clips on a track: "preceding" means
ending last among clips that begin before the selected item, not merely the
previous index in the track's item array. The function returns the chosen item,
its end time, and the selected item's position.

### Applying the spacing preset

`apply_clip_spacing_preset(pause_ms)`:

1. Commits any active text field first.
2. Requires exactly one selected, valid item and a track.
3. Finds the preceding item. If none exists, sets a status message and returns.
4. Computes `target_position = previous_end + pause_ms / 1000`.
5. Opens one undo block and disables UI refresh.
6. Moves the item with `SetMediaItemInfo_Value(selected_item, "D_POSITION",
   target_position)`.
7. If the setter fails, tries to restore the original position and closes the
   undo block as cancelled.
8. On success closes the undo block with a descriptive name, updates the
   arrangement, and rescans the selected item.

It does not use ripple editing and does not check for collisions with clips
later on the track. It moves the selected item only.

### Editing preset milliseconds

The two presets are editable fields drawn directly in the `gfx` window. The
keyboard state machine in `handle_preset_keyboard()`:

- when a field gains focus, starts with its current number as the buffer;
- on the first digit typed, clears the buffer and starts entering digits;
- accepts ASCII digits 0–9 up to 5 characters;
- Backspace/Delete removes digits from the buffer;
- Enter (13) commits the value;
- Esc (27) cancels the edit and restores the normal display;
- clicking the other field or elsewhere in the window commits the current field
  before moving focus.

`commit_preset_field()` converts the buffer to a number, ignores non-numeric
input, rounds to the nearest integer, clamps to 0–10000 ms, stores it in the
corresponding preset variable, and saves settings. This is a small text-input
control implemented with `gfx.getchar()` and no OS widget toolkit.

### Persisting settings

`save_settings()` writes nine keys with `reaper.SetExtState(EXT_SECTION, key,
value, true)` (persistent):

| Key | Loaded/clamped range |
| --- | --- |
| `threshold_db` | -80 to -20 |
| `minimum_length_ms` | 50 to 1000, rounded integer |
| `transition_ms` | 0 to 200, rounded |
| `waveform_scale` | 0.5 to 12.0 |
| `remaining_gap_percent` | 0 to 100, rounded |
| `sentence_pause_ms` | 0 to 10000, rounded |
| `paragraph_pause_ms` | 0 to 10000, rounded |
| `fade_ms` | 0 to 100, rounded |
| `intelligent_boundaries` | `"1"` / `"0"` boolean mapping |

`load_settings()` reads each key with `GetExtState`, converts with `tonumber`,
falls back to the built-in default when missing/non-numeric, and clamps to the
range. It is called once at startup; `save_settings()` is called immediately
after load to materialize defaults, and again on slider release, checkbox toggle,
text-field commit, and script close.

`EXT_SECTION` is intentionally kept stable (`PaceMaker_v15`) so settings and
existing Action List command scripts continue to work across releases. The
command bridge uses the same section name for transient keys, but with
`persistent = false`.

## Why we chose it / tradeoffs

- **Latest-ending preceding clip:** matches the natural spoken-word layout
  where clips on a track may overlap slightly; "previous" means the clip that
  currently leaves the most recent audio before the selected clip.
- **No collision resolution:** moving a clip can overlap later clips. Resolving
  that would require broader project policy (rippling, shifting chains), so
  PaceMaker intentionally leaves it to the user.
- **One undo point per spacing move:** consistent with trim and Cut & Scoot, and
  makes A/B testing pause lengths easy.
- **Rescan after move:** keeps the waveform/regions in sync with the clip's new
  position and any analysis that depends on item state.
- **ExtState instead of a config file:** no file paths or permissions to manage,
  and persistent settings survive REAPER restarts automatically.
- **Clamp on load:** settings can outlive versions; clamping ensures values stay
  in ranges the UI and analysis code expect.

## Common gotchas

- The preceding clip is chosen by latest **end** among candidates that start
  before the selected clip, not by track item order.
- Pressing Enter while a preset field is focused commits the value; pressing Esc
  discards the edit. Clicking elsewhere commits.
- A spacing move does not ripple later clips and does not report collisions.
- The action requires exactly one selected item and at least one preceding clip
  on the same track; otherwise it sets a status message and does nothing.
- Settings are read once at startup; external changes to ExtState while the
  window is open are not picked up automatically.
- The settings namespace and command namespace share the same string; keep
  persistent keys and transient command keys distinct.

## Check yourself

- How does `find_preceding_item()` choose between two clips that both start
  before the selected item?
- What happens when a preset field has focus and the user types the first digit?
- Which settings are clamped on load, and why is clamping important?
- Why is the spacing move wrapped in its own undo block?
- Why does PaceMaker rescan the clip after applying a spacing preset?

## Optional hands-on

Place two clips on one track, select the second, and apply the sentence preset.
Observe its new position and single undo point. Then click the sentence value
field, type a new number, press Enter, and restart REAPER to confirm the new
preset persists. Try clicking the field and pressing Esc to see the edit cancel.
