class_name PlayloopAutoInstrumentEngine
extends RefCounted

# Pure-logic kernel for PlayloopAutoInstrument. Holds the rolling FPS window,
# the idle state machine, and the rate-limiting state for the auto-emitted
# events. Kept free of any SceneTree / Input / Engine glue so the logic is
# covered by plain headless tests (the Node layer pumps real values in).
#
# Mirrors the Unity SDK's AutoInstrumentEngine 1:1 (thresholds, cooldowns,
# window length, payload field semantics) so server-side math never branches
# by SDK.

# Min seconds between consecutive fps_drop events.
const FPS_DROP_COOLDOWN_SEC := 5.0
# Rolling-window length (seconds) for the median FPS calculation.
const FPS_WINDOW_SEC := 3.0
# Min seconds between consecutive memory_pressure events.
const MEMORY_COOLDOWN_SEC := 30.0
# Need at least this many frames in the window before trusting the median.
const FPS_MIN_SAMPLES := 30

# Idle threshold (seconds), captured at construction so changes mid-session
# don't yank the state machine sideways. The Node layer resolves the default
# (30s desktop / 60s mobile) and feeds it in.
var idle_threshold_sec: float = 30.0
var fps_drop_threshold: float = 30.0

# fps rolling window: per-frame deltas (sec) + the time each was recorded.
var _fps_deltas: Array[float] = []
var _fps_times: Array[float] = []
var _last_fps_drop_at_sec: float = -INF
# Window focus. While the OS window is unfocused the game is often throttled
# on purpose (a background frame cap, or the OS slowing an occluded window),
# so a low frame rate there is not stutter the player sees. Sampling pauses.
var _focused: bool = true

# memory cooldown
var _last_memory_event_at_sec: float = -INF

# idle state
var _is_idle: bool = false
var _idle_entered_at_sec: float = 0.0
var _last_input_at_sec: float = 0.0


func _init(idle_threshold: float = 30.0, fps_threshold: float = 30.0) -> void:
    idle_threshold_sec = idle_threshold if idle_threshold > 0.0 else 30.0
    fps_drop_threshold = fps_threshold if fps_threshold > 0.0 else 30.0


# Read-only diagnostic: is the engine currently in the idle state?
func is_idle() -> bool:
    return _is_idle


# Decide whether to emit a memory_pressure event. Returns false when called
# inside the cooldown window so we don't spam.
func try_record_memory_event(now_sec: float) -> bool:
    if now_sec - _last_memory_event_at_sec < MEMORY_COOLDOWN_SEC:
        return false
    _last_memory_event_at_sec = now_sec
    return true


# Record one frame of FPS data and report whether an fps_drop event should
# fire. Trailing-3s window; median is the middle frame-rate of kept samples.
# Throttled to one drop every FPS_DROP_COOLDOWN_SEC so a sustained slow patch
# produces one event, not 180/min.
#
# Returns a Dictionary: { "fire": bool, "medianFps": float, "lowFps": float,
# "windowSec": float }. `fire` is false on every non-firing tick.
func record_frame(delta_sec: float, now_sec: float) -> Dictionary:
    if delta_sec <= 0.0 or is_nan(delta_sec) or is_inf(delta_sec):
        return { "fire": false }
    if not _focused:
        return { "fire": false }

    _fps_deltas.append(delta_sec)
    _fps_times.append(now_sec)

    # Drop samples older than the window. Both lists move in lockstep.
    var cutoff := now_sec - FPS_WINDOW_SEC
    var trim := 0
    while trim < _fps_times.size() and _fps_times[trim] < cutoff:
        trim += 1
    if trim > 0:
        _fps_times = _fps_times.slice(trim)
        _fps_deltas = _fps_deltas.slice(trim)

    if _fps_deltas.size() < FPS_MIN_SAMPLES:
        return { "fire": false }

    # Convert deltas to instantaneous FPS, sort a copy, pick the median.
    var fps_copy: Array[float] = []
    for d in _fps_deltas:
        fps_copy.append(1.0 / d)
    fps_copy.sort()
    var median: float = fps_copy[fps_copy.size() / 2]
    var low: float = fps_copy[0]

    if median >= fps_drop_threshold:
        return { "fire": false }
    if now_sec - _last_fps_drop_at_sec < FPS_DROP_COOLDOWN_SEC:
        return { "fire": false }

    _last_fps_drop_at_sec = now_sec
    return {
        "fire": true,
        "medianFps": snappedf(median, 0.01),
        "lowFps": snappedf(low, 0.01),
        "windowSec": FPS_WINDOW_SEC,
    }


# Tell the engine whether the OS window has focus. While unfocused,
# record_frame() neither samples nor fires. On refocus the rolling window is
# cleared, so a drop needs FPS_MIN_SAMPLES fresh focused frames before it can
# fire and throttled background frames never leak into the median.
func set_focused(focused: bool) -> void:
    if focused and not _focused:
        _fps_deltas.clear()
        _fps_times.clear()
    _focused = focused


# Read-only diagnostic: does the engine believe the window has focus?
func is_focused() -> bool:
    return _focused


# Run the idle state machine for one tick. Pass `input_this_frame` = true on
# every frame where the user pressed a key, moved the mouse, or touched the
# screen. Flips to idle after idle_threshold_sec with no input, and back to
# active the moment input returns.
#
# Returns a Dictionary: { "outcome": "none"|"start"|"end",
# "idleAfterSec": float, "idleDurationSec": float }.
func tick(input_this_frame: bool, now_sec: float) -> Dictionary:
    if input_this_frame:
        _last_input_at_sec = now_sec
        if _is_idle:
            var dur := now_sec - _idle_entered_at_sec
            _is_idle = false
            return { "outcome": "end", "idleDurationSec": snappedf(dur, 0.01) }
        return { "outcome": "none" }

    if not _is_idle and now_sec - _last_input_at_sec >= idle_threshold_sec:
        _is_idle = true
        _idle_entered_at_sec = now_sec
        return { "outcome": "start", "idleAfterSec": idle_threshold_sec }

    return { "outcome": "none" }


# Reset the idle clock so the next tick() treats `now` as the most recent
# input. Called when a fresh session / the engine first starts.
func reset_idle(now_sec: float) -> void:
    _is_idle = false
    _last_input_at_sec = now_sec
    _idle_entered_at_sec = 0.0
