---
project: pacemaker
lesson: 06
title: Selection Tracking, Stale-State Guards, and Action Availability
topics: [state_invalidation, change_signatures, event_coalescing, stale_state_guards, action_availability]
status: unread
updated: 2026-12-29
---

# Lesson 06: Selection Tracking, Stale-State Guards, and Action Availability

## Goal

Understand how PaceMaker notices that the selected clip changed, waits for a
brief settle delay before rescanning, rejects stale analysis before editing, and
decides which buttons and commands are currently valid.

## Big picture

The floating window and the Action List shortcuts exist independently of what
the user is doing in REAPER. While PaceMaker sits open, the user can select
another item, change the active take, trim an item, delete it, or click rapidly
through a folder of clips.

PaceMaker handles this with three layers:

1. **Selection signature** — a compact value describing what is selected.
2. **Settle delay** — a 200 ms wait before scanning a new signature, so rapid
   clicking does not trigger a scan for every intermediate item.
3. **Availability and pre-edit guards** — buttons are enabled only when the
   operation would make sense, and every edit re-validates the item, take, and
   analysis immediately before changing anything.

## Key terms

- **Selection signature** — a string built from the selected item pointer, its
  active take pointer, and its length (formatted to 9 decimal places). It changes
  when the selection, take, or item length changes.
- **Pending signature** — a changed signature that has been observed but not yet
  acted on while the settle delay is counting.
- **Stale analysis** — an analysis whose item/take/length no longer matches the
  current selection.
- **Action availability** — flags controlling whether Rescan, Trim Clip Edges,
  Cut & Scoot, and the spacing Apply buttons are active.
- **Immediate validation** — re-checking pointers, selection, active take, and
  length right before starting an edit, because the user can change the project
  at any time.

## Diagram

```text
every main-loop frame:
  get_selection_signature()
        │
        ├── same as last signature ──► nothing to do
        │
        └── changed ──► pending signature + timestamp
                         │
                         ├── changed again before 200 ms ──► reset timer
                         │
                         └── stable for 200 ms ──► scan_selected_item()
                                                   or clear_analysis()

Action button / shortcut:
  get_action_availability() or ensure_selected_item_analyzed()
        │
        └── validate item, take, length, #measurements
              │
              └── perform edit with final pointer/selection checks
```

## How it works in this project

### Selection signature

`get_selection_signature()` in [`PaceMaker.lua`](../PaceMaker.lua) returns:

- `count:N` when the selection count is not one;
- otherwise a string combining:
  - `tostring(selected_item)` — the REAPER item pointer identity;
  - `tostring(selected_take)` — the active take identity;
  - the item length with `%.9f` precision.

The main loop calls `update_selection_analysis()` every frame. If the signature
matches `last_selection_signature`, nothing happens. If it differs, the code
records `pending_selection_signature` and `pending_selection_since`. Only when
the same pending signature has been stable for `selection_scan_delay` (0.20
seconds) does it scan or clear the analysis.

This is event coalescing: dragging a selection across several items or clicking
through a bin produces one scan for the final resting selection, not one scan
per intermediate item.

### Clearing versus scanning

When the settle delay expires:

- No selected item (`count:0`) clears the analysis with "Select one audio item.
  Analysis updates automatically."
- More than one selected item clears it with "Select exactly one audio item for
  analysis."
- A single selected item calls `scan_selected_item()`.

`clear_analysis()` also destroys any active accessor and resets item, take,
measurements, regions, and refined edge values, so no stale audio reader
survives.

### Stale-state guards before commands

`ensure_selected_item_analyzed()` is called by editing actions and shortcut
commands. It checks:

- exactly one item is selected;
- the selected item and active take are the same objects as the stored
  `item`/`take`;
- `#measurements > 0`;
- item length still matches within `0.000001` seconds.

If any check fails, it resets the selection signature state and rescans
immediately. If the scan fails (for example the item is MIDI or too long), the
action does not proceed.

The heavier edits also repeat final checks inside `perform_cut_and_scoot()` and
`perform_trim_clip_edges()` right before calling REAPER's editing functions:
item pointer validity, selected item identity, active take identity, current
position, and current length. This closes the gap between "analysis looked
valid" and "we are about to change the project."

### Action availability

`get_action_availability()` returns four booleans used by `draw_controls()` and
by shortcut commands:

| Action | Enabled when |
| --- | --- |
| **RESCAN** | Exactly one selected item, non-MIDI active take, length `> 0` and `<= 60 s` |
| **Spacing APPLY** | Exactly one selected item with a preceding item on the same track |
| **TRIM CLIP EDGES** | Analysis matches the current item/take/length and edge trim amounts are `> 0` |
| **CUT & SCOOT** | Analysis matches the current item/take/length and `#regions > 0` |

Greyed-out buttons correspond directly to these flags; keyboard commands also
call the relevant availability/analysis guards before performing work.

### Selection snapshot for destructive edits

Before Cut & Scoot deletes and splits segmented pieces, it records every
project item's selected/not-selected state in `snapshot_item_selection()`. After
the edit, `restore_item_selection()` restores the previous selection and selects
the surviving pieces from the edited item. This preserves the user's project
context across a multi-piece edit.

## Why we chose it / tradeoffs

- **Length in the signature:** a pointer alone does not change when trim or
  stretch edits shorten the item in place. Including length catches that case
  and forces a fresh analysis.
- **200 ms settle delay:** scanning every intermediate selection would waste CPU
  and could leave the UI flickering; a short delay feels automatic while
  avoiding needless scans. A manual Rescan bypasses the delay.
- **Availability computed from state:** centralizing button rules in
  `get_action_availability()` keeps the UI and shortcut commands consistent.
- **Repeated validation before editing:** REAPER can change between the
  availability check and the actual edit; final checks and rollback protect the
  project.
- **Analysis is invalidated rather than patched:** after Cut & Scoot the item has
  become several pieces, so the old single-item analysis is cleared and the user
  is prompted to select the next clip.

## Common gotchas

- Selecting an item and immediately pressing a shortcut before the 200 ms
  settle delay can trigger `ensure_selected_item_analyzed()` to scan on demand;
  that is intentional, but a long clip may briefly block longer than expected.
- Moving an item does not change its pointer, take, or length, so a move alone
  does not force a rescan; item-relative region offsets remain valid and Cut &
  Scoot refreshes `item_start` before editing.
- Changing the active take does change the signature and invalidates the
  analysis.
- The availability flags are only as fresh as the current frame; always rely on
  the final pre-edit validation for safety.
- After a successful Cut & Scoot, the selection is the surviving pieces, so the
  "exactly one item" rule means no automatic re-analysis until one piece is
  selected.

## Check yourself

- Why does the selection signature include item length as well as the item
  pointer?
- What happens if the selection changes again during the 200 ms settle window?
- Which checks does `ensure_selected_item_analyzed()` perform before allowing an
  edit?
- Why is it not enough to check availability only when a button is drawn?
- After Cut & Scoot, why does PaceMaker clear the analysis instead of keeping
  the old regions?

## Optional hands-on

Select one item, then rapidly select through three different items and stop.
Watch the status line in the PaceMaker window: only the final item should be
analysed after the brief settle delay. Then select two items at once and confirm
that scanning is disabled and the analysis clears.
