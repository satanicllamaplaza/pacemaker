---
project: pacemaker
lesson: 04
title: Quiet Region Detection and Edge Trim Math
topics: [amplitude_thresholding, audio_region_detection, transition_margin, edge_trimming, windowing]
status: unread
updated: 2026-12-29
---

# Lesson 04: Quiet Region Detection and Edge Trim Math

## Goal

Understand how PaceMaker turns a list of 10 ms RMS measurements into editable
quiet regions, why internal gaps and clip edges are calculated differently, and
how the transition setting protects the cut boundaries.

## Big picture

The analysis pass produces a level measurement for every 10 ms window. The next
step is binary classification: a window is **quiet** when its `rms_db` is at or
below **Maximum volume**. Consecutive quiet windows form a candidate quiet
region.

Two rules turn raw runs into editable regions:

- A region must be long enough (`Minimum region length`) to count for Cut &
  Scoot.
- A region must not touch the item's absolute start or end. Edge quiet belongs
  to Trim Clip Edges instead, which uses its own calculation and intentionally
  ignores Minimum region length.

Both kinds of region then shrink inward by **Transition duration** to leave a
few milliseconds of safety margin around the loud audio. This margin prevents
cuts from landing right on the edge of a breath, consonant, or reverb tail.

## Key terms

- **Maximum volume** — the RMS threshold in dBFS (default -55 dBFS). At or below
  this level, a window is quiet.
- **Minimum region length** — the shortest raw quiet span that becomes an
  internal Cut & Scoot region (default 250 ms).
- **Transition duration** — safety margin removed from each side of a detected
  quiet region before editing (default 50 ms).
- **Raw region** — the full quiet span found directly from window measurements.
- **Editable / safe region** — the inner portion after transition margins are
  applied.
- **Edge region** — quiet audio touching the item's absolute start or end.
  These are never added to the internal `regions` list.

## Diagram

```text
Windows:   loud  quiet quiet quiet quiet quiet  loud
                  └──────── raw quiet region ────────┘
                  │← transition →│          │← transition →│
                                 └─ safe region ─┘

If raw region touches item start/end:
  → handled only by Trim Clip Edges (separate calculation)
If fully internal and raw length >= Minimum region length:
  → stored in regions[] for Cut & Scoot
```

## How it works in this project

The main function is `rebuild_regions()` in
[`PaceMaker.lua`](../PaceMaker.lua); the edge calculation is
`calculate_edge_trim_amounts_raw()`.

### Building internal regions

1. Convert settings from milliseconds to seconds (`minimum_length_ms / 1000`,
   `transition_ms / 1000`).
2. Iterate the `measurements` array. Each window is quiet when
   `rms_db <= threshold_db`.
3. Start a region at the first quiet window's `offset`; extend `region_end` with
   each consecutive quiet window.
4. When a loud window or the end of the item is reached, `finish_region()`
   checks:
   - `raw_length = region_end - region_start`;
   - `touches_item_edge` is true when `region_start <= EDGE_EPSILON` or
     `region_end >= item_length - EDGE_EPSILON`;
   - the region is kept only when `raw_length >= minimum_length` **and** it
     does not touch an edge.
5. Apply the transition margin inward:
   - `safe_start = region_start + transition`;
   - `safe_end = region_end - transition`.
   A region is stored only if `safe_end > safe_start`.
6. Each stored region records `start_offset`/`end_offset` (safe boundaries),
   `nominal_start_offset`/`nominal_end_offset` (same values before optional
   refinement), `raw_start`/`raw_end` (untrimmed quiet span), and `length`.

The `regions` array is therefore the **internal gap list**. Edge regions cannot
leak into Cut & Scoot, even when Transition duration is set to zero.

### Clip-edge trim calculation

`calculate_edge_trim_amounts_raw()` works from the same measurements but answers
a different question: how much quiet audio is at the absolute start and end of
the item?

1. Find the first and last window whose `rms_db > threshold_db` (the first and
   last loud windows).
2. If no loud window exists, the whole item is below threshold: report
   `has_loud_audio = false`, so Trim Clip Edges refuses to erase the clip.
3. Otherwise:
   - `leading_quiet_end` = offset of the first loud window;
   - `trailing_quiet_start` = end of the last loud window, clamped to item
     length.
4. Apply the transition margin:
   - `trim_start = max(0, leading_quiet_end - transition)`;
   - `trim_end = max(0, item_length - trailing_quiet_start - transition)`.
5. Ignore trims smaller than one 10 ms window to avoid sub-window rounding
   artifacts.

This calculation intentionally **does not use Minimum region length**. A tiny
leading silence is still removable from an edge even if it is too short to be a
Cut & Scoot gap. The preview uses the same function as the edit, so the orange
edge highlight matches exactly what Trim Clip Edges will remove.

### Settings that drive this stage

| Setting | Range | Role here |
| --- | --- | --- |
| Maximum volume | -80 to -20 dBFS | Quiet/loud classification |
| Minimum region length | 50 to 1000 ms | Filters internal regions only |
| Transition duration | 0 to 200 ms | Inward safety margin; also sets refinement search band |

## Why we chose it / tradeoffs

- **Separate edge and internal logic:** trimming the start/end is conceptually
  different from cutting internal pauses. Splitting the math keeps Cut & Scoot
  from accidentally deleting edge audio and lets edge trim respond even to short
  silence.
- **Minimum length only for internal gaps:** tiny internal quiet spots are often
  breaths or consonants that should not create cuts; edge silence is safe to
  trim regardless of length.
- **Transition margin on both types:** cutting directly at the detected boundary
  risks clipping a soft breath tail or leaving an audible transition. Trimming
  inward gives a safety buffer; boundary refinement can then search that band
  for a quieter location.
- **All below threshold means "do nothing" for edges:** deleting a completely
  quiet item would be destructive and likely unintended, so Trim Clip Edges
  reports that nothing was trimmed.

## Common gotchas

- The threshold compares each window's **RMS dBFS**, not peak level.
- A quiet region that touches the item edge is excluded from `regions`; moving
  Transition duration does not turn it into an internal gap.
- If `transition_ms` is too large for a short region, `safe_end <= safe_start`
  and the region disappears entirely.
- The first/last loud window defines edge trim; if the item starts or ends loud,
  that side's trim is zero.
- Changing any of these sliders calls `rebuild_regions()`, so the preview and
  button availability update live, but the project media is untouched.

## Check yourself

- Why does Trim Clip Edges ignore Minimum region length while Cut & Scoot uses
  it?
- What happens to an internal quiet region if Transition duration is larger
  than half its length?
- How does PaceMaker decide that an item is entirely quiet, and what does it do
  with that result?
- Why is `trim_start` based on the first loud window rather than the first quiet
  window?

## Optional hands-on

Select a clip with a short silence before speech and a short pause inside the
speech. With Minimum region length at 250 ms, observe which regions appear.
Then raise Minimum region length above the length of the internal pause and see
which highlighted region disappears while the edge trim remains available.
