# PaceMaker Lessons

PaceMaker is a REAPER Lua tool for detecting quiet regions in spoken-word audio
and tightening clip edges, internal gaps, and clip spacing. The main script
(`PaceMaker.lua`) provides a floating analysis UI and performs deliberate edits
only when the user invokes them; five small scripts in `Actions/` act as
shortcut commands into the running main script.

These lessons explain the design, the audio analysis, and the editing safety
model without walking through every line of code. They are self-contained lab
notes for this repository; general concept references live outside this project.

## Reading order

1. [Lesson 01 — What PaceMaker Does](01_what_pacemaker_does.md)
2. [Lesson 02 — REAPER Data Model and ReaScript Basics](02_reaper_data_model_and_rescript_basics.md)
3. [Lesson 03 — Reading Audio: Accessors and RMS Windows](03_reading_audio_accessors_and_rms_windows.md) — **deep dive**
4. [Lesson 04 — Quiet Region Detection and Edge Trim Math](04_quiet_region_detection_and_edge_trim_math.md)
5. [Lesson 05 — Intelligent Boundary Refinement](05_intelligent_boundary_refinement.md)
6. [Lesson 06 — Selection Tracking, Stale-State Guards, and Action Availability](06_selection_tracking_and_action_availability.md)
7. [Lesson 07 — Trim Clip Edges Safely](07_trim_clip_edges_safely.md)
8. [Lesson 08 — Cut & Scoot: Splitting, Deleting, and Reflowing](08_cut_and_scoot.md)
9. [Lesson 09 — Clip Spacing Presets and Persistent Settings](09_clip_spacing_and_persistent_settings.md)
10. [Lesson 10 — Building the Floating UI with gfx](10_floating_ui_with_gfx.md)
11. [Lesson 11 — Action List Bridge, Packaging, and Testing](11_action_list_bridge_and_testing.md)

Lessons 01–06 build up the domain model and analysis pipeline. Lessons 07–09
cover the editing operations and their safety constraints. Lessons 10–11 cover
the interface, shortcut command bridge, and release/testing practices.

## Progress checklist

- [ ] [01 — What PaceMaker Does](01_what_pacemaker_does.md)
- [ ] [02 — REAPER Data Model and ReaScript Basics](02_reaper_data_model_and_rescript_basics.md)
- [ ] [03 — Reading Audio: Accessors and RMS Windows](03_reading_audio_accessors_and_rms_windows.md)
- [ ] [04 — Quiet Region Detection and Edge Trim Math](04_quiet_region_detection_and_edge_trim_math.md)
- [ ] [05 — Intelligent Boundary Refinement](05_intelligent_boundary_refinement.md)
- [ ] [06 — Selection Tracking, Stale-State Guards, and Action Availability](06_selection_tracking_and_action_availability.md)
- [ ] [07 — Trim Clip Edges Safely](07_trim_clip_edges_safely.md)
- [ ] [08 — Cut & Scoot: Splitting, Deleting, and Reflowing](08_cut_and_scoot.md)
- [ ] [09 — Clip Spacing Presets and Persistent Settings](09_clip_spacing_and_persistent_settings.md)
- [ ] [10 — Building the Floating UI with gfx](10_floating_ui_with_gfx.md)
- [ ] [11 — Action List Bridge, Packaging, and Testing](11_action_list_bridge_and_testing.md)

## Current state

The lessons describe PaceMaker v1.0: automatic read-only analysis, the 60-second
clip limit, intelligent boundary refinement, Trim Clip Edges, Cut & Scoot,
sentence/paragraph spacing presets, persistent settings, and the Action List
command bridge. Lessons are updated if the project changes.
