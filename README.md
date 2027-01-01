> **AI disclosure:** Built as part of my personal learning program with heavy AI assistance. [Read the full AI disclosure](AI_DISCLAIMER.md).

# PaceMaker v1.0

PaceMaker is a REAPER Lua tool for detecting quiet regions and tightening spoken-word audio.

## What's new in v1.0

- Automatically analyses the currently selected audio item.
- Waits 200 ms after a selection change before analysing, avoiding needless scans while quickly clicking around.
- Refuses to analyse clips longer than 60 seconds so long recordings cannot freeze REAPER.
- Keeps a manual **RESCAN** button and a matching Action List command.
- Adds five REAPER Action List command scripts for user-assignable keyboard shortcuts.
- Remembers all detection, display, gap, fade, and clip-spacing settings between sessions.
- Failed audio-accessor reads during the main analysis pass now stop analysis instead of being treated as silence.

Automatic analysis is read-only. It never edits audio. Project edits happen only when you deliberately run Trim Clip Edges, Cut & Scoot, or one of the clip-spacing actions or preset buttons.

## Files

- `PaceMaker.lua` — main floating interface and analysis/editing engine.
- `Actions/` — five small REAPER scripts that send commands to the running main script.

## Installation

1. Extract this folder somewhere convenient.
2. In REAPER, open **Actions → Show action list**.
3. Choose **New action → Load ReaScript**.
4. Load `PaceMaker.lua`.
5. Run the main script. Leave its floating window open while using the shortcuts.
6. Repeat **New action → Load ReaScript** for each Lua file inside `Actions/`.
7. Assign keyboard shortcuts to those actions in the Action List.

The action scripts can be stored anywhere; keep the main script and action scripts together for easy management.

## Available actions

| Action | Behaviour |
|---|---|
| PaceMaker - Rescan | Forces a fresh analysis of the one selected audio item. |
| PaceMaker - Trim Clip Edges | Refreshes analysis if needed, then trims eligible quiet audio from the selected item's beginning/end. |
| PaceMaker - Cut and Scoot | Refreshes analysis if needed, then removes detected internal quiet regions and reduces the gaps according to Remaining Gap. |
| PaceMaker - Sentence Spacing | Moves the selected item to the configured sentence pause after the nearest preceding item on the same track. |
| PaceMaker - Paragraph Spacing | Same operation using the paragraph pause value. |

## Suggested workflow

1. Run the main PaceMaker script once.
2. Select one audio item in REAPER (60 seconds or shorter).
3. Wait briefly for the waveform and quiet-region highlights to update.
4. Press the shortcut for Trim Clip Edges or Cut & Scoot.
5. Select the next item and continue. PaceMaker will analyse it automatically.

You do not need to click the PaceMaker window to use its Action List shortcuts. The main script must remain running in the background.

The window is resizable and the layout is anchored bottom-up, so the action buttons stay visible at any supported window height.

## Settings and behaviour

### Detection settings

- **Maximum volume** (`-80` to `-20` dBFS, default `-55`): 10 ms analysis windows at or below this RMS level are treated as quiet.
- **Minimum region length** (`50` to `1000` ms, default `250`): quiet regions shorter than this are not reported or edited by Cut & Scoot. Trim Clip Edges ignores this setting.
- **Transition duration** (`0` to `200` ms, default `50`): safety margin trimmed from each side of a detected quiet region. Boundary refinement searches a band twice as wide as this value.
- **Waveform size** (`0.5x` to `12x`, default `5x`): display-only waveform vertical scale.
- **Remaining gap** (`0` to `100%`, default `50%`): percentage of each edited internal quiet gap left behind by Cut & Scoot.
- **Default fade** (`0` to `100` ms, default `10` ms): fade-in/fade-out length applied only to newly created cut boundaries. It is clamped so a fade cannot exceed half of a short piece.
- **Intelligent boundaries** (default on): refines each detected boundary using local RMS analysis. The search span is twice Transition Duration and picks the absolute lowest-RMS candidate, regardless of distance from the original boundary; it does not rely on zero-crossings alone.

### Editing actions

- **Trim Clip Edges** trims quiet audio from the start and/or end of the loaded item. A start trim moves the item's position and adjusts every take's source offset; an end trim only shortens the item. New fades are applied at trimmed boundaries.
  - Cancelled for MIDI takes, reversed takes, or takes with stretch markers.
  - Multiple audio takes are trimmed together.
  - The item must contain audio above the threshold; a completely quiet item is left untouched.
- **Cut & Scoot** removes internal quiet regions only (regions touching the item's absolute start or end are excluded), splits the item into surviving pieces, and leaves each piece as a separate item with no ripple editing. Each gap is shortened to the Remaining Gap percentage, fades are applied to newly exposed piece edges, and one undo point is created per operation. If an edit fails partway through, PaceMaker attempts to roll the undo block back.
- **Clip spacing presets** move the selected item so it starts the chosen pause after the nearest preceding clip on the same track. The preceding clip is the one with the latest ending position among items that start before the selected item. The tool requires exactly one selected item and a preceding item; it does not use ripple editing or resolve collisions with later items.
  - Click a millisecond field to edit it. Type digits, use Backspace to delete, press Enter to commit, or press Esc to cancel. Clicking elsewhere (or switching to the other field) commits the edited value. Press the adjacent **APPLY** button to move the selected clip.

## Selection and safety

- PaceMaker requires exactly one selected media item for analysis and editing.
- Selecting no items or multiple items clears the current analysis and displays a status message.
- Buttons are greyed out whenever their action is not currently performable: RESCAN needs one analysable audio item of 60 seconds or less, TRIM CLIP EDGES needs edge audio eligible for trimming, CUT & SCOOT needs at least one internal quiet region, and both APPLY buttons need exactly one selected item with a preceding item on the same track.
- In the waveform preview, edge quiet regions are highlighted exclusively for Trim Clip Edges. Internal quiet regions are highlighted for Cut & Scoot.
- Automatic analysis never trims, splits, deletes, or moves media.
- **Analysis is refused for any clip longer than 60 seconds.** The current analysis is cleared and PaceMaker displays "Clip is too long. Only clips up to 60 seconds are processable." instead of scanning.
- Trim Clip Edges and Cut & Scoot operate only on the currently selected item after validating that the analysis matches it.
- Spacing presets require exactly one selected item and move only that item.
- Cut & Scoot leaves surviving pieces as separate items and does not use ripple editing.
- Each editing operation creates one undo point. Failed Cut & Scoot and Trim Clip Edges edits are rolled back or restored as far as REAPER's undo system allows.
- Failed audio-accessor reads during the main analysis pass stop analysis. Failed reads during boundary refinement fall back to the nominal boundary.
- If the main script is not running, each action script displays a warning rather than attempting an edit.

## Persistent settings

These values are saved in REAPER's persistent ExtState storage and restored on launch:

- Maximum volume threshold
- Minimum region length
- Transition duration
- Waveform scale
- Remaining gap percentage
- Default fade
- Intelligent boundaries
- Sentence pause
- Paragraph pause

The internal ExtState namespace is kept stable across releases so existing saved settings and Action List commands continue to work.

## Testing note

PaceMaker edits audio and relies on REAPER's undo system. Before using v1.0 on important recordings, test it on a duplicated item or a copy of the project. In particular verify automatic selection changes, the 60-second analysis limit, each Action List command, failed-edit rollback, and one-undo-point behaviour.
