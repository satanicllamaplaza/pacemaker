


--[[
    PaceMaker
    Version 1.0

    Features:
      - Resizable floating window
      - Waveform preview
      - Adjustable waveform display size
      - Adjustable detection threshold
      - Adjustable minimum quiet-region length
      - Adjustable transition duration
      - Adjustable default fades (0-100 ms)
      - Optional intelligent boundary refinement using local RMS analysis
      - Expanded intelligent-boundary search (2x Transition Duration)
      - Intelligent Boundaries selects the absolute lowest-RMS candidate
      - Trim quiet audio from the beginning and end of the loaded item
      - Automatically scans after spacing presets and edge trimming
      - Adjustable remaining gap after Cut & Scoot
      - Two configurable clip-spacing presets
      - Automatically scans when the selected audio item changes
      - Refuses to scan clips longer than 60 seconds
      - Manual RESCAN action
      - REAPER Action List commands for keyboard shortcuts
      - Persistent user settings
      - Cut & Scoot editing without a confirmation dialog
      - Leaves surviving pieces as separate media items
      - Edits only the loaded item
      - No ripple editing
      - One undo point per Cut & Scoot operation
      - One undo point per Trim Clip Edges operation
]]

local SCRIPT_NAME = "PaceMaker"
local VERSION = "1.0"

------------------------------------------------------------
-- SETTINGS
------------------------------------------------------------

local SAMPLE_RATE = 48000
local WINDOW_SECONDS = 0.010
local WINDOW_SAMPLES = math.floor(SAMPLE_RATE * WINDOW_SECONDS)
local CHANNELS = 2

local INITIAL_WIDTH = 1000
local INITIAL_HEIGHT = 720

local MIN_WIDTH = 600
local MIN_HEIGHT = 640

-- Detection settings
local threshold_db = -55
local minimum_length_ms = 250
local transition_ms = 50

-- Hard safety limit: analysis is refused for clips longer than this.
local MAX_SCAN_SECONDS = 60

-- Tolerance for deciding whether a region touches an item edge.
local EDGE_EPSILON = 0.000001

-- Automatic fades applied only to newly created edit boundaries.
local fade_ms = 10

-- Refine detected boundaries by searching locally for quieter audio.
local intelligent_boundaries = true
local REFINEMENT_WINDOW_MS = 2
local REFINEMENT_STEP_MS = 1

-- Waveform display only
local waveform_scale = 5.0

-- Percentage of each edited quiet gap to leave behind.
-- 50 means the resulting gap is half its original length.
local remaining_gap_percent = 50

-- Clip-spacing presets, in milliseconds.
local sentence_pause_ms = 350
local paragraph_pause_ms = 700
local preset_field_focus = nil
local preset_field_buffer = ""
local preset_field_edited = false

------------------------------------------------------------
-- STATE
------------------------------------------------------------

local item = nil
local take = nil

local item_start = 0
local item_length = 0

local accessor = nil
local accessor_start = 0
local accessor_end = 0

local measurements = {}
local regions = {}

local active_slider = nil
local previous_mouse_cap = 0

local ensure_selected_item_analyzed
local clear_analysis
local get_selection_signature
local last_selection_signature = nil
local pending_selection_signature = nil
local pending_selection_since = nil

local status_message = "Select one audio item. Analysis updates automatically."

local refined_edge_trim_start = nil
local refined_edge_trim_end = nil
local update_edge_refinement = nil
local update_command_heartbeat = nil


------------------------------------------------------------
-- GENERAL UTILITIES
------------------------------------------------------------

local function clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

------------------------------------------------------------
-- PERSISTENT SETTINGS
------------------------------------------------------------

-- Internal ExtState namespaces are intentionally kept stable so existing
-- saved settings and Action List commands keep working across releases.
local EXT_SECTION = "PaceMaker_v15"
local COMMAND_SECTION = "PaceMaker_v15"

local function save_settings()
    reaper.SetExtState(EXT_SECTION, "threshold_db", tostring(threshold_db), true)
    reaper.SetExtState(EXT_SECTION, "minimum_length_ms", tostring(minimum_length_ms), true)
    reaper.SetExtState(EXT_SECTION, "transition_ms", tostring(transition_ms), true)
    reaper.SetExtState(EXT_SECTION, "waveform_scale", tostring(waveform_scale), true)
    reaper.SetExtState(EXT_SECTION, "remaining_gap_percent", tostring(remaining_gap_percent), true)
    reaper.SetExtState(EXT_SECTION, "sentence_pause_ms", tostring(sentence_pause_ms), true)
    reaper.SetExtState(EXT_SECTION, "paragraph_pause_ms", tostring(paragraph_pause_ms), true)
    reaper.SetExtState(EXT_SECTION, "fade_ms", tostring(fade_ms), true)
    reaper.SetExtState(EXT_SECTION, "intelligent_boundaries", intelligent_boundaries and "1" or "0", true)
end

local function load_settings()
    local function read_number(key, fallback)
        local stored = reaper.GetExtState(EXT_SECTION, key)
        local value = tonumber(stored)
        if value == nil then return fallback end
        return value
    end

    threshold_db = clamp(read_number("threshold_db", threshold_db), -80, -20)
    minimum_length_ms = clamp(math.floor(read_number("minimum_length_ms", minimum_length_ms) + 0.5), 50, 1000)
    transition_ms = clamp(math.floor(read_number("transition_ms", transition_ms) + 0.5), 0, 200)
    waveform_scale = clamp(read_number("waveform_scale", waveform_scale), 0.5, 12.0)
    remaining_gap_percent = clamp(math.floor(read_number("remaining_gap_percent", remaining_gap_percent) + 0.5), 0, 100)
    sentence_pause_ms = clamp(math.floor(read_number("sentence_pause_ms", sentence_pause_ms) + 0.5), 0, 10000)
    paragraph_pause_ms = clamp(math.floor(read_number("paragraph_pause_ms", paragraph_pause_ms) + 0.5), 0, 10000)
    fade_ms = clamp(math.floor(read_number("fade_ms", fade_ms) + 0.5), 0, 100)

    local intelligent_stored = reaper.GetExtState(EXT_SECTION, "intelligent_boundaries")
    if intelligent_stored == "0" then
        intelligent_boundaries = false
    elseif intelligent_stored == "1" then
        intelligent_boundaries = true
    end
end

local function amplitude_to_db(amplitude)
    if amplitude <= 0 then
        return -150
    end

    return 20 * math.log(amplitude, 10)
end


------------------------------------------------------------
-- LOCAL INTELLIGENT BOUNDARY REFINEMENT
------------------------------------------------------------

-- Searches only the supplied transition band. Each candidate is scored
-- with a short RMS window; sample zero-crossings alone are never used.
-- The candidate with the absolute lowest RMS wins, regardless of its
-- distance from the original boundary.
local function find_quietest_boundary(
    audio_accessor,
    audio_accessor_start,
    nominal_boundary,
    search_start,
    search_end
)
    local window_samples = math.floor(SAMPLE_RATE * REFINEMENT_WINDOW_MS / 1000 + 0.5)
    local step_samples = math.max(1, math.floor(SAMPLE_RATE * REFINEMENT_STEP_MS / 1000 + 0.5))
    local half_window_seconds = (window_samples / SAMPLE_RATE) / 2

    if not audio_accessor or search_end - search_start < 0 then
        return nominal_boundary
    end

    search_start = math.max(0, search_start)
    search_end = math.min(item_length, search_end)

    if search_end < search_start then
        return nominal_boundary
    end

    -- Center each RMS window on its candidate cut point. Read a small
    -- margin around the transition band so edge candidates are measurable.
    local read_start = math.max(0, search_start - half_window_seconds)
    local read_end = math.min(item_length, search_end + half_window_seconds)
    local read_samples = math.floor((read_end - read_start) * SAMPLE_RATE) + 2

    if read_samples < window_samples then
        return nominal_boundary
    end

    local buffer = reaper.new_array(read_samples * CHANNELS)
    buffer.clear()

    local read_result = reaper.GetAudioAccessorSamples(
        audio_accessor,
        SAMPLE_RATE,
        CHANNELS,
        audio_accessor_start + read_start,
        read_samples,
        buffer
    )

    if read_result ~= 1 then
        return nominal_boundary
    end

    local candidates = {}
    local quietest_db = nil
    local candidate_boundary = search_start

    while candidate_boundary <= search_end + 0.0000001 do
        local window_start = candidate_boundary - half_window_seconds
        local sample_offset = math.floor(
            (window_start - read_start) * SAMPLE_RATE + 0.5
        )

        local first_sample = sample_offset * CHANNELS + 1
        local last_sample = first_sample + window_samples * CHANNELS - 1

        if first_sample >= 1 and last_sample <= read_samples * CHANNELS then
            local sum_squares = 0

            for index = first_sample, last_sample do
                local sample = buffer[index] or 0
                sum_squares = sum_squares + sample * sample
            end

            local rms = math.sqrt(sum_squares / (window_samples * CHANNELS))
            local rms_db = amplitude_to_db(rms)

            candidates[#candidates + 1] = {
                boundary = candidate_boundary,
                rms_db = rms_db
            }

            if quietest_db == nil or rms_db < quietest_db then
                quietest_db = rms_db
            end
        end

        candidate_boundary = candidate_boundary + (step_samples / SAMPLE_RATE)
    end

    if #candidates == 0 or quietest_db == nil then
        return nominal_boundary
    end

    local chosen_boundary = nominal_boundary
    local chosen_rms_db = nil

    for _, candidate in ipairs(candidates) do
        if chosen_rms_db == nil or candidate.rms_db < chosen_rms_db then
            chosen_rms_db = candidate.rms_db
            chosen_boundary = candidate.boundary
        end
    end

    return clamp(chosen_boundary, search_start, search_end)
end

-- Native REAPER item fade lengths are measured in seconds.
local function set_item_fade_length(target_item, field_name, duration_seconds)
    if not target_item or not reaper.ValidatePtr2(0, target_item, "MediaItem*") then
        return false
    end

    local item_length_value = reaper.GetMediaItemInfo_Value(
        target_item,
        "D_LENGTH"
    )

    -- Never let the fade consume more than half of a short item.
    -- This also prevents the two fades on a short retained piece from
    -- overlapping one another.
    local safe_duration = clamp(
        duration_seconds,
        0,
        math.max(0, item_length_value * 0.5)
    )

    return reaper.SetMediaItemInfo_Value(
        target_item,
        field_name,
        safe_duration
    )
end

local function current_fade_seconds()
    return fade_ms / 1000
end

local function format_time(seconds)
    local minutes = math.floor(seconds / 60)
    local remaining = seconds - minutes * 60

    return string.format("%02d:%05.2f", minutes, remaining)
end

local function set_color(r, g, b, a)
    gfx.set(r, g, b, a or 1)
end

local function draw_text(x, y, value, size, r, g, b)
    gfx.setfont(1, "Arial", size or 16)

    set_color(
        r or 0.85,
        g or 0.82,
        b or 0.72
    )

    gfx.x = x
    gfx.y = y
    gfx.drawstr(tostring(value))
end

local function point_inside(x, y, rx, ry, rw, rh)
    return x >= rx and x <= rx + rw
        and y >= ry and y <= ry + rh
end

------------------------------------------------------------
-- AUDIO ACCESSOR CLEANUP
------------------------------------------------------------

local function cleanup_accessor()

    if accessor then
        reaper.DestroyAudioAccessor(accessor)
        accessor = nil
    end
end

------------------------------------------------------------
-- AUDIO ANALYSIS
------------------------------------------------------------

local function analyze_item()

    cleanup_accessor()

    item = nil
    take = nil

    item_start = 0
    item_length = 0

    accessor_start = 0
    accessor_end = 0

    measurements = {}
    regions = {}
    refined_edge_trim_start = nil
    refined_edge_trim_end = nil

    -- PaceMaker deliberately works with exactly one selected item.
    if reaper.CountSelectedMediaItems(0) ~= 1 then
        return false, "Select exactly one audio item."
    end

    item = reaper.GetSelectedMediaItem(0, 0)

    if not item then
        return false, "No selected item. Select an audio item first."
    end

    take = reaper.GetActiveTake(item)

    if not take or reaper.TakeIsMIDI(take) then
        return false, "The selected item must contain audio."
    end

    item_start = reaper.GetMediaItemInfo_Value(
        item, "D_POSITION"
    )

    item_length = reaper.GetMediaItemInfo_Value(
        item, "D_LENGTH"
    )

    if item_length <= 0 then
        return false, "The selected item has no usable length."
    end

    if item_length > MAX_SCAN_SECONDS then
        return false, string.format(
            "Clip is too long. Only clips up to %d seconds are processable.",
            MAX_SCAN_SECONDS
        )
    end

    accessor = reaper.CreateTakeAudioAccessor(take)

    if not accessor then
        return false, "Could not create an audio accessor."
    end

    -- Accessor time is separate from project timeline time.
    accessor_start =
        reaper.GetAudioAccessorStartTime(accessor)

    accessor_end =
        reaper.GetAudioAccessorEndTime(accessor)

    local buffer = reaper.new_array(
        WINDOW_SAMPLES * CHANNELS
    )

    local window_count = math.ceil(
        item_length / WINDOW_SECONDS
    )

    for window = 0, window_count - 1 do

        -- Keep Action List shortcuts alive during long analyses.
        if update_command_heartbeat and window % 32 == 0 then
            update_command_heartbeat()
        end

        local offset = window * WINDOW_SECONDS
        local remaining = item_length - offset

        local sample_count = math.min(
            WINDOW_SAMPLES,
            math.floor(remaining * SAMPLE_RATE)
        )

        if sample_count > 0 then

            buffer.clear()

            local read_time = accessor_start + offset

            local result = reaper.GetAudioAccessorSamples(
                accessor,
                SAMPLE_RATE,
                CHANNELS,
                read_time,
                sample_count,
                buffer
            )

            if result ~= 1 then
                cleanup_accessor()
                return false, string.format(
                    "Audio analysis failed while reading window %d of %d. No edit was made.",
                    window + 1,
                    window_count
                )
            end

            local sum_squares = 0
            local peak = 0

            local sample_total = sample_count * CHANNELS

            if result == 1 then

                for i = 1, sample_total do

                    local sample = buffer[i] or 0
                    local absolute = math.abs(sample)

                    sum_squares =
                        sum_squares + sample * sample

                    if absolute > peak then
                        peak = absolute
                    end
                end
            end

            local rms = 0

            if result == 1 and sample_total > 0 then
                rms = math.sqrt(
                    sum_squares / sample_total
                )
            end

            measurements[#measurements + 1] = {
                offset = offset,
                rms = rms,
                rms_db = amplitude_to_db(rms),
                peak = peak
            }
        end
    end

    cleanup_accessor()

    return true
end

------------------------------------------------------------
-- DETECT QUIET REGIONS
------------------------------------------------------------

local function rebuild_regions()

    regions = {}

    local minimum_length = minimum_length_ms / 1000
    local transition = transition_ms / 1000

    local region_start = nil
    local region_end = nil

    local function finish_region()

        if not region_start then
            return
        end

        local raw_length = region_end - region_start
        local touches_item_edge =
            region_start <= EDGE_EPSILON
            or region_end >= item_length - EDGE_EPSILON

        -- Edge regions belong exclusively to Trim Clip Edges. Keeping them
        -- out of `regions` prevents them being highlighted or edited as
        -- Cut & Scoot regions.
        if raw_length >= minimum_length and not touches_item_edge then

            local safe_start = region_start + transition
            local safe_end = region_end - transition

            if safe_end > safe_start then

                regions[#regions + 1] = {
                    start_offset = safe_start,
                    end_offset = safe_end,
                    nominal_start_offset = safe_start,
                    nominal_end_offset = safe_end,
                    raw_start = region_start,
                    raw_end = region_end,
                    length = safe_end - safe_start
                }
            end
        end

        region_start = nil
        region_end = nil
    end

    for _, measurement in ipairs(measurements) do

        local is_quiet =
            measurement.rms_db <= threshold_db

        local start_time = measurement.offset

        local end_time = math.min(
            start_time + WINDOW_SECONDS,
            item_length
        )

        if is_quiet then

            if not region_start then
                region_start = start_time
            end

            region_end = end_time

        else
            finish_region()
        end
    end

    finish_region()

    -- Refine each internal region boundary in a search band twice as
    -- wide as Transition Duration. The original boundary stays at the
    -- center: half the search area extends toward the quiet-region edge,
    -- and half extends farther into the quiet region.
    --
    -- Keep the two searches separated around the midpoint so refinement
    -- cannot make the start and end boundaries cross on short regions.
    if intelligent_boundaries and take and #regions > 0 then
        local refinement_accessor = reaper.CreateTakeAudioAccessor(take)

        if refinement_accessor then
            local refinement_start = reaper.GetAudioAccessorStartTime(
                refinement_accessor
            )
            local expanded_transition = transition * 2
            local minimum_boundary_gap =
                REFINEMENT_STEP_MS / 1000

            for region_index, region in ipairs(regions) do
                if update_command_heartbeat and region_index % 16 == 1 then
                    update_command_heartbeat()
                end

                local midpoint = (
                    region.nominal_start_offset
                    + region.nominal_end_offset
                ) / 2

                local start_search_end = math.min(
                    region.raw_start + expanded_transition,
                    midpoint - minimum_boundary_gap
                )

                local end_search_start = math.max(
                    region.raw_end - expanded_transition,
                    midpoint + minimum_boundary_gap
                )

                region.start_offset = find_quietest_boundary(
                    refinement_accessor,
                    refinement_start,
                    region.nominal_start_offset,
                    region.raw_start,
                    start_search_end
                )

                region.end_offset = find_quietest_boundary(
                    refinement_accessor,
                    refinement_start,
                    region.nominal_end_offset,
                    end_search_start,
                    region.raw_end
                )

                region.length = math.max(
                    0,
                    region.end_offset - region.start_offset
                )
            end

            reaper.DestroyAudioAccessor(refinement_accessor)
        end
    end

    if update_edge_refinement then
        update_edge_refinement()
    end
end

------------------------------------------------------------
-- CALCULATE QUIET CLIP-EDGE TRIM
------------------------------------------------------------

-- This calculation is shared by the waveform preview and the Trim Clip
-- Edges action, so the orange preview always matches what the button will cut.
-- Minimum Region Length is intentionally not used here.
local function calculate_edge_trim_amounts_raw()

    if item_length <= 0 or #measurements == 0 then
        return 0, 0, false
    end

    local first_loud = nil
    local last_loud = nil

    for index, measurement in ipairs(measurements) do
        if measurement.rms_db > threshold_db then
            if not first_loud then
                first_loud = index
            end
            last_loud = index
        end
    end

    if not first_loud or not last_loud then
        return 0, 0, false
    end

    local leading_quiet_end = measurements[first_loud].offset
    local last_loud_measurement = measurements[last_loud]
    local trailing_quiet_start = math.min(
        last_loud_measurement.offset + WINDOW_SECONDS,
        item_length
    )

    local transition = transition_ms / 1000

    local trim_start = math.max(0, leading_quiet_end - transition)
    local trim_end = math.max(
        0,
        item_length - trailing_quiet_start - transition
    )

    -- Ignore sub-window rounding differences.
    if trim_start < WINDOW_SECONDS then
        trim_start = 0
    end
    if trim_end < WINDOW_SECONDS then
        trim_end = 0
    end

    return trim_start, trim_end, true, leading_quiet_end, trailing_quiet_start
end

local function calculate_edge_trim_amounts()
    if refined_edge_trim_start ~= nil and refined_edge_trim_end ~= nil then
        local _, _, has_loud_audio = calculate_edge_trim_amounts_raw()
        return refined_edge_trim_start, refined_edge_trim_end, has_loud_audio
    end

    return calculate_edge_trim_amounts_raw()
end

update_edge_refinement = function()
    refined_edge_trim_start = nil
    refined_edge_trim_end = nil

    local trim_start, trim_end, has_loud_audio,
        leading_quiet_end, trailing_quiet_start =
        calculate_edge_trim_amounts_raw()

    if not has_loud_audio then
        refined_edge_trim_start = 0
        refined_edge_trim_end = 0
        return
    end

    if not intelligent_boundaries or not take
        or (trim_start == 0 and trim_end == 0) then
        refined_edge_trim_start = trim_start
        refined_edge_trim_end = trim_end
        return
    end

    local refinement_accessor = reaper.CreateTakeAudioAccessor(take)
    if not refinement_accessor then
        refined_edge_trim_start = trim_start
        refined_edge_trim_end = trim_end
        return
    end

    local refinement_start = reaper.GetAudioAccessorStartTime(
        refinement_accessor
    )

    local expanded_transition = (transition_ms / 1000) * 2

    if trim_start > 0 then
        local nominal_start = trim_start
        local expanded_start = math.max(
            0,
            leading_quiet_end - expanded_transition
        )

        trim_start = find_quietest_boundary(
            refinement_accessor,
            refinement_start,
            nominal_start,
            expanded_start,
            leading_quiet_end
        )
    end

    if trim_end > 0 then
        local nominal_end = item_length - trim_end
        local expanded_end = math.min(
            item_length,
            trailing_quiet_start + expanded_transition
        )

        local refined_end = find_quietest_boundary(
            refinement_accessor,
            refinement_start,
            nominal_end,
            trailing_quiet_start,
            expanded_end
        )

        trim_end = math.max(0, item_length - refined_end)
    end

    reaper.DestroyAudioAccessor(refinement_accessor)

    refined_edge_trim_start = trim_start
    refined_edge_trim_end = trim_end
end

------------------------------------------------------------
-- UI ACTION AVAILABILITY
------------------------------------------------------------

local function get_single_selected_item()
    if reaper.CountSelectedMediaItems(0) ~= 1 then
        return nil
    end

    local selected_item = reaper.GetSelectedMediaItem(0, 0)

    if not selected_item
        or not reaper.ValidatePtr2(0, selected_item, "MediaItem*") then
        return nil
    end

    return selected_item
end

local function find_preceding_item(selected_item, known_track)
    local track = known_track or reaper.GetMediaItem_Track(selected_item)

    if not track then
        return nil, nil, nil
    end

    local selected_position = reaper.GetMediaItemInfo_Value(
        selected_item,
        "D_POSITION"
    )

    local previous_item = nil
    local previous_end = nil
    local item_count = reaper.CountTrackMediaItems(track)

    -- The nearest preceding clip is the one that starts before the selected
    -- item and has the latest ending position on the same track.
    for i = 0, item_count - 1 do

        local candidate = reaper.GetTrackMediaItem(track, i)

        if candidate ~= selected_item then

            local candidate_start = reaper.GetMediaItemInfo_Value(
                candidate,
                "D_POSITION"
            )

            if candidate_start < selected_position then

                local candidate_length = reaper.GetMediaItemInfo_Value(
                    candidate,
                    "D_LENGTH"
                )

                local candidate_end = candidate_start + candidate_length

                if not previous_end or candidate_end > previous_end then
                    previous_item = candidate
                    previous_end = candidate_end
                end
            end
        end
    end

    return previous_item, previous_end, selected_position
end

local function get_action_availability()
    local availability = {
        rescan = false,
        trim = false,
        cut = false,
        spacing = false
    }

    local selected_item = get_single_selected_item()

    if not selected_item then
        return availability
    end

    local selected_take = reaper.GetActiveTake(selected_item)
    local selected_length = reaper.GetMediaItemInfo_Value(
        selected_item,
        "D_LENGTH"
    )

    local scan_eligible =
        selected_take ~= nil
        and not reaper.TakeIsMIDI(selected_take)
        and selected_length ~= nil
        and selected_length > 0
        and selected_length <= MAX_SCAN_SECONDS

    availability.rescan = scan_eligible
    availability.spacing = find_preceding_item(selected_item) ~= nil

    local analysis_matches_selection =
        scan_eligible
        and item == selected_item
        and take == selected_take
        and #measurements > 0
        and math.abs(item_length - selected_length) <= 0.000001

    if analysis_matches_selection then
        local trim_start, trim_end = calculate_edge_trim_amounts()

        availability.trim = trim_start > 0 or trim_end > 0
        availability.cut = #regions > 0
    end

    return availability
end

------------------------------------------------------------
-- SCAN
------------------------------------------------------------

local function scan_selected_item()

    active_slider = nil
    local success, error_message = analyze_item()

    if not success then

        item = nil
        take = nil

        item_start = 0
        item_length = 0

        measurements = {}
        regions = {}

        status_message = error_message

        return false
    end

    rebuild_regions()

    status_message = string.format(
        "Analysis ready: %d quiet regions detected.",
        #regions
    )

    return true
end

------------------------------------------------------------
-- SELECTION SNAPSHOT
------------------------------------------------------------

local function snapshot_item_selection()

    local snapshot = {}

    local track_count = reaper.CountTracks(0)

    for t = 0, track_count - 1 do

        local track = reaper.GetTrack(0, t)
        local item_count = reaper.CountTrackMediaItems(track)

        for i = 0, item_count - 1 do

            local project_item =
                reaper.GetTrackMediaItem(track, i)

            snapshot[#snapshot + 1] = {
                item = project_item,
                selected =
                    reaper.IsMediaItemSelected(project_item)
            }
        end
    end

    return snapshot
end

local function restore_item_selection(snapshot, retained_pieces)

    for _, entry in ipairs(snapshot) do

        if reaper.ValidatePtr2(
            0,
            entry.item,
            "MediaItem*"
        ) then

            reaper.SetMediaItemSelected(
                entry.item,
                entry.selected
            )
        end
    end

    -- Select the surviving pieces from the edited item.
    for _, piece in ipairs(retained_pieces) do

        if reaper.ValidatePtr2(
            0,
            piece,
            "MediaItem*"
        ) then

            reaper.SetMediaItemSelected(piece, true)
        end
    end
end

------------------------------------------------------------
-- CUT & SCOOT
------------------------------------------------------------

local function perform_cut_and_scoot()

    if not item or not reaper.ValidatePtr2(
        0,
        item,
        "MediaItem*"
    ) then

        return false, "No valid item is loaded. Select one audio item."
    end

    if #regions == 0 then
        return false, "There are no detected quiet regions to edit."
    end

    -- Ensure the editor is still looking at the selected item.
    if reaper.GetSelectedMediaItem(0, 0) ~= item then

        return false,
            "The selected item has changed. Select it again to refresh analysis."
    end

    -- Ensure the active take has not changed.
    if reaper.GetActiveTake(item) ~= take then

        return false,
            "The active take has changed. Select it again to refresh analysis."
    end

    -- The item may have been moved since it was scanned. Its analysis
    -- offsets are still relative to the item, so refresh its project
    -- position before calculating split locations.
    item_start = reaper.GetMediaItemInfo_Value(item, "D_POSITION")

    local current_item_length = reaper.GetMediaItemInfo_Value(
        item,
        "D_LENGTH"
    )

    if math.abs(current_item_length - item_length) > 0.000001 then
        return false,
            "The loaded item length changed. Select it again to refresh analysis."
    end

    --------------------------------------------------------
    -- Exclude regions touching item boundaries.
    --
    -- This avoids ambiguous edge behavior when transition
    -- duration is set to zero.
    --------------------------------------------------------

    local editable_regions = {}

    for _, region in ipairs(regions) do

        if region.raw_start > EDGE_EPSILON
            and region.raw_end < item_length - EDGE_EPSILON then

            editable_regions[#editable_regions + 1] = region
        end
    end

    if #editable_regions == 0 then

        return false,
            "None of the detected regions are safely inside the item.\n\n"
            .. "Try increasing Transition duration."
    end

    --------------------------------------------------------
    -- Calculate the expected amount removed.
    --------------------------------------------------------

    local compression_fraction =
        1 - (remaining_gap_percent / 100)

    local total_removed = 0

    for _, region in ipairs(editable_regions) do
        total_removed = total_removed
            + (region.length * compression_fraction)
    end

    --------------------------------------------------------
    -- Final validation immediately before editing.
    --------------------------------------------------------

    if not reaper.ValidatePtr2(
        0,
        item,
        "MediaItem*"
    ) then

        return false, "The loaded item is no longer available."
    end

    if reaper.GetSelectedMediaItem(0, 0) ~= item then

        return false,
            "The selected item changed before editing. Select it again and retry."
    end

    local track = reaper.GetMediaItem_Track(item)

    if not track then
        return false, "Could not identify the item's track."
    end

    --------------------------------------------------------
    -- Save selection before editing.
    --------------------------------------------------------

    local selection_snapshot =
        snapshot_item_selection()

    --------------------------------------------------------
    -- Build edit boundaries.
    --------------------------------------------------------

    local boundaries = {}

    for _, region in ipairs(editable_regions) do

        boundaries[#boundaries + 1] =
            region.start_offset

        boundaries[#boundaries + 1] =
            region.end_offset
    end

    table.sort(boundaries)

    -- Remove duplicate boundaries.
    local unique_boundaries = {}

    for _, boundary in ipairs(boundaries) do

        local previous =
            unique_boundaries[#unique_boundaries]

        if not previous
            or math.abs(boundary - previous) > 0.000001 then

            unique_boundaries[#unique_boundaries + 1] =
                boundary
        end
    end

    --------------------------------------------------------
    -- Begin the actual edit.
    --------------------------------------------------------

    reaper.PreventUIRefresh(1)
    reaper.Undo_BeginBlock2(0)

    local edit_changed = false

    local success, result = pcall(function()

        ----------------------------------------------------
        -- Split all boundaries before moving anything.
        ----------------------------------------------------

        local segments = {}

        local current_piece = item
        local previous_offset = 0

        for _, boundary in ipairs(unique_boundaries) do

            local project_boundary =
                item_start + boundary

            local right_piece = reaper.SplitMediaItem(
                current_piece,
                project_boundary
            )

            if not right_piece then
                error("REAPER could not split the selected item.")
            end

            edit_changed = true

            segments[#segments + 1] = {
                item = current_piece,
                start_offset = previous_offset,
                end_offset = boundary
            }

            current_piece = right_piece
            previous_offset = boundary
        end

        segments[#segments + 1] = {
            item = current_piece,
            start_offset = previous_offset,
            end_offset = item_length
        }

        ----------------------------------------------------
        -- Mark the segments inside quiet regions.
        ----------------------------------------------------

        for _, segment in ipairs(segments) do

            local midpoint = (
                segment.start_offset
                + segment.end_offset
            ) / 2

            segment.is_gap = false

            for _, region in ipairs(editable_regions) do

                if midpoint >= region.start_offset
                    and midpoint <= region.end_offset then

                    segment.is_gap = true
                    break
                end
            end
        end

        ----------------------------------------------------
        -- Delete quiet segments.
        -- Calculate cumulative movement for later pieces.
        ----------------------------------------------------

        local retained_pieces = {}
        local cumulative_shift = 0

        for segment_index, segment in ipairs(segments) do

            if segment.is_gap then

                local fade_duration = current_fade_seconds()
                local previous_segment = segments[segment_index - 1]
                local following_segment = segments[segment_index + 1]

                if previous_segment and not previous_segment.is_gap then
                    if not set_item_fade_length(
                        previous_segment.item,
                        "D_FADEOUTLEN",
                        fade_duration
                    ) then
                        error("REAPER could not set the fade-out at a new cut.")
                    end
                end

                if following_segment and not following_segment.is_gap then
                    if not set_item_fade_length(
                        following_segment.item,
                        "D_FADEINLEN",
                        fade_duration
                    ) then
                        error("REAPER could not set the fade-in at a new cut.")
                    end
                end

                local gap_length =
                    segment.end_offset - segment.start_offset

                local deleted = reaper.DeleteTrackMediaItem(
                    track,
                    segment.item
                )

                if not deleted then
                    error("REAPER could not delete a quiet-region segment.")
                end

                cumulative_shift = cumulative_shift
                    + (gap_length * compression_fraction)

            else

                segment.new_position =
                    item_start
                    + segment.start_offset
                    - cumulative_shift

                retained_pieces[#retained_pieces + 1] =
                    segment.item
            end
        end

        ----------------------------------------------------
        -- Move surviving pieces.
        ----------------------------------------------------

        for _, segment in ipairs(segments) do

            if not segment.is_gap then

                local moved = reaper.SetMediaItemInfo_Value(
                    segment.item,
                    "D_POSITION",
                    segment.new_position
                )

                if not moved then
                    error("REAPER could not reposition a surviving segment.")
                end
            end
        end

        ----------------------------------------------------
        -- Restore previous selection and select the pieces.
        ----------------------------------------------------

        restore_item_selection(
            selection_snapshot,
            retained_pieces
        )

        return {
            piece_count = #retained_pieces,
            removed_time = total_removed,
            remaining_gap_percent = remaining_gap_percent
        }
    end)

    --------------------------------------------------------
    -- Always close the undo block.
    --------------------------------------------------------

    reaper.Undo_EndBlock2(
        0,
        "PaceMaker: Cut & Scoot",
        -1
    )

    reaper.PreventUIRefresh(-1)

    --------------------------------------------------------
    -- Recover from an incomplete edit.
    --------------------------------------------------------

    if not success then

        local rollback_ok = true
        if edit_changed then
            rollback_ok = reaper.Undo_DoUndo2(0) ~= false
        end
        reaper.UpdateArrange()

        local message = tostring(result)
        if edit_changed then
            if rollback_ok then
                message = message
                    .. "\n\nThe incomplete edit was rolled back."
            else
                message = message
                    .. "\n\nREAPER could not roll back the incomplete edit. Check the project before continuing."
            end
        else
            message = message .. "\n\nNo edit was made."
        end

        return false, message
    end

    reaper.UpdateArrange()

    return true, result
end

------------------------------------------------------------
-- WINDOW LAYOUT
------------------------------------------------------------

local function get_layout()

    local width = gfx.w
    local height = gfx.h

    local margin = 28
    local content_width = width - margin * 2

    local layout = {}

    layout.margin = margin
    layout.controls_w = content_width

    -- Lay the window out from the bottom up so the action buttons always
    -- stay inside the visible window, regardless of its height. The
    -- waveform absorbs whatever vertical space remains above the controls.
    local bottom_margin = 28
    layout.button_h = 38
    layout.button_y = height - bottom_margin - layout.button_h

    layout.preset_button_h = 34
    local preset_input_y = layout.button_y - 19 - layout.preset_button_h
    layout.preset_y = preset_input_y - 23
    layout.controls_y = layout.preset_y - 294

    layout.wave_x = margin
    layout.wave_y = 92
    layout.wave_w = content_width
    layout.wave_h = math.max(
        30,
        layout.controls_y - 38 - layout.wave_y
    )

    layout.slider_x = margin + 180
    -- Reserve space on the right for the longest value label
    -- (for example "-80.0 dBFS").
    layout.slider_w = math.max(100, content_width - 295)

    layout.preset_group_gap = 18
    layout.preset_group_w = (content_width - layout.preset_group_gap) / 2

    layout.sentence_x = margin
    layout.paragraph_x = margin + layout.preset_group_w + layout.preset_group_gap
    layout.preset_input_w = 76

    local preset_button_w = layout.preset_group_w
        - layout.preset_input_w - 10

    layout.sentence_controls = {
        input_x = layout.sentence_x,
        input_y = preset_input_y,
        input_w = layout.preset_input_w,
        input_h = layout.preset_button_h,
        button_x = layout.sentence_x + layout.preset_input_w + 10,
        button_y = preset_input_y,
        button_w = preset_button_w,
        button_h = layout.preset_button_h
    }

    layout.paragraph_controls = {
        input_x = layout.paragraph_x,
        input_y = preset_input_y,
        input_w = layout.preset_input_w,
        input_h = layout.preset_button_h,
        button_x = layout.paragraph_x + layout.preset_input_w + 10,
        button_y = preset_input_y,
        button_w = preset_button_w,
        button_h = layout.preset_button_h
    }

    layout.button_w = (content_width - 32) / 3

    layout.scan_x = margin
    layout.trim_x = margin + layout.button_w + 16
    layout.cut_x = margin + (layout.button_w + 16) * 2

    return layout
end

------------------------------------------------------------
-- DRAW BACKGROUND AND HEADER
------------------------------------------------------------

local function draw_background()

    gfx.set(0.07, 0.055, 0.05, 1)
    gfx.rect(0, 0, gfx.w, gfx.h, 1)
end

local function draw_header()

    draw_text(
        28, 20,
        SCRIPT_NAME .. "  v" .. VERSION,
        24,
        0.88, 0.76, 0.48
    )

    if item then

        draw_text(
            28, 53,
            string.format(
                "Item length: %s    Quiet areas: %d",
                format_time(item_length),
                #regions
            ),
            14
        )

    else

        draw_text(
            28, 53,
            "Waiting for one selected audio item...",
            14
        )
    end
end

------------------------------------------------------------
-- DRAW WAVEFORM
------------------------------------------------------------

local function draw_waveform(layout)

    local x = layout.wave_x
    local y = layout.wave_y
    local w = layout.wave_w
    local h = layout.wave_h

    draw_text(
        x, y - 25,
        "WAVEFORM PREVIEW",
        14
    )

    gfx.set(0.10, 0.085, 0.075, 1)
    gfx.rect(x, y, w, h, 1)

    if item and item_length > 0 then

        -- Internal quiet-region highlights for Cut & Scoot. Edge regions
        -- are excluded from `regions` and shown only by the trim
        -- highlights below.
        for _, region in ipairs(regions) do

            local rx = x +
                (region.start_offset / item_length) * w

            local rw =
                (region.length / item_length) * w

            gfx.set(0.85, 0.35, 0.08, 0.30)

            gfx.rect(
                rx,
                y,
                math.max(1, rw),
                h,
                1
            )
        end

        -- Quiet clip edges that are currently eligible for trimming.
        -- These use the same threshold and transition calculation as the
        -- Trim Clip Edges button, and update live as the sliders move.
        local trim_start, trim_end = calculate_edge_trim_amounts()

        gfx.set(0.85, 0.35, 0.08, 0.42)

        if trim_start > 0 then
            local edge_width = (trim_start / item_length) * w
            gfx.rect(x, y, math.max(1, edge_width), h, 1)
        end

        if trim_end > 0 then
            local edge_width = (trim_end / item_length) * w
            gfx.rect(
                x + w - edge_width,
                y,
                math.max(1, edge_width),
                h,
                1
            )
        end

        -- Center line
        local center = y + h / 2

        gfx.set(0.28, 0.25, 0.21, 1)
        gfx.line(x, center, x + w, center)

        -- Waveform
        local count = #measurements

        if count > 0 then

            local scale = h * 0.43

            gfx.set(0.76, 0.70, 0.52, 0.90)

            for i, measurement in ipairs(measurements) do

                local px = x +
                    ((i - 1) / count) * w

                local amplitude = clamp(
                    measurement.peak * waveform_scale,
                    0,
                    1
                )

                local half_height = amplitude * scale

                gfx.line(
                    px,
                    center - half_height,
                    px,
                    center + half_height
                )
            end
        end
    end

    gfx.set(0.35, 0.29, 0.22, 1)
    gfx.rect(x, y, w, h, 0)
end

------------------------------------------------------------
-- DRAW SLIDERS
------------------------------------------------------------

local function draw_slider(
    label,
    value_text,
    x,
    y,
    w,
    normalized
)

    draw_text(28, y - 5, label, 14)

    draw_text(
        x + w + 15,
        y - 5,
        value_text,
        14,
        0.88, 0.72, 0.45
    )

    -- Track
    gfx.set(0.27, 0.23, 0.19, 1)
    gfx.rect(x, y + 5, w, 6, 1)

    -- Filled portion
    gfx.set(0.70, 0.37, 0.16, 1)
    gfx.rect(x, y + 5, w * normalized, 6, 1)

    -- Handle
    local hx = x + w * normalized

    gfx.set(0.88, 0.72, 0.48, 1)
    gfx.circle(hx, y + 8, 8, 1)
end

local function draw_button(x, y, w, h, label, enabled, highlighted)

    if not enabled then
        gfx.set(0.18, 0.15, 0.13, 1)
    elseif highlighted then
        gfx.set(0.70, 0.30, 0.12, 1)
    else
        gfx.set(0.42, 0.20, 0.12, 1)
    end

    gfx.rect(x, y, w, h, 1)

    gfx.set(0.88, 0.72, 0.48, 1)
    gfx.rect(x, y, w, h, 0)

    if enabled then
        draw_text(
            x + 18,
            y + 10,
            label,
            15,
            0.95, 0.85, 0.67
        )
    else
        draw_text(
            x + 18,
            y + 10,
            label,
            15,
            0.45, 0.42, 0.37
        )
    end
end

local function draw_checkbox(x, y, label, checked, helper_text)
    gfx.set(0.27, 0.23, 0.19, 1)
    gfx.rect(x, y, 16, 16, 1)

    gfx.set(0.88, 0.72, 0.48, 1)
    gfx.rect(x, y, 16, 16, 0)

    if checked then
        gfx.set(0.85, 0.42, 0.16, 1)
        gfx.line(x + 3, y + 8, x + 7, y + 12)
        gfx.line(x + 7, y + 12, x + 14, y + 3)
    end

    draw_text(x + 25, y - 1, label, 14)

    if helper_text and helper_text ~= "" then
        gfx.setfont(1, "Arial", 14)
        local label_width = gfx.measurestr(label)
        draw_text(
            x + 25 + label_width + 12,
            y + 1,
            helper_text,
            12,
            0.60, 0.57, 0.48
        )
    end
end

local function draw_controls(layout, availability)

    local y = layout.controls_y

    draw_text(
        28, y - 25,
        "DETECTION, BOUNDARY AND FADE SETTINGS",
        14
    )

    local slider_x = layout.slider_x
    local slider_w = layout.slider_w

    draw_slider(
        "Maximum volume",
        string.format("%.1f dBFS", threshold_db),
        slider_x,
        y + 10,
        slider_w,
        (threshold_db + 80) / 60
    )

    draw_slider(
        "Minimum region length",
        string.format("%d ms", minimum_length_ms),
        slider_x,
        y + 44,
        slider_w,
        (minimum_length_ms - 50) / 950
    )

    draw_slider(
        "Transition duration",
        string.format("%d ms", transition_ms),
        slider_x,
        y + 78,
        slider_w,
        transition_ms / 200
    )

    draw_slider(
        "Waveform size",
        string.format("%.1fx", waveform_scale),
        slider_x,
        y + 112,
        slider_w,
        (waveform_scale - 0.5) / 11.5
    )

    draw_slider(
        "Remaining gap",
        string.format("%d%%", remaining_gap_percent),
        slider_x,
        y + 146,
        slider_w,
        remaining_gap_percent / 100
    )

    draw_slider(
        "Default fade",
        string.format("%d ms", fade_ms),
        slider_x,
        y + 180,
        slider_w,
        fade_ms / 100
    )

    draw_checkbox(
        28,
        y + 214,
        "Intelligent boundaries",
        intelligent_boundaries,
        "(automatically adjust cuts to the quietest detectable area)"
    )

    draw_text(
        28,
        y + 250,
        status_message,
        12,
        0.65, 0.62, 0.52
    )

    -- Sentence and paragraph spacing presets. Click the millisecond
    -- field to edit its value, then press the adjacent APPLY button.
    local preset_y = layout.preset_y
    local group_w = layout.preset_group_w

    draw_text(
        28,
        preset_y - 22,
        "CLIP SPACING PRESETS  (click a value to edit milliseconds)",
        14
    )

    local function draw_preset_group(controls, label, value, field_name)
        draw_text(controls.input_x, preset_y + 2, label, 13, 0.88, 0.76, 0.55)

        local display_value = tostring(value)
        if preset_field_focus == field_name then
            display_value = preset_field_buffer
        end

        gfx.set(0.10, 0.085, 0.075, 1)
        gfx.rect(
            controls.input_x,
            controls.input_y,
            controls.input_w,
            controls.input_h,
            1
        )
        gfx.set(0.55, 0.43, 0.29, 1)
        gfx.rect(
            controls.input_x,
            controls.input_y,
            controls.input_w,
            controls.input_h,
            0
        )
        draw_text(
            controls.input_x + 9,
            controls.input_y + 9,
            display_value,
            14
        )

        if preset_field_focus == field_name then
            draw_text(
                controls.input_x + controls.input_w - 14,
                controls.input_y + 9,
                "|",
                14
            )
        end

        local button_label = "APPLY"

        draw_button(
            controls.button_x,
            controls.button_y,
            controls.button_w,
            controls.button_h,
            button_label,
            availability.spacing,
            false
        )
    end

    draw_preset_group(
        layout.sentence_controls,
        "SENTENCE PAUSE (ms)",
        sentence_pause_ms,
        "sentence"
    )

    draw_preset_group(
        layout.paragraph_controls,
        "PARAGRAPH PAUSE (ms)",
        paragraph_pause_ms,
        "paragraph"
    )

    draw_button(
        layout.scan_x,
        layout.button_y,
        layout.button_w,
        layout.button_h,
        "RESCAN",
        availability.rescan,
        false
    )

    draw_button(
        layout.trim_x,
        layout.button_y,
        layout.button_w,
        layout.button_h,
        "TRIM CLIP EDGES",
        availability.trim,
        false
    )

    draw_button(
        layout.cut_x,
        layout.button_y,
        layout.button_w,
        layout.button_h,
        "CUT & SCOOT",
        availability.cut,
        false
    )
end

------------------------------------------------------------
-- UPDATE SLIDERS
------------------------------------------------------------

local function slider_value_from_mouse(
    mouse_x,
    slider_x,
    slider_w
)

    return clamp(
        (mouse_x - slider_x) / slider_w,
        0,
        1
    )
end

local function update_slider(mouse_x, layout)

    local normalized = slider_value_from_mouse(
        mouse_x,
        layout.slider_x,
        layout.slider_w
    )

    if active_slider == 1 then

        threshold_db = -80 + normalized * 60
        rebuild_regions()

    elseif active_slider == 2 then

        minimum_length_ms =
            math.floor(50 + normalized * 950)

        rebuild_regions()

    elseif active_slider == 3 then

        transition_ms =
            math.floor(normalized * 200)

        rebuild_regions()

    elseif active_slider == 4 then

        -- Display-only change.
        waveform_scale = 0.5 + normalized * 11.5

    elseif active_slider == 5 then

        remaining_gap_percent = math.floor(normalized * 100 + 0.5)

    elseif active_slider == 6 then

        fade_ms = math.floor(normalized * 100 + 0.5)
    end
end

------------------------------------------------------------
-- BUTTON ACTIONS
------------------------------------------------------------

local function handle_scan()

    last_selection_signature = nil
    pending_selection_signature = nil
    pending_selection_since = nil

    local success = scan_selected_item()
    local signature = get_selection_signature()
    last_selection_signature = signature

    if not success then return end
end


------------------------------------------------------------
-- CLIP SPACING PRESETS
------------------------------------------------------------

local function commit_preset_field()

    if not preset_field_focus then
        return
    end

    local value = tonumber(preset_field_buffer)

    if value then
        value = clamp(math.floor(value + 0.5), 0, 10000)

        if preset_field_focus == "sentence" then
            sentence_pause_ms = value
        elseif preset_field_focus == "paragraph" then
            paragraph_pause_ms = value
        end
    end

    preset_field_focus = nil
    preset_field_buffer = ""
    preset_field_edited = false
    save_settings()
end

local function apply_clip_spacing_preset(pause_ms)

    commit_preset_field()

    local selected_count = reaper.CountSelectedMediaItems(0)

    if selected_count ~= 1 then
        status_message = "Select exactly one clip to apply a spacing preset."
        return false
    end

    local selected_item = reaper.GetSelectedMediaItem(0, 0)

    if not selected_item or not reaper.ValidatePtr2(
        0,
        selected_item,
        "MediaItem*"
    ) then
        status_message = "The selected clip is no longer available."
        return false
    end

    local track = reaper.GetMediaItem_Track(selected_item)

    if not track then
        status_message = "Could not identify the selected clip's track."
        return false
    end

    local previous_item, previous_end, selected_position =
        find_preceding_item(selected_item, track)

    if not previous_item then
        status_message = "No preceding clip was found on the selected clip's track."
        return false
    end

    local target_position = previous_end + (pause_ms / 1000)

    reaper.Undo_BeginBlock2(0)
    reaper.PreventUIRefresh(1)

    local moved = reaper.SetMediaItemInfo_Value(
        selected_item,
        "D_POSITION",
        target_position
    )

    if not moved then
        -- Restore the original position in case REAPER reported failure
        -- after changing the item.
        reaper.SetMediaItemInfo_Value(
            selected_item,
            "D_POSITION",
            selected_position
        )
    end

    reaper.PreventUIRefresh(-1)

    if not moved then
        reaper.Undo_EndBlock2(
            0,
            "PaceMaker: Apply clip spacing preset (cancelled)",
            -1
        )
        reaper.UpdateArrange()
        status_message = "REAPER could not move the selected clip."
        return false
    end

    reaper.Undo_EndBlock2(
        0,
        string.format("PaceMaker: Set clip pause to %d ms", pause_ms),
        -1
    )

    reaper.UpdateArrange()

    -- Refresh the analysis immediately so the waveform and detected
    -- regions reflect the clip's new state and position.
    local scanned = scan_selected_item()
    last_selection_signature = get_selection_signature()
    pending_selection_signature = nil
    pending_selection_since = nil

    if scanned then
        status_message = string.format(
            "Pause set to %d ms. Clip scanned: %d quiet regions detected.",
            pause_ms,
            #regions
        )
    else
        status_message = string.format(
            "Pause set to %d ms, but the clip could not be scanned: %s",
            pause_ms,
            status_message
        )
    end

    return true
end

------------------------------------------------------------
-- TRIM QUIET AUDIO FROM THE CLIP EDGES
------------------------------------------------------------

local function perform_trim_clip_edges()

    if not item or not reaper.ValidatePtr2(0, item, "MediaItem*") then
        return false, "No valid item is loaded. Select one audio item."
    end

    if reaper.GetSelectedMediaItem(0, 0) ~= item then
        return false, "The selected item has changed. Select it again to refresh analysis."
    end

    if reaper.GetActiveTake(item) ~= take then
        return false, "The active take has changed. Select it again to refresh analysis."
    end

    local current_length = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
    if math.abs(current_length - item_length) > 0.000001 then
        return false, "The clip length changed. Select it again to refresh analysis."
    end

    if #measurements == 0 then
        return false, "There is no current analysis. Select the clip again to refresh it."
    end

    -- Shared with the waveform preview. This deliberately ignores
    -- minimum_length_ms because that setting applies only to internal gaps.
    local trim_start, trim_end, has_loud_audio =
        calculate_edge_trim_amounts()

    if not has_loud_audio then
        return false, "The entire clip is below the maximum-volume threshold. Nothing was trimmed."
    end

    if trim_start == 0 and trim_end == 0 then
        return false, "No quiet audio was found at the clip edges to trim."
    end

    local new_length = item_length - trim_start - trim_end
    if new_length < WINDOW_SECONDS then
        return false, "The requested trim would leave too little audio. Nothing was changed."
    end

    -- Edge trimming changes the source offset for every take. Refuse
    -- unsupported take layouts rather than risk shifting their audio.
    local take_count = reaper.CountTakes(item)
    local take_offsets = {}

    for i = 0, take_count - 1 do
        local current_take = reaper.GetTake(item, i)

        if not current_take or reaper.TakeIsMIDI(current_take) then
            return false, "This clip contains a MIDI or invalid take. Edge trimming was cancelled."
        end

        local reversed = reaper.GetMediaItemTakeInfo_Value(
            current_take,
            "B_REVERSE"
        )

        if reversed and reversed > 0.5 then
            return false, "This clip contains reversed audio. Edge trimming is not supported for reversed takes yet."
        end

        if reaper.GetTakeNumStretchMarkers
            and reaper.GetTakeNumStretchMarkers(current_take) > 0 then
            return false, "This clip contains stretch markers. Edge trimming was cancelled to protect them."
        end

        local playrate = reaper.GetMediaItemTakeInfo_Value(
            current_take,
            "D_PLAYRATE"
        )
        local start_offset = reaper.GetMediaItemTakeInfo_Value(
            current_take,
            "D_STARTOFFS"
        )

        if not playrate or playrate <= 0 or not start_offset then
            return false, "Could not safely determine a take's playback settings. Nothing was changed."
        end

        take_offsets[#take_offsets + 1] = {
            take = current_take,
            old_offset = start_offset,
            new_offset = start_offset + (trim_start * playrate)
        }
    end

    if take_count == 0 then
        return false, "The selected clip has no takes to trim."
    end

    local old_position = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
    local old_fade_in = reaper.GetMediaItemInfo_Value(item, "D_FADEINLEN")
    local old_fade_out = reaper.GetMediaItemInfo_Value(item, "D_FADEOUTLEN")
    local new_position = old_position + trim_start

    -- Final pointer/selection validation immediately before editing.
    if not reaper.ValidatePtr2(0, item, "MediaItem*")
        or reaper.GetSelectedMediaItem(0, 0) ~= item then
        return false, "The selected clip changed before trimming. Nothing was changed."
    end

    reaper.Undo_BeginBlock2(0)
    reaper.PreventUIRefresh(1)

    local position_ok = true
    if trim_start > 0 then
        position_ok = reaper.SetMediaItemInfo_Value(
            item,
            "D_POSITION",
            new_position
        )
    end

    local offsets_ok = true
    if position_ok and trim_start > 0 then
        for _, entry in ipairs(take_offsets) do
            if not reaper.SetMediaItemTakeInfo_Value(
                entry.take,
                "D_STARTOFFS",
                entry.new_offset
            ) then
                offsets_ok = false
                break
            end
        end
    end

    local length_ok = false
    if position_ok and offsets_ok then
        length_ok = reaper.SetMediaItemInfo_Value(
            item,
            "D_LENGTH",
            new_length
        )
    end

    if length_ok and trim_start > 0 then
        length_ok = set_item_fade_length(
            item,
            "D_FADEINLEN",
            current_fade_seconds()
        )
    end

    if length_ok and trim_end > 0 then
        length_ok = set_item_fade_length(
            item,
            "D_FADEOUTLEN",
            current_fade_seconds()
        )
    end

    if not length_ok then
        -- Roll back all values explicitly before closing the undo block.
        reaper.SetMediaItemInfo_Value(item, "D_POSITION", old_position)
        reaper.SetMediaItemInfo_Value(item, "D_LENGTH", item_length)
        reaper.SetMediaItemInfo_Value(item, "D_FADEINLEN", old_fade_in)
        reaper.SetMediaItemInfo_Value(item, "D_FADEOUTLEN", old_fade_out)

        for _, entry in ipairs(take_offsets) do
            reaper.SetMediaItemTakeInfo_Value(
                entry.take,
                "D_STARTOFFS",
                entry.old_offset
            )
        end
    end

    reaper.PreventUIRefresh(-1)

    if not length_ok then
        reaper.Undo_EndBlock2(0, "PaceMaker: Trim clip edges (cancelled)", -1)
        return false, "REAPER could not complete the edge trim. The clip was restored."
    end

    reaper.Undo_EndBlock2(
        0,
        "PaceMaker: Trim quiet clip edges",
        -1
    )

    reaper.UpdateArrange()

    return true, {
        start_trim = trim_start,
        end_trim = trim_end
    }
end


local function handle_trim_clip_edges()

    if not ensure_selected_item_analyzed() then
        return
    end

    local success, result = perform_trim_clip_edges()

    if not success then
        status_message = result
        return
    end

    local start_ms = math.floor(result.start_trim * 1000 + 0.5)
    local end_ms = math.floor(result.end_trim * 1000 + 0.5)

    -- Rebuild the analysis from the newly trimmed item immediately.
    local scanned = scan_selected_item()
    last_selection_signature = get_selection_signature()
    pending_selection_signature = nil
    pending_selection_since = nil

    if scanned then
        status_message = string.format(
            "Trimmed %d ms from start and %d ms from end. Analysis refreshed: %d quiet regions detected.",
            start_ms,
            end_ms,
            #regions
        )
    else
        status_message = string.format(
            "Trim completed (%d ms start, %d ms end), but analysis refresh failed: %s",
            start_ms,
            end_ms,
            status_message
        )
    end
end


local function handle_preset_keyboard(character)

    if not preset_field_focus or character < 0 then
        return
    end

    if character >= 48 and character <= 57 then
        if not preset_field_edited then
            preset_field_buffer = ""
            preset_field_edited = true
        end

        if #preset_field_buffer < 5 then
            preset_field_buffer = preset_field_buffer .. string.char(character)
        end

    elseif character == 8 or character == 127 then
        if not preset_field_edited then
            preset_field_buffer = ""
            preset_field_edited = true
        else
            preset_field_buffer = preset_field_buffer:sub(
                1,
                math.max(0, #preset_field_buffer - 1)
            )
        end

    elseif character == 13 then
        commit_preset_field()

    elseif character == 27 then
        preset_field_focus = nil
        preset_field_buffer = ""
        preset_field_edited = false
    end
end

local function handle_cut_and_scoot()

    if not ensure_selected_item_analyzed() then
        return
    end

    local success, result = perform_cut_and_scoot()

    if not success then

        clear_analysis(result)
        last_selection_signature = nil
        pending_selection_signature = nil
        pending_selection_since = nil

        if result ~= "Edit cancelled." then
            reaper.ShowMessageBox(
                result,
                SCRIPT_NAME,
                0
            )
        end

        return
    end

    local piece_count = result.piece_count
    local removed_time = result.removed_time

    -- The original item has been split into several surviving pieces.
    -- Clear the old analysis; the next single-item selection is analysed
    -- automatically by the selection monitor.
    clear_analysis("Edit complete. Select the next clip to analyse it automatically.")
    last_selection_signature = get_selection_signature()
    pending_selection_signature = nil
    pending_selection_since = nil

    status_message = string.format(
        "Edit complete: %d pieces created. Compressed %.2f seconds; %.0f%% of each gap remains. Select the next clip for automatic analysis.",
        piece_count,
        removed_time,
        remaining_gap_percent
    )
end

------------------------------------------------------------
-- AUTOMATIC SELECTION ANALYSIS
------------------------------------------------------------

local selection_scan_delay = 0.20

get_selection_signature = function()
    local selected_count = reaper.CountSelectedMediaItems(0)

    if selected_count ~= 1 then
        return "count:" .. tostring(selected_count), nil
    end

    local selected_item = reaper.GetSelectedMediaItem(0, 0)
    if not selected_item then return "none", nil end

    local selected_take = reaper.GetActiveTake(selected_item)
    local selected_length = reaper.GetMediaItemInfo_Value(selected_item, "D_LENGTH")

    return table.concat({
        tostring(selected_item),
        tostring(selected_take),
        string.format("%.9f", selected_length)
    }, "|"), selected_item
end

clear_analysis = function(message)
    cleanup_accessor()
    item = nil
    take = nil
    item_start = 0
    item_length = 0
    measurements = {}
    regions = {}
    refined_edge_trim_start = nil
    refined_edge_trim_end = nil
    status_message = message
end

local function update_selection_analysis()
    local signature, selected_item = get_selection_signature()

    if signature == last_selection_signature then
        pending_selection_signature = nil
        pending_selection_since = nil
        return
    end

    if signature ~= pending_selection_signature then
        pending_selection_signature = signature
        pending_selection_since = reaper.time_precise()
        return
    end

    if reaper.time_precise() - pending_selection_since >= selection_scan_delay then
        pending_selection_signature = nil
        pending_selection_since = nil
        last_selection_signature = signature

        if not selected_item then
            if signature == "count:0" then
                clear_analysis("Select one audio item. Analysis updates automatically.")
            else
                clear_analysis("Select exactly one audio item for analysis.")
            end
        else
            scan_selected_item()
        end
    end
end

ensure_selected_item_analyzed = function()
    if reaper.CountSelectedMediaItems(0) ~= 1 then
        clear_analysis("Select exactly one audio item before using this command.")
        return false
    end

    local selected_item = reaper.GetSelectedMediaItem(0, 0)
    if not selected_item then
        clear_analysis("No selected audio item.")
        return false
    end

    local selected_take = reaper.GetActiveTake(selected_item)
    local selected_length = reaper.GetMediaItemInfo_Value(selected_item, "D_LENGTH")

    local analysis_matches =
        item == selected_item
        and take == selected_take
        and #measurements > 0
        and math.abs(item_length - selected_length) <= 0.000001

    if not analysis_matches then
        last_selection_signature = nil
        pending_selection_signature = nil
        pending_selection_since = nil
        local scanned = scan_selected_item()
        local current_signature = get_selection_signature()
        last_selection_signature = current_signature
        return scanned
    end

    return true
end

------------------------------------------------------------
-- REAPER ACTION-LIST COMMAND BRIDGE
------------------------------------------------------------

local last_command_message = ""

local function process_external_command()
    local message = reaper.GetExtState(COMMAND_SECTION, "command")

    if message == "" or message == last_command_message then return end
    last_command_message = message

    local command = message:match("^([^|]+)")
    if not command then return end

    if command == "RESCAN" then
        last_selection_signature = nil
        pending_selection_signature = nil
        pending_selection_since = nil
        scan_selected_item()
        last_selection_signature = get_selection_signature()

    elseif command == "TRIM_EDGES" then
        if ensure_selected_item_analyzed() then handle_trim_clip_edges() end

    elseif command == "CUT_AND_SCOOT" then
        if ensure_selected_item_analyzed() then handle_cut_and_scoot() end

    elseif command == "SENTENCE_SPACING" then
        apply_clip_spacing_preset(sentence_pause_ms)

    elseif command == "PARAGRAPH_SPACING" then
        apply_clip_spacing_preset(paragraph_pause_ms)
    end
end

update_command_heartbeat = function()
    reaper.SetExtState(COMMAND_SECTION, "running", "1", false)
    reaper.SetExtState(COMMAND_SECTION, "heartbeat", tostring(reaper.time_precise()), false)
end

------------------------------------------------------------
-- MOUSE INTERACTION
------------------------------------------------------------

local function handle_mouse()

    local mouse_x = gfx.mouse_x
    local mouse_y = gfx.mouse_y
    local mouse_cap = gfx.mouse_cap

    local layout = get_layout()

    local left_down = (mouse_cap & 1) == 1
    local left_was_down = (previous_mouse_cap & 1) == 1

    local clicked = left_down and not left_was_down

    if clicked then

        local slider_y = layout.controls_y
        local availability = get_action_availability()

        -- Commit an edited preset value before changing focus or
        -- clicking somewhere else.
        local clicked_in_sentence_input = point_inside(
            mouse_x, mouse_y,
            layout.sentence_controls.input_x,
            layout.sentence_controls.input_y,
            layout.sentence_controls.input_w,
            layout.sentence_controls.input_h
        )

        local clicked_in_paragraph_input = point_inside(
            mouse_x, mouse_y,
            layout.paragraph_controls.input_x,
            layout.paragraph_controls.input_y,
            layout.paragraph_controls.input_w,
            layout.paragraph_controls.input_h
        )

        if preset_field_focus then
            local clicked_focus = nil
            if clicked_in_sentence_input then
                clicked_focus = "sentence"
            elseif clicked_in_paragraph_input then
                clicked_focus = "paragraph"
            end

            if clicked_focus ~= preset_field_focus then
                commit_preset_field()
            end
        end

        ----------------------------------------------------
        -- Sliders
        ----------------------------------------------------

        if point_inside(
            mouse_x, mouse_y,
            layout.slider_x, slider_y + 2,
            layout.slider_w, 20
        ) then
            active_slider = 1

        elseif point_inside(
            mouse_x, mouse_y,
            layout.slider_x, slider_y + 36,
            layout.slider_w, 20
        ) then
            active_slider = 2

        elseif point_inside(
            mouse_x, mouse_y,
            layout.slider_x, slider_y + 70,
            layout.slider_w, 20
        ) then
            active_slider = 3

        elseif point_inside(
            mouse_x, mouse_y,
            layout.slider_x, slider_y + 104,
            layout.slider_w, 20
        ) then
            active_slider = 4

        elseif point_inside(
            mouse_x, mouse_y,
            layout.slider_x, slider_y + 138,
            layout.slider_w, 20
        ) then
            active_slider = 5

        elseif point_inside(
            mouse_x, mouse_y,
            layout.slider_x, slider_y + 172,
            layout.slider_w, 20
        ) then
            active_slider = 6
        end

        if active_slider then
            update_slider(mouse_x, layout)

        elseif point_inside(
            mouse_x, mouse_y,
            28, slider_y + 210,
            layout.controls_w, 24
        ) then
            intelligent_boundaries = not intelligent_boundaries
            rebuild_regions()
            save_settings()

        ----------------------------------------------------
        -- Rescan button
        ----------------------------------------------------

        elseif point_inside(
            mouse_x, mouse_y,
            layout.scan_x,
            layout.button_y,
            layout.button_w,
            layout.button_h
        ) then
            if availability.rescan then
                handle_scan()
            end

        ----------------------------------------------------
        -- Trim Clip Edges button
        ----------------------------------------------------

        elseif point_inside(
            mouse_x, mouse_y,
            layout.trim_x,
            layout.button_y,
            layout.button_w,
            layout.button_h
        ) then
            if availability.trim then
                handle_trim_clip_edges()
            end

        ----------------------------------------------------
        -- Cut & Scoot button
        ----------------------------------------------------

        elseif point_inside(
            mouse_x, mouse_y,
            layout.cut_x,
            layout.button_y,
            layout.button_w,
            layout.button_h
        ) then
            if availability.cut then
                handle_cut_and_scoot()
            end

        ----------------------------------------------------
        -- Sentence and paragraph spacing value fields
        ----------------------------------------------------

        elseif clicked_in_sentence_input then
            if preset_field_focus ~= "sentence" then
                preset_field_focus = "sentence"
                preset_field_buffer = tostring(sentence_pause_ms)
                preset_field_edited = false
            end

        elseif clicked_in_paragraph_input then
            if preset_field_focus ~= "paragraph" then
                preset_field_focus = "paragraph"
                preset_field_buffer = tostring(paragraph_pause_ms)
                preset_field_edited = false
            end

        ----------------------------------------------------
        -- Sentence spacing preset button
        ----------------------------------------------------

        elseif point_inside(
            mouse_x, mouse_y,
            layout.sentence_controls.button_x,
            layout.sentence_controls.button_y,
            layout.sentence_controls.button_w,
            layout.sentence_controls.button_h
        ) then
            if availability.spacing then
                apply_clip_spacing_preset(sentence_pause_ms)
            end

        ----------------------------------------------------
        -- Paragraph spacing preset button
        ----------------------------------------------------

        elseif point_inside(
            mouse_x, mouse_y,
            layout.paragraph_controls.button_x,
            layout.paragraph_controls.button_y,
            layout.paragraph_controls.button_w,
            layout.paragraph_controls.button_h
        ) then
            if availability.spacing then
                apply_clip_spacing_preset(paragraph_pause_ms)
            end

        end
    end

    --------------------------------------------------------
    -- Slider dragging
    --------------------------------------------------------

    if left_down and active_slider then
        update_slider(mouse_x, layout)
    end

    if not left_down then
        if active_slider then save_settings() end
        active_slider = nil
    end

    previous_mouse_cap = mouse_cap
end

------------------------------------------------------------
-- MAIN DRAW LOOP
------------------------------------------------------------

local function draw_gui()

    draw_background()

    local layout = get_layout()
    local availability = get_action_availability()

    draw_header()
    draw_waveform(layout)
    draw_controls(layout, availability)

    gfx.update()
end

------------------------------------------------------------
-- START SCRIPT
------------------------------------------------------------

load_settings()
save_settings()

-- Clear stale command state from an interrupted previous run.
reaper.SetExtState(COMMAND_SECTION, "command", "", false)
update_command_heartbeat()

scan_selected_item()

last_selection_signature = get_selection_signature()
pending_selection_signature = nil
pending_selection_since = nil

gfx.init(
    SCRIPT_NAME .. " - v" .. VERSION,
    INITIAL_WIDTH,
    INITIAL_HEIGHT,
    0
)

local function main_loop()

    local character = gfx.getchar()

    if character < 0 then
        save_settings()
        reaper.SetExtState(COMMAND_SECTION, "running", "0", false)
        reaper.SetExtState(COMMAND_SECTION, "heartbeat", "", false)
        reaper.SetExtState(COMMAND_SECTION, "command", "", false)
        cleanup_accessor()
        gfx.quit()
        return
    end

    -- Minimum usable window dimensions.
    if gfx.w < MIN_WIDTH then
        gfx.w = MIN_WIDTH
    end

    if gfx.h < MIN_HEIGHT then
        gfx.h = MIN_HEIGHT
    end

    update_command_heartbeat()
    update_selection_analysis()
    process_external_command()

    handle_mouse()
    handle_preset_keyboard(character)
    draw_gui()

    reaper.defer(main_loop)
end

main_loop()
