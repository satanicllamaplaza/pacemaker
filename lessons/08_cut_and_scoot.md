---
project: pacemaker
lesson: 08
title: Cut & Scoot: Splitting, Deleting, and Reflowing
topics: [interval_splitting, coordinate_shifting, transactional_edits, audio_fades, reaper_media_items]
status: unread
updated: 2026-12-29
---

# Lesson 08: Cut & Scoot: Splitting, Deleting, and Reflowing

## Goal

Understand how PaceMaker removes internal quiet gaps, compresses each gap to the
configured Remaining gap percentage, moves surviving audio pieces together, and
recovers cleanly if any part of the edit fails.

## Big picture

Cut & Scoot turns the internal quiet `regions` from analysis into a set of edit
boundaries. Each region contributes a start boundary and an end boundary. The
item is split at all boundaries first, producing alternating retained and gap
segments. Gap segments are marked, faded at their new edges, and deleted.
Retained pieces are moved left so that each gap shrinks to the Remaining gap
percentage instead of disappearing completely.

The result is a set of separate media items on the same track, with no ripple
editing. Every surviving piece sits where it belongs in the compressed timeline,
the user's previous item selection is restored, and the surviving pieces from
this edit are selected. The whole operation runs in one undo block; if any step
raises an error, PaceMaker asks REAPER to roll back the incomplete undo block.

## Key terms

- **Editable region** — an internal quiet region whose raw start/end are safely
  away from the item's absolute edges.
- **Boundary** — a split point in item-relative seconds (the start or end of an
  editable region). Boundaries are sorted and deduplicated.
- **Segment** — a piece produced by splitting the item at every boundary. It is
  either a retained (loud) piece or a gap piece.
- **Remaining gap** — percentage of each original gap kept after compression.
  `0%` removes the whole gap; `50%` leaves half; `100%` changes nothing.
- **Compression fraction** — `1 - remaining_gap_percent / 100`.
- **Cumulative shift** — total time removed so far; each surviving piece moves
  left by the shift accumulated from earlier gaps.
- **No ripple editing** — later clips on the track are not automatically moved
  by REAPER; Cut & Scoot only repositions pieces from the selected item.

## Diagram

```text
Original item:
| loud A | quiet gap 1 | loud B | quiet gap 2 | loud C |
0        b1            b2       b3            b4       L

Split at b1,b2,b3,b4 → segments:
[A] [gap1] [B] [gap2] [C]

Delete gaps, shift survivors by compression fraction:

A stays at 0
B moves left by gap1_len * (1 - remaining/100)
C moves left by gap1 + gap2 removed amounts

Result items:
[A] [remaining gap1] [B] [remaining gap2] [C]
```

## How it works in this project

The implementation is `perform_cut_and_scoot()` in
[`PaceMaker.lua`](../PaceMaker.lua).

### 1. Validate and gather regions

The function verifies that the item pointer is valid, regions exist, the selected
item is still the loaded item, and the active take is unchanged. It refreshes
the item's current timeline position (`item_start`) because the item may have
been moved since analysis; its length must still match the scanned length within
`0.000001` seconds.

Editable regions are filtered to those whose `raw_start > EDGE_EPSILON` and
`raw_end < item_length - EDGE_EPSILON`. If none remain, the edit is cancelled
with a message suggesting a larger Transition duration.

The expected removed time is calculated from each region's length:

```text
removed = region.length * (1 - remaining_gap_percent / 100)
```

### 2. Build sorted, unique boundaries

For every editable region, both `start_offset` and `end_offset` are appended to
a boundaries list. The list is sorted, then duplicates within `0.000001` seconds
are collapsed so adjacent/touching regions do not create zero-length segments.

### 3. Snapshot selection and open the transaction

Before editing, `snapshot_item_selection()` records every track/item in the
project along with its selected state. Then the code disables UI refresh and
calls `Undo_BeginBlock2(0)`. The actual edit is wrapped in `pcall()` so any
failure can be caught, reported, and rolled back.

### 4. Split all boundaries before moving anything

The code starts with `current_piece = item`. For each unique boundary it splits
at `item_start + boundary` using `reaper.SplitMediaItem()`. Each split returns
the right-hand piece; the left piece stays `current_piece`. Each resulting
segment records its item pointer and its `start_offset`/`end_offset` within the
original item. After the loop, the final rightmost piece is appended as the last
segment.

Splitting everything before deleting or moving means every boundary refers to
the original item's coordinate system, so shifting later cannot invalidate
positions.

### 5. Classify segments as gaps or retained audio

For each segment, the midpoint is tested against every editable region. If the
midpoint falls inside a region, the segment is marked `is_gap = true`;
otherwise it is retained. Using the midpoint avoids ambiguity for segments that
touch a region boundary.

### 6. Fade cut edges, delete gaps, and accumulate shift

Walking the segments in order:

- For a gap segment, set a fade-out on the previous segment if it is a retained
  piece, and a fade-in on the following segment if it is a retained piece. Fades
  use `set_item_fade_length()` and are clamped to half the segment length.
- Delete the gap segment with `DeleteTrackMediaItem()`.
- Add `gap_length * compression_fraction` to `cumulative_shift`.
- For a retained segment, compute:

```text
new_position = item_start + segment.start_offset - cumulative_shift
```

After all gaps are processed, surviving pieces are moved to their new positions
with `SetMediaItemInfo_Value(item, "D_POSITION", new_position)`.

### 7. Restore selection and close the undo block

`restore_item_selection(snapshot, retained_pieces)` restores the selected state
of all other items and selects the surviving pieces from the edited item. The
undo block is always closed with `Undo_EndBlock2(0, "PaceMaker: Cut & Scoot", -1)`
and `PreventUIRefresh(-1)` re-enables drawing.

If the `pcall` failed and the edit had already changed something, PaceMaker calls
`Undo_DoUndo2(0)` to roll the block back. It reports whether rollback succeeded
and reminds the user to check the project if it did not. `UpdateArrange()` then
redraws the arrangement.

On success, `handle_cut_and_scoot()` clears the analysis, updates selection
signature state, and reports the number of pieces created and seconds
compressed. The old single-item analysis is no longer valid because the item has
become multiple items; the user is prompted to select the next clip.

## Why we chose it / tradeoffs

- **Split first, then move:** all operations use stable original-item offsets;
  splitting after moving would require recalculating coordinates repeatedly.
- **No ripple editing:** Cut & Scoot explicitly positions its own pieces and
  does not rely on REAPER's ripple state, so the result does not disturb other
  tracks or later clips unexpectedly.
- **Separate items as output:** the result stays directly editable and visible
  in the arrangement, matching the "no hidden edits inside takes" approach.
- **Remaining gap percentage:** deleting gaps entirely can make speech feel
  rushed; keeping a controllable fraction preserves natural pacing.
- **Automatic edge fades:** cut boundaries can click without short fades;
  applying fades only at new boundaries keeps existing audio untouched.
- **`pcall` + one undo block:** REAPER edits are not naturally atomic across
  multiple splits, deletes, and moves. Catching errors and rolling back the undo
  block keeps a partial edit from leaving a broken arrangement.

## Common gotchas

- `remaining_gap_percent = 100` removes no time; `0` removes each matching gap
  completely. The code recalculates `cumulative_shift` from the removed fraction,
  not from the full gap length.
- Fades are applied before deletion, to the neighboring retained segment on each
  side of a gap. If two gap segments are adjacent (possible with unusual region
  shapes), the nearest non-gap segment still receives the fade.
- Cut & Scoot only processes internal regions; edge quiet is never removed by
  this action.
- Because there is no ripple editing, later clips are not shifted even if
  surviving pieces now overlap them. Check collisions yourself.
- A failed edit uses REAPER's undo system to roll back; if REAPER cannot roll
  back, stop and inspect the project manually.
- After Cut & Scoot, multiple pieces are selected, so automatic scanning pauses
  until you select one item.

## Check yourself

- Why does the algorithm split all boundaries before deleting or moving
  segments?
- How is a segment classified as a gap, and why use its midpoint?
- What is the difference between `gap_length` and the amount added to
  `cumulative_shift`?
- Why does Cut & Scoot select retained pieces after restoring the previous
  selection?
- What happens if the edit throws an error halfway through? What does the code
  do before and after calling `Undo_DoUndo2(0)`?

## Optional hands-on

Duplicate an item with two clear internal pauses. Set Remaining gap to 50% and
run Cut & Scoot. Count the resulting items and measure one remaining gap. Undo
once and confirm the original single item returns. Then try 0% and 100% on a
duplicate to compare the timeline changes.
