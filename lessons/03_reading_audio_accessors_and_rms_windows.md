---
project: pacemaker
lesson: 03
title: Reading Audio: Accessors and RMS Windows
topics: [audio_accessors, pcm_audio, audio_buffers, rms, dbfs, windowing, resource_lifecycle]
status: unread
updated: 2026-12-29
---

# Lesson 03: Reading Audio: Accessors and RMS Windows

> **Deep dive.** This lesson follows the full path from a REAPER take to the
> `measurements` table that drives quiet-region detection, waveform display, and
> boundary refinement.

## Goal

Understand how PaceMaker reads audio out of a REAPER take with an audio
accessor, how it turns fixed 10 ms chunks of samples into RMS and dBFS values,
and why the scan loop is written the way it is.

## Big picture

REAPER does not hand a script a waveform array. Instead, the script asks for a
time range of samples from a take, processes that range, and repeats. PaceMaker
uses a **take audio accessor** for this: a reader tied to a specific take that
can be asked for any time span, at a requested sample rate and channel count,
in a source-time coordinate system separate from the project timeline.

For each 10 ms window, PaceMaker computes the **root mean square** (RMS) of all
samples in that window, converts the RMS amplitude to **dBFS** (decibels
relative to full scale), and records the window's offset, RMS, dBFS value, and
peak. Everything downstream works from that table:

- quiet detection compares each window's `rms_db` against the threshold;
- the waveform preview uses each window's `peak`;
- intelligent boundary refinement reads smaller local windows to move a cut to a
  quieter spot.

The scan is deliberately bounded and defensive: fixed sample rate and channel
count, a 60-second maximum item length, a check on every accessor read, cleanup
of the accessor, and periodic heartbeat updates so keyboard shortcuts know the
main script is still alive even while a scan is running.

## Key terms

- **Audio accessor** — a REAPER object that reads samples from a take over a
  time range. It is not a pointer to a buffer and must be explicitly created and
  destroyed.
- **Accessor time** — the take's source-relative time returned by
  `GetAudioAccessorStartTime` and `GetAudioAccessorEndTime`. It is separate from
  the item's project-timeline position.
- **Frames and channels** — `numframes` is the number of sample frames per
  channel. A stereo read of 480 frames produces `480 × 2 = 960` sample values.
- **RMS** — the square root of the mean of squared sample values. It measures
  the energy in a window rather than just its loudest instant.
- **dBFS** — amplitude expressed in decibels relative to digital full scale.
  0 dBFS is full scale; quieter signals are negative.
- **Analysis window** — a fixed time span treated as one measurement unit. Here
  it is 10 ms (`WINDOW_SECONDS`), or 480 frames at 48 kHz.

## Diagram

```text
take
  │
  ▼
reaper.CreateTakeAudioAccessor(take)
  │
  │  accessor_start = GetAudioAccessorStartTime(accessor)
  │
  ▼
for each 10 ms window:
  buffer.clear()
  GetAudioAccessorSamples(accessor, 48000, 2, accessor_start + offset,
                           sample_count, buffer)
  │
  ├── sum of squares ──► rms = sqrt(sum_squares / (sample_count * 2))
  │                       rms_db = 20 * log10(rms)
  │
  ├── max |sample| ────► peak
  │
  └── measurements[] append { offset, rms, rms_db, peak }

measurements[] ──► rebuild_regions() / waveform preview / refinement
                  │
                  └── reaper.DestroyAudioAccessor(accessor)
```

## How it works in this project

The implementation is `analyze_item()` in [`PaceMaker.lua`](../PaceMaker.lua).

### 1. Constants fix the analysis shape

```lua
local SAMPLE_RATE = 48000
local WINDOW_SECONDS = 0.010
local WINDOW_SAMPLES = math.floor(SAMPLE_RATE * WINDOW_SECONDS)  -- 480
local CHANNELS = 2
local MAX_SCAN_SECONDS = 60
```

Every scan asks REAPER for 48 kHz stereo samples. That makes the rest of the
math predictable: one full window has 480 frames per channel, the buffer has
`480 × 2 = 960` entries, and a 60-second item has at most 6,000 full windows.
The accessor call also takes a sample rate and channel count, so REAPER performs
the conversion from the source media's native format for the script.

### 2. Validate the item before creating an accessor

`analyze_item()` first clears any previous state and checks:

- exactly one item is selected;
- the item exists;
- its active take exists and is not MIDI (`reaper.TakeIsMIDI(take)`);
- `item_length > 0`;
- `item_length <= MAX_SCAN_SECONDS` (60 seconds).

The length check is the safety valve that keeps the synchronous Lua scan from
freezing REAPER for too long. It is checked before any accessor is created.

### 3. Convert timeline offsets to accessor time

The item's start and length come from the timeline:

```text
item_start = GetMediaItemInfo_Value(item, "D_POSITION")
item_length = GetMediaItemInfo_Value(item, "D_LENGTH")
```

The accessor has its own time range:

```text
accessor_start = reaper.GetAudioAccessorStartTime(accessor)
accessor_end   = reaper.GetAudioAccessorEndTime(accessor)
```

When reading window `N`, the offset is `N × 0.010` seconds relative to the item
start. The accessor read time is:

```text
accessor_start + offset
```

This is why the analysis uses **item-relative** offsets in its measurements: a
later move of the item changes its timeline position, not the offsets into its
audio.

### 4. Loop over windows, including a shorter last window

The window count is:

```text
window_count = ceil(item_length / 0.010)
```

For each window:

- `offset = window * 0.010`;
- `remaining = item_length - offset`;
- `sample_count = min(480, floor(remaining * 48000))`.

The last window can be shorter than 480 frames if the item length is not an
exact multiple of 10 ms. Its RMS denominator uses the actual `sample_count`, not
the full 480, so the final partial window is not artificially quiet. The code
skips the loop body when `sample_count <= 0`.

### 5. Clear the buffer, read, and check the result

```text
buffer.clear()
result = reaper.GetAudioAccessorSamples(
    accessor, SAMPLE_RATE, CHANNELS,
    accessor_start + offset, sample_count, buffer)
```

`buffer` is a `reaper.new_array(WINDOW_SAMPLES * CHANNELS)` created once and
reused for every window. `buffer.clear()` removes stale values from the
previous window before each read.

If the read result is not `1`, the scan stops immediately, calls
`cleanup_accessor()`, and returns an error such as:

```text
Audio analysis failed while reading window 3 of 12. No edit was made.
```

There is no silent fallback to zeros. Treating a failed read as silence could
create false quiet regions and cause bad edits, so the whole scan fails instead.

### 6. Compute RMS, dBFS, and peak

The inner loop walks all `sample_count * CHANNELS` sample values in the buffer:

```text
sum_squares = sum of sample^2
peak        = max(|sample|)
```

Then:

```text
rms    = sqrt(sum_squares / (sample_count * 2))
rms_db = amplitude_to_db(rms)
```

`amplitude_to_db()` guards silence:

```lua
if amplitude <= 0 then return -150 end
return 20 * math.log(amplitude, 10)
```

Each measurement stores:

| Field | Meaning |
| --- | --- |
| `offset` | Window start relative to the item start, in seconds |
| `rms` | Linear RMS amplitude, 0..1 for normal full-scale audio |
| `rms_db` | RMS in dBFS, clamped at -150 for exact silence |
| `peak` | Largest absolute sample in this window |

The measurement is appended to the `measurements` array. `scan_selected_item()`
then calls `rebuild_regions()`, which turns the window levels into quiet
regions (lesson 04).

### 7. Keep the Action bridge alive during work

A 60-second scan touches roughly 5.8 million sample values in Lua. It is fast
enough to be practical, but it still runs inside one synchronous pass of the
main loop. The external Action scripts treat the main script as running only if
its heartbeat timestamp is less than 2 seconds old.

Inside the analysis loop, every 32 windows PaceMaker calls
`update_command_heartbeat()`:

```text
if window % 32 == 0 then update_command_heartbeat() end
```

At 10 ms per window, that is about every 320 ms. The heartbeat does not make the
UI redraw during the scan; it only updates the ExtState timestamp so a shortcut
pressed mid-scan does not falsely warn that PaceMaker is not running.

### 8. Clean up the accessor on every exit path

`cleanup_accessor()` destroys the accessor and nils the stored reference. It is
called at the start of a new analysis, at the end of a successful scan, and on
a failed read. Boundary refinement creates its own temporary accessor for the
refinement pass and destroys it after processing the regions, so refinement
does not hold a second long-lived reader open unnecessarily.

## Why we chose it / tradeoffs

### RMS windows rather than peak or zero crossings

RMS over 10 ms is stable for detecting pauses and quiet room tone. A single
sample spike in a mostly quiet window raises the peak but barely moves RMS, so
peak is useful for drawing a waveform but not for deciding whether a region is
quiet. Zero crossings only describe the waveform's frequency/polarity; they do
not tell whether audio is loud or silent.

### 10 ms windows

At 48 kHz, 10 ms is 480 frames per channel. That gives useful timing resolution
for speech pauses without producing an excessive number of analysis records or
too much display detail. The tradeoff is boundary granularity: a quiet region
can begin or end inside a 10 ms window. Transition margins and the optional
boundary-refinement pass address that coarser first pass.

### Fixed 48 kHz stereo requests

Requesting a consistent format makes the analysis code simple and keeps the
buffer size fixed. The accessor performs the conversion from the take's source
format. The cost is that the script assumes normal REAPER playback levels and
does not inspect arbitrary channel layouts beyond the stereo pair it requests.

### Fail the scan instead of guessing

A failed accessor read means the analysis is incomplete. Continuing with zeroed
samples would make loud audio look quiet and could lead to destructive cuts.
Failing the scan and leaving the project unchanged is the safer choice.

## Key values and failure signatures

| Value | Current setting | Effect |
| --- | --- | --- |
| Sample rate | 48,000 Hz | Accessor conversion target |
| Channels | 2 (stereo) | Two sample values per frame |
| Window | 10 ms / 480 frames | Measurement granularity |
| Buffer | 960 sample values | 480 frames × 2 channels |
| Max item length | 60 seconds | Refuses larger clips before scanning |
| Silence floor | -150 dBFS | `amplitude_to_db(0)` |
| Heartbeat cadence | Every 32 windows (~320 ms) | Keeps shortcut scripts from timing out |

Failure symptoms to recognize:

| Symptom | Likely cause |
| --- | --- |
| "Clip is too long" status | Item length exceeds 60 seconds |
| "Audio analysis failed while reading window N" | Accessor read failed; scan aborted and no edit made |
| Quiet regions offset or shifted | Item length changed or stale analysis was reused |
| Waveform looks too tall/short | Display `waveform_scale`, not RMS detection |
| Analysis freezes the UI briefly | Synchronous Lua scan of a near-limit item |
| Note about PaceMaker not running during a scan | Heartbeat not being observed; check the ExtState update path |

## Common gotchas

- `WINDOW_SAMPLES` is frames per channel; the Lua buffer holds
  `WINDOW_SAMPLES * CHANNELS` values. Mixing those up changes the RMS scale.
- A shorter final window must use its actual sample count in the denominator.
- Exact digital silence returns `-150` from `amplitude_to_db`, not negative
  infinity; JSON/text formatting and comparisons should expect that sentinel.
- `rms_db` is relative to full scale (1.0). Clipped or unusually hot material
  approaches 0 dBFS; do not treat it as an absolute SPL measurement.
- Always destroy an accessor when finished; creating a new one without cleanup
  leaks a REAPER resource.
- Do not continue analysis after a failed read; a partial `measurements` table
  would produce misleading regions.

## Check yourself

- Why does PaceMaker use `GetAudioAccessorStartTime(accessor) + offset` instead
  of the item's `D_POSITION` when reading samples?
- What is the difference between `rms`, `rms_db`, and `peak` in a measurement
  record, and which one drives quiet detection?
- What happens to the scan when `GetAudioAccessorSamples` returns something
  other than 1, and why is that safer than treating the window as silence?
- Why is the last window's RMS divided by `sample_count * CHANNELS` rather than
  `WINDOW_SAMPLES * CHANNELS`?
- How does the heartbeat stay fresh during a long scan if the UI loop is
  blocked?

## Optional hands-on

Read `analyze_item()` and `amplitude_to_db()` in [`PaceMaker.lua`](../PaceMaker.lua).
Select a short quiet clip and a short loud clip in REAPER, then compare the
waveform preview height and the status message before and after moving the
Maximum volume slider. Finally, calculate what a full-scale sine wave's RMS
would be (`0.707 × full scale`) and confirm its dBFS value is about
`-3.01 dBFS`.
