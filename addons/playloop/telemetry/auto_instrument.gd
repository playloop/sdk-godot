class_name PlayloopAutoInstrument
extends Node

# Internal Node that auto-emits the "useful by default" telemetry events the
# SDK promises: scene changes, idle transitions, FPS drops, and (opt-in)
# memory pressure. Spawned by PlayloopTelemetryApi.auto_batch() alongside the
# focus listener. A consumer who calls auto_batch() gets all of this for free.
#
# The pure rate-limit + threshold logic lives in PlayloopAutoInstrumentEngine
# so it's unit-testable headless. This file is just the glue that pumps Godot
# state (Engine.get_frames_per_second, scene-tree changes, Input polling) into
# the engine each _process tick and dispatches the resulting events via the
# `track` Callable supplied at construction.
#
# Cross-engine parity: event names (fps_drop / scene_changed / idle_start /
# idle_end / memory_pressure) and payload field names match the Unity SDK
# exactly.

const PlayloopAutoInstrumentEngineScript = preload("res://addons/playloop/telemetry/auto_instrument_engine.gd")

# Stable sentinel for the "from" scene on the very first load, matching Unity.
const INITIAL_SCENE := "<initial>"

# A Callable(name: String, data: Variant), the telemetry track() sink.
var _track: Callable

# Per-event toggles, captured at construction so the consumer can't mutate
# them mid-run.
var _scenes_enabled: bool = false
var _idle_enabled: bool = false
var _fps_enabled: bool = false
var _memory_enabled: bool = false

var _engine = null

# Scene-change tracking. We snapshot the current scene name each tick and
# diff against the last seen value.
var _last_scene_name: String = INITIAL_SCENE
var _scene_baseline_set: bool = false

# Input-edge tracking for idle detection. We compare the global mouse
# position frame-to-frame and consult Input for keys / mouse buttons /
# touch so the idle clock resets on any user activity.
var _last_mouse_position: Vector2 = Vector2.ZERO
var _has_mouse_baseline: bool = false

# Focus seams. Godot sends focus notifications only on transitions, so the
# starting state is read once in _ready (a game launched in the background
# gets no initial focus-out). On Web, Godot does not implement
# NOTIFICATION_APPLICATION_FOCUS_*: canvas focus arrives as window focus
# (NOTIFICATION_WM_WINDOW_FOCUS_*), so that path is used there instead.
# Tests set _focus_probe and _is_web to drive both without a real window.
var _focus_probe: Callable = Callable()
var _is_web: bool = OS.has_feature("web")


# `track` is the telemetry sink: Callable(name: String, data: Variant).
# `options` keys (all bool unless noted):
#   scenes, idle, fps, memory:     per-event toggles
#   idle_threshold_sec (float):    0 → resolve default (30 desktop / 60 mobile)
#   fps_drop_threshold (float):    0 → engine default (30)
func _init(track: Callable, options: Dictionary = {}) -> void:
    _track = track
    _scenes_enabled = bool(options.get("scenes", false))
    _idle_enabled = bool(options.get("idle", false))
    _fps_enabled = bool(options.get("fps", false))
    _memory_enabled = bool(options.get("memory", false))

    var idle_threshold: float = float(options.get("idle_threshold_sec", 0.0))
    if idle_threshold <= 0.0:
        # Default 30s desktop / 60s mobile. OS.has_feature covers Android/iOS.
        var is_mobile := OS != null and (OS.has_feature("mobile") or OS.has_feature("android") or OS.has_feature("ios"))
        idle_threshold = 60.0 if is_mobile else 30.0
    var fps_threshold: float = float(options.get("fps_drop_threshold", 0.0))

    _engine = PlayloopAutoInstrumentEngineScript.new(idle_threshold, fps_threshold)
    # Only run per-frame work if at least one per-frame event is on. Scene
    # diffing also runs in _process, so enable processing whenever any of the
    # three frame-driven arms are live.
    set_process(_fps_enabled or _idle_enabled or _memory_enabled or _scenes_enabled)


func _ready() -> void:
    var focused_now: bool = bool(_focus_probe.call()) if _focus_probe.is_valid() else _window_is_focused()
    _engine.set_focused(focused_now)
    _engine.reset_idle(_now_sec())
    # Seed the scene baseline so the first real scene change fires once.
    _last_scene_name = _current_scene_name()
    _scene_baseline_set = true


# Pause fps_drop sampling while the OS window is unfocused (see
# PlayloopAutoInstrumentEngine.set_focused). Godot delivers these
# notifications to every Node in the tree, this one included.
func _notification(what: int) -> void:
    if _engine == null:
        return
    var focused := focus_from_notification(what, _is_web)
    if focused != -1:
        _engine.set_focused(focused == 1)


# Map a Godot notification to a focus change: 1 focused, 0 unfocused, -1 not
# a focus notification on this platform. Desktop and mobile use application
# focus; Web uses window (canvas) focus, the only path its backend sends.
static func focus_from_notification(what: int, is_web: bool) -> int:
    if is_web:
        if what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
            return 0
        if what == NOTIFICATION_WM_WINDOW_FOCUS_IN:
            return 1
        return -1
    if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
        return 0
    if what == NOTIFICATION_APPLICATION_FOCUS_IN:
        return 1
    return -1


# The window's focus right now. A headless run (CI, a dedicated server) has no
# window to ask, so it counts as focused and sampling behaves as before.
static func _window_is_focused() -> bool:
    if DisplayServer.get_name() == "headless":
        return true
    return DisplayServer.window_is_focused()


func _process(delta: float) -> void:
    if not _track.is_valid():
        return
    var now := _now_sec()

    if _scenes_enabled:
        _check_scene_change()

    if _fps_enabled:
        var fps: Dictionary = _engine.record_frame(delta, now)
        if fps.get("fire", false):
            _track.call("fps_drop", {
                "medianFps": fps["medianFps"],
                "lowFps": fps["lowFps"],
                "windowSec": fps["windowSec"],
            })

    if _idle_enabled:
        var idle: Dictionary = _engine.tick(_detect_input_this_frame(), now)
        match idle.get("outcome", "none"):
            "start":
                _track.call("idle_start", { "idleAfterSec": idle["idleAfterSec"] })
            "end":
                _track.call("idle_end", { "idleDurationSec": idle["idleDurationSec"] })

    if _memory_enabled:
        _check_memory_pressure(now)


# ───────────────────── scene_changed ─────────────────────

func _check_scene_change() -> void:
    var name := _current_scene_name()
    if not _scene_baseline_set:
        _last_scene_name = name
        _scene_baseline_set = true
        return
    if name != _last_scene_name:
        var from := _last_scene_name
        _last_scene_name = name
        _track.call("scene_changed", { "from": from, "to": name })


func _current_scene_name() -> String:
    var tree := get_tree()
    if tree == null:
        return INITIAL_SCENE
    var scene := tree.current_scene
    if scene == null or not is_instance_valid(scene):
        return INITIAL_SCENE
    var n := str(scene.name)
    return n if n != "" else INITIAL_SCENE


# ───────────────────── memory_pressure ─────────────────────

func _check_memory_pressure(now_sec: float) -> void:
    # Static (engine-tracked) memory usage vs peak. We fire when current
    # allocation is within 90% of the peak the process has ever held. A
    # cheap, allocation-driven proxy for "approaching this run's ceiling".
    var alloc_bytes: int = OS.get_static_memory_usage()
    var peak_bytes: int = OS.get_static_memory_peak_usage()
    if peak_bytes <= 0 or alloc_bytes <= 0:
        return
    if alloc_bytes < int(float(peak_bytes) * 0.9):
        return
    if not _engine.try_record_memory_event(now_sec):
        return
    _track.call("memory_pressure", {
        "totalMb": snappedf(float(peak_bytes) / (1024.0 * 1024.0), 0.1),
        "allocatedMb": snappedf(float(alloc_bytes) / (1024.0 * 1024.0), 0.1),
    })


# ───────────────────── idle input poll ─────────────────────

func _detect_input_this_frame() -> bool:
    # Any keyboard key, mouse button, or touch counts as activity, plus a
    # mouse-move delta. Best-effort, wrapped so headless / server builds that
    # lack an input singleton treat it as "no input" instead of crashing.
    if Input == null:
        return false
    if Input.is_anything_pressed():
        return true
    var pos := Input.get_last_mouse_velocity()
    if pos != Vector2.ZERO:
        return true
    # Fallback: explicit position delta (velocity can read zero between frames).
    var mouse := _global_mouse_position()
    if not _has_mouse_baseline:
        _last_mouse_position = mouse
        _has_mouse_baseline = true
        return false
    if mouse != _last_mouse_position:
        _last_mouse_position = mouse
        return true
    return false


func _global_mouse_position() -> Vector2:
    var vp := get_viewport()
    if vp != null:
        return vp.get_mouse_position()
    return Vector2.ZERO


func _now_sec() -> float:
    return float(Time.get_ticks_msec()) / 1000.0
