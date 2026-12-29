---
project: pacemaker
lesson: 05
title: Intelligent Boundary Refinement
topics: [boundary_refinement, sliding_window_rms, local_search, audio_region_detection]
status: unread
updated: 2026-12-29
---

# Lesson 05: Intelligent Boundary Refinement

## Goal

Understand how PaceMaker searches around a detected quiet-region boundary for a
quieter cut point using short local RMS windows, and when it falls back to the
nominal boundary.

## Big picture

The 10 ms detection pass gives a region boundary with roughly 10 ms resolution,
and Transition duration shrinks it inward by a safety margin. That nominal
boundary may still land on a faint breath or noise tail inside the transition
band.

With **Intelligent boundaries** enabled (default), PaceMaker examines a small
window of audio around each nominal boundary, scores candidate positions with a
2 ms RMS window, and moves the boundary to the position with the lowest RMS
anywhere in the search band. It is a local search for the quietest cut point,
not a zero-crossing snap.

Each quiet region has two boundaries (start and end), and clip-edge trims can
also have leading and trailing boundaries. The refinement runs on each boundary
independently, with constraints so the start and end of a short region cannot
cross each other.

## Key terms

- **Nominal boundary** — the start/end after thresholding and transition-margin
  trimming, before refinement.
- **Search band** — the range of candidate cut points. It is twice Transition
  duration wide, centered on the nominal boundary.
- **RMS scoring window** — a short 2 ms window centered on each candidate
  position, used to compare candidates.
- **Candidate step** — how far the search moves between positions (1 ms).
- **Fallback** — returning the nominal boundary when the accessor or read is
  unavailable.

## Diagram

```text
Transition band (width = 2 × transition_ms)
|--------------------------|--------------------------|
raw quiet start            nominal boundary           quiet interior
        search_start ──►           │           ◄── search_end
                           candidates every 1 ms
                     each scored with 2 ms RMS window
                                  │
                         pick absolute lowest RMS
                                  ▼
                      refined start boundary

End boundary gets its own search, constrained to stay
beyond the region midpoint.
```

## How it works in this project

The core is `find_quietest_boundary()` plus the refinement block in
`rebuild_regions()` and `update_edge_refinement()` in
[`PaceMaker.lua`](../PaceMaker.lua).

### Constants

| Constant | Value | Meaning |
| --- | --- | --- |
| `REFINEMENT_WINDOW_MS` | 2 ms | RMS scoring window for each candidate |
| `REFINEMENT_STEP_MS` | 1 ms | Candidate spacing |
| `expanded_transition` | `transition × 2` | Width of the search band |

At 48 kHz, a 2 ms window is 96 frames per channel, and the candidate step is 48
frames.

### Internal region refinement

After all safe regions are built, the code creates one temporary refinement
accessor for the take. For each region:

- `midpoint = (nominal_start + nominal_end) / 2`.
- The **start** search runs from `raw_start` up to
  `min(raw_start + 2 × transition, midpoint - 1 ms)`.
- The **end** search runs from
  `max(raw_end - 2 × transition, midpoint + 1 ms)` up to `raw_end`.
- The nominal boundary sits at the center of its band: half the search area
  reaches toward the quiet-region interior, half reaches toward the raw edge.
- Constraining the searches around the midpoint guarantees start and end cannot
  cross on a short region.

For each boundary, `find_quietest_boundary()`:

1. Centers its scoring window on each candidate boundary from search start to
   search end.
2. Reads a small audio buffer covering the whole band once, plus a margin for
   edge candidate windows.
3. For every candidate, sums squares over the 2 ms × 2 channel window and
   computes RMS and dBFS.
4. Chooses the candidate with the **absolute lowest RMS**, regardless of how
   far it is from the nominal boundary.
5. Clamps the result to the search band and returns it. The region's
   `start_offset`/`end_offset`/`length` are updated.

### Edge trim refinement

`update_edge_refinement()` first runs the raw edge calculation. If Intelligent
boundaries is off, the take is missing, or both trims are zero, it uses the raw
values. Otherwise it creates a temporary accessor and:

- for a leading trim, searches from
  `max(0, leading_quiet_end - 2 × transition)` to `leading_quiet_end`;
- for a trailing trim, searches from `trailing_quiet_start` to
  `min(item_length, trailing_quiet_start + 2 × transition)`.

The refined trim values replace the nominal values used by both the preview and
Trim Clip Edges. If accessor creation fails, it falls back to the raw values.

### Progress heartbeat

Internal refinement can iterate many regions. Every 16 regions it calls
`update_command_heartbeat()` so the Action List bridge still sees the main
script as alive.

## Why we chose it / tradeoffs

- **Lowest RMS rather than closest candidate:** the goal is the quietest cut,
  not the least movement. The nominal boundary is only a starting estimate, so
  allowing the boundary to move anywhere in the transition band can find a
  cleaner join.
- **Short 2 ms windows at 1 ms steps:** fine enough to locate a low-energy
  instant inside a 50 ms transition band without reading the whole item again at
  high resolution.
- **Search width tied to Transition duration:** one user control sets both the
  safety margin and how much room the refinement has to search. Increasing the
  margin gives refinement more room to find a quiet spot.
- **Separate start/end bands with midpoint guard:** prevents a short region from
  collapsing to a negative or inverted length.
- **Fallback to nominal:** if a read fails, refinement should not fail the whole
  edit; the nominal mathematically safe boundary is still usable.
- **No zero-crossing dependence:** the notes explicitly score RMS windows rather
  than snapping to sample zero crossings, which avoids treating a steep loud
  waveform's crossing as a quiet cut.

## Common gotchas

- Intelligent boundaries can move a cut noticeably within the search band. That
  is intentional; if the move is undesirable, lower Transition duration or turn
  the checkbox off.
- The checkbox toggles refinement and immediately calls `rebuild_regions()` and
  `save_settings()`; it is not deferred until the next action.
- Refinement applies to both internal region boundaries and edge trims.
- The candidate scoring window reads across channel samples; the RMS denominator
  is window frames × channels.
- If the refinement accessor cannot be created or a read returns a failure, the
  nominal boundary is used; the edit still has a valid safe boundary.
- The search band is twice Transition duration, not once. Changing the margin
  changes both where the nominal boundary is and how wide the refinement search
  is.

## Check yourself

- Where is the nominal boundary located inside the refinement search band?
- Why must the start and end searches stop before crossing the region midpoint?
- What happens if the refinement audio read fails?
- Why does the algorithm compare RMS windows rather than sample zero crossings?
- If Transition duration increases, what happens to the size of the refinement
  search band?

## Optional hands-on

Select a clip with a quiet pause, note the orange region edge, then toggle
Intelligent boundaries off and on. Compare how the highlighted boundary moves
relative to the waveform peaks. Try a short pause and verify the start and end
boundaries never cross.
