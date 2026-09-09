extends "res://tests/support/test_suite.gd"

# Tests for addons/playloop/telemetry/heartbeat_emitter.gd: the
# SDK-owned heartbeat emitter. Contract per
# Heartbeat contract:
#
#   - One `session_heartbeat` event every `interval_sec` seconds.
#   - Each beat carries `tickNumber` (monotonic 1, 2, 3 …),
#     `playTimeSec`, and the full current state snapshot at top level.
#   - `interval_sec = 0` disables emission.
#   - start() is idempotent; stop() is idempotent.

const HeartbeatScript = preload("res://addons/playloop/telemetry/heartbeat_emitter.gd")
const StateScript = preload("res://addons/playloop/telemetry/state_api.gd")


class RecordingTelemetry:
    extends RefCounted
    var calls: Array = []
    func track(name: String, data: Variant = null) -> void:
        calls.append({ "name": name, "data": data })


var _telemetry
var _state


func before_each() -> void:
    _telemetry = RecordingTelemetry.new()
    _state = StateScript.new(_telemetry)


# ----- emit_once ----------------------------------------------------

func test_emit_once_fires_heartbeat_with_tick_play_time_and_snapshot() -> void:
    _state.set_state({ "souls": 100, "level": 1 })
    var em = HeartbeatScript.new(_telemetry, _state, 60.0)
    em.emit_once()

    assert_eq(_telemetry.calls.size(), 1)
    var ev = _telemetry.calls[0]
    assert_str_eq(String(ev["name"]), "session_heartbeat")
    var data: Dictionary = ev["data"]
    assert_eq(int(data["tickNumber"]), 1)
    assert_true(data.has("playTimeSec"))
    assert_eq(int(data["souls"]), 100)
    assert_eq(int(data["level"]), 1)


func test_emit_once_tick_number_monotonic() -> void:
    var em = HeartbeatScript.new(_telemetry, _state, 60.0)
    em.emit_once()
    em.emit_once()
    em.emit_once()
    var ticks = []
    for c in _telemetry.calls:
        ticks.append(int(c["data"]["tickNumber"]))
    assert_eq(ticks, [1, 2, 3])


func test_emit_once_snapshot_taken_at_emit_time() -> void:
    var em = HeartbeatScript.new(_telemetry, _state, 60.0)
    em.emit_once()
    _state.set_state({ "souls": 500 })
    em.emit_once()
    assert_false(_telemetry.calls[0]["data"].has("souls"))
    assert_eq(int(_telemetry.calls[1]["data"]["souls"]), 500)


func test_emit_once_no_summary_subkey() -> void:
    # Drift guard vs v0.2 PlayloopSummaryApi heartbeat-carry shape,
    # which attached state under `payload.summary`. The new contract
    # puts state directly at the event root.
    _state.set_state({ "souls": 100 })
    var em = HeartbeatScript.new(_telemetry, _state, 60.0)
    em.emit_once()
    var data: Dictionary = _telemetry.calls[0]["data"]
    assert_false(data.has("summary"))
    assert_eq(int(data["souls"]), 100)


func test_emit_once_empty_state_still_fires() -> void:
    var em = HeartbeatScript.new(_telemetry, _state, 60.0)
    em.emit_once()
    assert_eq(_telemetry.calls.size(), 1)
    assert_str_eq(String(_telemetry.calls[0]["name"]), "session_heartbeat")
    assert_eq(int(_telemetry.calls[0]["data"]["tickNumber"]), 1)


# ----- timer behavior ----------------------------------------------

func test_interval_zero_disables() -> void:
    var em = HeartbeatScript.new(_telemetry, _state, 0.0)
    em.start()
    assert_false(em.is_running())
    # Wait a beat. Nothing should fire.
    await Engine.get_main_loop().create_timer(0.1).timeout
    assert_eq(_telemetry.calls.size(), 0)


func test_stop_is_idempotent() -> void:
    var em = HeartbeatScript.new(_telemetry, _state, 0.0)
    em.start()
    em.stop()
    em.stop()
    em.stop()
    # No exception thrown.
    assert_false(em.is_running())
