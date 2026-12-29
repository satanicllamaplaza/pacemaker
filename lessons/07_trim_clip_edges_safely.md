---
project: pacemaker
lesson: 07
title: Trim Clip Edges Safely
topics: [transactional_edits, audio_fades, playrate, input_validation, reaper_takes]
status: unread
updated: 2026-12-29
---

# Lesson 07: Trim Clip Edges Safely

## Goal

Understand how PaceMaker removes quiet audio from the beginning and end of a
clip while keeping take offsets, fades, undo behavior, and unsupported item
states under control.

## Big picture

Trimming a clip's edge looks simple: move the item start forward and shorten its
length. But an item can contain multiple takes, each with its own source offset
and playback rate. Moving the item start without adjusting every take's
`D_STARTOFFS` would shift the audio inside the item, not trim it. Reversed
takes, stretch markers, and MIDI takes have additional rules and are refused
rather than guessed at.

PaceMaker computes the edge trim from the shared preview calculation, validates
every take, applies all changes inside one undo block, restores old values if
anything fails, clamps new fades so they cannot exceed half a short piece, and
rescans the trimmed item afterward.

## Key terms

- **Edge trim** — quiet audio removed from the absolute start and/or end of the
  item, calculated in lesson 04.
- **Source offset** — `D_STARTOFFS`, the offset into a take's media source.
  Moving the item start by `trim_start` requires adding `trim_start × playrate`
  to every take's source offset.
- **Playrate** — `D_PLAYRATE`; the ratio between timeline time and source time.
- **Fade clamping** — limiting a fade length to at most half the item/piece
  length so fades cannot overlap or consume the whole clip.
- **Undo block** — a REAPER undo transaction. PaceMaker wraps each edit in
  `Undo_BeginBlock2` / `Undo_EndBlock2` so one action creates one undo point.

## Diagram

```text
selected item (validated: single, audio, length matches analysis)
  │
  ├── calculate_edge_trim_amounts()
  │        trim_start, trim_end, has_loud_audio
  │
  ├── reject if: no loud audio / nothing to trim / result < 1 window
  │
  ├── validate every take:
  │        audio, not reversed, no stretch markers,
  │        playrate > 0, readable start offset
  │
  ├── Undo_BeginBlock2 + PreventUIRefresh(1)
  │        D_POSITION += trim_start
  │        each take D_STARTOFFS += trim_start * playrate
  │        D_LENGTH = old_length - trim_start - trim_end
  │        apply new fade on trimmed side(s), clamped to <= half length
  │
  ├── failure → explicitly restore old values, close undo block as cancelled
  └── success → Undo_EndBlock2, UpdateArrange(), rescan the item
```

## How it works in this project

The code lives in `perform_trim_clip_edges()` and
`set_item_fade_length()` in [`PaceMaker.lua`](../PaceMaker.lua). The shared
preview math is `calculate_edge_trim_amounts()`.

### Validation before editing

The function first re-checks the item state: valid pointer, current selection,
active take matches the analysis, and item length still matches the scanned
length within `0.000001` seconds. It refuses to continue if:

- the edge calculation finds no audio above the threshold;
- there is nothing to trim at either end;
- the resulting length would be shorter than one 10 ms window.

### Walking every take

For each take on the item, it refuses unsupported layouts:

- a MIDI take (`reaper.TakeIsMIDI`);
- a reversed take (`B_REVERSE > 0.5`);
- a take with stretch markers (`GetTakeNumStretchMarkers(take) > 0`);
- a missing or non-positive playrate.

For supported audio takes it computes:

```text
new_offset = old_offset + trim_start * playrate
```

The playrate factor matters: if a take plays at 2× speed, trimming 1 second of
timeline consumes 2 seconds of source material. All take offsets are saved with
their old values so a failed edit can restore every one.

### Applying the edit atomically

After a final pointer/selection check, the item's old position, length, fade-in,
and fade-out are saved. The code then:

1. Opens one undo block and disables UI refresh during the multi-step edit.
2. Moves `D_POSITION` forward by `trim_start` if the start was trimmed.
3. Updates every take's `D_STARTOFFS`.
4. Sets the new `D_LENGTH`.
5. Sets `D_FADEINLEN` if the start was trimmed and `D_FADEOUTLEN` if the end
   was trimmed.

Fade lengths are set through `set_item_fade_length()`, which converts the UI's
milliseconds to seconds and clamps the value to

```text
0 <= duration <= item_length * 0.5
```

so a new fade cannot exceed half a short piece or overlap the opposite fade.

### Rollback and undo

If any property setter returns failure after changes have begun, the function
explicitly writes back the saved position, length, both old fade lengths, and
all old take offsets. It then closes the undo block with a "(cancelled)"
description and reports that the clip was restored.

On success it closes the undo block with "PaceMaker: Trim quiet clip edges" and
calls `reaper.UpdateArrange()`. `handle_trim_clip_edges()` then immediately
rescans the selected item so the preview and regions reflect the new shorter
clip, and reports how many milliseconds were trimmed from each side.

### Preview consistency

The waveform preview and Trim Clip Edges both call
`calculate_edge_trim_amounts()`. When Intelligent boundaries is on, that
function returns the refined edge trim values computed by
`update_edge_refinement()`. This means the orange edge highlight always matches
the exact trim the button will apply.

## Why we chose it / tradeoffs

- **Refuse ambiguous take layouts:** reversed takes and stretch markers have
  subtle source-offset and timing interactions. Cancelling with a message is
  safer than silently damaging the edit.
- **Adjust all takes:** keeping inactive takes aligned matters if the user later
  switches takes; only updating the active take would create mismatched offsets.
- **One undo point:** the user can undo an entire trim in one step rather than
  rewinding several property changes.
- **Explicit rollback in addition to undo:** if a setter fails mid-operation,
  restoring the saved values immediately leaves the project in a known state
  even if REAPER's undo behavior is limited.
- **Clamp fades rather than reject:** a tiny remaining piece still gets a safe
  fade length instead of failing the trim.

## Common gotchas

- A trim's source-offset change is multiplied by the take's playrate.
- `D_POSITION` only moves when trimming the start; trimming the end leaves the
  item's start position alone.
- A single failed property setter triggers restoration of *all* saved values,
  including fades and every take offset.
- After trimming, the old analysis is replaced by a fresh scan; selection
  signature state is updated so the selection monitor does not immediately
  rescan again.
- Intelligent boundary refinement can place the cut at a slightly different
  point in the transition band than the nominal trim calculation; the shared
  function ensures preview and edit agree.

## Check yourself

- Why must every take's `D_STARTOFFS` be adjusted when trimming the clip start?
- What happens if the item length is exactly 20 ms and the new fade setting is
  50 ms? How does `set_item_fade_length()` handle it?
- Why does PaceMaker scan the item again immediately after a successful trim?
- Which take layouts cause Trim Clip Edges to cancel, and why?
- Why is the fade only applied on the end(s) that were actually trimmed?

## Optional hands-on

Duplicate a short clip with a few seconds of silence at the start and end. Run
Trim Clip Edges, then open REAPER's undo history and confirm there is one
PaceMaker undo point. Undo it and verify the original start position, length, and
fades return.
