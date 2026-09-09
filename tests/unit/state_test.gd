extends "res://tests/support/test_suite.gd"

# Tests for addons/playloop/telemetry/state_api.gd: the session-state
# accumulator that replaces v0.2 PlayloopSummaryApi.
#
# Session-state contract:
#
#   set_state(dict)         : merge into a buffer, last-writer-wins per key
#   increment_state(dict)   : numerically add for numbers, upsert otherwise
#   clear_state()           : empty the buffer + reset the flush guard
#   snapshot()              : defensive copy for heartbeat emission
#   flush_session_end()     : fire exactly ONE `session_summary` event per lifecycle
#
# No `_pl_source: "auto"` marker; no `session_summary` event name; no
# `summary:` sub-key on heartbeats. Those all belong to the v0.2 contract.

const StateScript = preload("res://addons/playloop/telemetry/state_api.gd")


# Minimal telemetry stub recording every track() call.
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


# ----- set_state ----------------------------------------------------

func test_set_state_merges_last_writer_wins() -> void:
    _state.set_state({ "souls": 100, "level": 1 })
    _state.set_state({ "souls": 250, "harvests": 3 })
    var snap: Dictionary = _state.snapshot()
    assert_eq(int(snap["souls"]), 250)
    assert_eq(int(snap["level"]), 1)
    assert_eq(int(snap["harvests"]), 3)


func test_set_state_null_value_deletes() -> void:
    _state.set_state({ "souls": 100, "void_pact": true })
    _state.set_state({ "void_pact": null })
    var snap: Dictionary = _state.snapshot()
    assert_false(snap.has("void_pact"))
    assert_eq(int(snap["souls"]), 100)


func test_set_state_null_input_is_noop() -> void:
    _state.set_state({ "souls": 100 })
    _state.set_state(null)
    assert_eq(int(_state.snapshot()["souls"]), 100)


func test_set_state_empty_keys_ignored() -> void:
    _state.set_state({ "": "drop", "valid": 1 })
    assert_false(_state.snapshot().has(""))
    assert_eq(int(_state.snapshot()["valid"]), 1)


# ----- increment_state ----------------------------------------------

func test_increment_state_numerically_adds() -> void:
    _state.set_state({ "harvests": 5 })
    _state.increment_state({ "harvests": 2 })
    _state.increment_state({ "harvests": 3 })
    assert_eq(int(_state.snapshot()["harvests"]), 10)


func test_increment_state_first_time_seeds_value() -> void:
    _state.increment_state({ "jar_clicks": 1 })
    _state.increment_state({ "jar_clicks": 1 })
    assert_eq(int(_state.snapshot()["jar_clicks"]), 2)


func test_increment_state_non_numeric_upserts() -> void:
    _state.set_state({ "stage": "tutorial" })
    _state.increment_state({ "stage": "act1" })
    assert_str_eq(String(_state.snapshot()["stage"]), "act1")


func test_increment_state_bool_does_not_numerically_add() -> void:
    # GDScript treats bool as a separate type but assigning false where
    # a number lived should NOT compute true+false=1. Guard like Python
    # / TypeScript / C# do.
    _state.set_state({ "flag": true })
    _state.increment_state({ "flag": false })
    assert_eq(_state.snapshot()["flag"], false)


# ----- clear_state --------------------------------------------------

func test_clear_state_empties_buffer_and_resets_flush_guard() -> void:
    _state.set_state({ "souls": 100 })
    _state.flush_session_end()
    assert_true(_state.has_flushed())

    _state.clear_state()
    assert_false(_state.has_flushed())
    assert_eq(_state.field_count(), 0)

    _state.set_state({ "souls": 200 })
    _state.flush_session_end()
    assert_eq(_telemetry.calls.size(), 2)
    assert_eq(int(_telemetry.calls[1]["data"]["souls"]), 200)


# ----- snapshot -----------------------------------------------------

func test_snapshot_is_defensive_copy() -> void:
    _state.set_state({ "souls": 100 })
    var snap: Dictionary = _state.snapshot()
    snap["souls"] = 999
    assert_eq(int(_state.snapshot()["souls"]), 100)


func test_snapshot_empty_buffer_returns_empty() -> void:
    assert_eq(_state.snapshot().size(), 0)


# ----- flush_session_end --------------------------------------------

func test_flush_session_end_fires_one_session_end_with_snapshot_at_top_level() -> void:
    _state.set_state({
        "souls": 764482,
        "void_pact": true,
        "demo_completed": true,
    })
    _state.flush_session_end()

    assert_eq(_telemetry.calls.size(), 1)
    assert_str_eq(String(_telemetry.calls[0]["name"]), "session_summary")
    var data: Dictionary = _telemetry.calls[0]["data"]
    assert_eq(int(data["souls"]), 764482)
    assert_eq(data["void_pact"], true)
    assert_eq(data["demo_completed"], true)


func test_flush_session_end_idempotent() -> void:
    _state.set_state({ "souls": 100 })
    _state.flush_session_end()
    _state.flush_session_end()
    _state.flush_session_end()
    assert_eq(_telemetry.calls.size(), 1)


func test_flush_session_end_fires_even_with_empty_buffer() -> void:
    # Drift guard vs v0.2 PlayloopSummaryApi which suppressed empty-
    # buffer flushes. The new contract always emits. A missing
    # session_summary forces a fall back to the last heartbeat (less
    # reliable).
    _state.flush_session_end()
    assert_eq(_telemetry.calls.size(), 1)
    assert_str_eq(String(_telemetry.calls[0]["name"]), "session_summary")
    assert_eq(_telemetry.calls[0]["data"].size(), 0)


func test_flush_session_end_no_pl_source_marker() -> void:
    _state.set_state({ "souls": 100 })
    _state.flush_session_end()
    assert_false(_telemetry.calls[0]["data"].has("_pl_source"))
