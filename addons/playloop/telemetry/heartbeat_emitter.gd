class_name PlayloopHeartbeatEmitter
extends RefCounted

# SDK-owned heartbeat emitter.
#
# Every `interval_sec` seconds (default 60), fires one `session_heartbeat`
# event carrying:
#   tickNumber   : monotonic 1, 2, 3 … for ordering
#   playTimeSec  : elapsed seconds since start()
#   ... full current state from PlayloopStateApi.snapshot() at TOP LEVEL
#
# Heartbeats are the canonical liveness signal AND the crash-recovery
# source: when session_summary doesn't fire (force-kill, OS-evicted, lost
# network), the LAST heartbeat carries the most-recent snapshot so the
# session can still be recovered.
#
# Set interval_sec = 0 to disable heartbeats entirely.
#
# Threading: the emitter uses a regular Timer-style loop driven by
# Playloop's HTTP dispatcher's tree-process tick. We expose start() /
# stop() / emit_once() for the host to call. Since GDScript doesn't
# have an opinion on threading, the simplest reliable mechanism is a
# Timer node added under the active SceneTree. Created lazily on
# start(). If the SDK is constructed before SceneTree is ready (e.g.
# from an autoload _init), start() is deferred to _ready().


var _telemetry: Object = null
var _state: Object = null
var _interval_sec: float = 60.0

# Wall-clock when start() was called. Used to compute playTimeSec.
var _started_at_unix_ms: int = 0
# Monotonic tick counter (1, 2, 3 …).
var _tick: int = 0

# Timer is a Godot Timer node created lazily on start(). Null when not
# running. Owned by the host's scene tree (added under
# Engine.get_main_loop().root) so it stays alive across game ticks.
var _timer: Timer = null
var _stopped: bool = false


func _init(telemetry: Object, state: Object, interval_sec: float) -> void:
    _telemetry = telemetry
    _state = state
    _interval_sec = interval_sec


# Start the periodic emission. Idempotent. Repeat calls are no-ops
# after the first.
func start() -> void:
    if _interval_sec <= 0.0:
        return
    if _timer != null or _stopped:
        return
    _started_at_unix_ms = Time.get_ticks_msec()
    _tick = 0

    # Create a Godot Timer node and attach it under the main scene
    # tree's root so it ticks regardless of which scene the host is
    # currently in. The node is responsible for its own cleanup via
    # queue_free() in stop().
    _timer = Timer.new()
    _timer.wait_time = _interval_sec
    _timer.one_shot = false
    _timer.autostart = false
    _timer.process_callback = Timer.TIMER_PROCESS_IDLE
    _timer.timeout.connect(_on_tick)

    var main_loop: MainLoop = Engine.get_main_loop()
    if main_loop is SceneTree:
        var tree: SceneTree = main_loop
        tree.root.add_child(_timer)
        _timer.start()
    else:
        # No SceneTree available (test runner / headless context).
        # Tests should call emit_once() directly; production always
        # has a SceneTree.
        _timer.queue_free()
        _timer = null


# Halt the timer. Idempotent.
func stop() -> void:
    _stopped = true
    if _timer != null:
        _timer.stop()
        if is_instance_valid(_timer):
            _timer.queue_free()
        _timer = null


# Emit one heartbeat row. Exposed for tests (deterministic firing
# without waiting on the timer) and for callers that want to force a
# beat ahead of an auto-flush.
func emit_once() -> void:
    _tick += 1
    var play_time_sec: int = 0
    if _started_at_unix_ms > 0:
        play_time_sec = int(max(0, (Time.get_ticks_msec() - _started_at_unix_ms) / 1000.0))

    var snapshot: Dictionary = {}
    if _state != null:
        snapshot = _state.snapshot()

    var payload: Dictionary = {
        "tickNumber": _tick,
        "playTimeSec": play_time_sec,
    }
    for key in snapshot.keys():
        # Don't let a stray "tickNumber" / "playTimeSec" key in the
        # dev's state shadow the SDK-owned fields.
        if payload.has(key):
            continue
        payload[key] = snapshot[key]

    if _telemetry != null:
        _telemetry.track("session_heartbeat", payload)


# Read-only: number of heartbeats fired so far.
func tick_number() -> int:
    return _tick


# Read-only: whether the timer is currently running.
func is_running() -> bool:
    return _timer != null


func _on_tick() -> void:
    emit_once()
