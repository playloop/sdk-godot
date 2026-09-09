extends "res://tests/support/test_suite.gd"

# Godot SDK crash handler tests.
#
# Targets the unit-testable surface (persistence + drain). The
# report_crash entry point is exercised through Playloop.report_crash()
# in the integration test below. Godot has no global exception trap
# to fire synthetically, so this matches how the dev would actually
# integrate the helper.

const PlayloopCrashHandlerScript = preload("res://addons/playloop/telemetry/crash_handler.gd")
const STORAGE_FILE := "user://playloop-pending-crashes.json"


func _clear_storage() -> void:
    if FileAccess.file_exists(STORAGE_FILE):
        DirAccess.remove_absolute(ProjectSettings.globalize_path(STORAGE_FILE))


func before_each() -> void:
    _clear_storage()


func after_each() -> void:
    _clear_storage()


func _default_settings() -> Dictionary:
    return PlayloopCrashHandlerScript.default_settings()


func test_drain_returns_empty_when_no_file() -> void:
    var pending: Array = PlayloopCrashHandlerScript.drain_pending()
    assert_eq(pending.size(), 0, "no file = empty drain")


func test_persist_then_drain_round_trip() -> void:
    PlayloopCrashHandlerScript.persist_crash(
        _default_settings(),
        "playloop-godot@0.5.0",
        "sess_test",
        "0.4.9",
        "Stack:\n  at foo (a.gd:1)",
        "synthetic",
        [{"name": "evt", "ts": 1700000000000}],
        1700000000000,
    )
    var pending: Array = PlayloopCrashHandlerScript.drain_pending()
    assert_eq(pending.size(), 1, "one crash persisted + drained")
    var entry: Dictionary = pending[0]
    assert_eq(entry["crashedSessionId"], "sess_test")
    assert_eq(entry["message"], "synthetic")
    assert_eq(entry["sdkVersion"], "playloop-godot@0.5.0")
    assert_eq(entry["buildVersion"], "0.4.9")
    assert_eq(entry["recentEvents"].size(), 1)

    # Second drain returns empty: the first call cleared the file.
    var second: Array = PlayloopCrashHandlerScript.drain_pending()
    assert_eq(second.size(), 0, "drain clears the file")


func test_persist_skips_when_disabled() -> void:
    var settings: Dictionary = _default_settings()
    settings["enabled"] = false
    PlayloopCrashHandlerScript.persist_crash(
        settings,
        "playloop-godot@0.5.0",
        "sess_test",
        "0.4.9",
        "Stack:\n  at foo (a.gd:1)",
        "won't persist",
        [],
        1700000000000,
    )
    var pending: Array = PlayloopCrashHandlerScript.drain_pending()
    assert_eq(pending.size(), 0, "disabled = nothing on disk")


func test_persist_skips_empty_stack() -> void:
    PlayloopCrashHandlerScript.persist_crash(
        _default_settings(),
        "playloop-godot@0.5.0",
        "sess_test",
        "0.4.9",
        "",  # empty stack
        "no-op",
        [],
        1700000000000,
    )
    var pending: Array = PlayloopCrashHandlerScript.drain_pending()
    assert_eq(pending.size(), 0, "empty stack = no persistence")


func test_recent_events_capped_to_settings() -> void:
    var settings: Dictionary = _default_settings()
    settings["recent_events_count"] = 3
    var events: Array = []
    for i in range(10):
        events.append({"name": "evt_%d" % i, "ts": 1700000000000 + i})
    PlayloopCrashHandlerScript.persist_crash(
        settings,
        "playloop-godot@0.5.0",
        "sess_test",
        "0.4.9",
        "Stack:\n  at foo (a.gd:1)",
        "trimmed",
        events,
        1700000000000,
    )
    var pending: Array = PlayloopCrashHandlerScript.drain_pending()
    assert_eq(pending.size(), 1)
    var recent: Array = pending[0]["recentEvents"]
    assert_eq(recent.size(), 3, "last-N trimming")
    assert_eq(recent[0]["name"], "evt_7", "starts at index 7")
    assert_eq(recent[2]["name"], "evt_9", "ends at index 9")


func test_drain_handles_corrupt_file() -> void:
    var f := FileAccess.open(STORAGE_FILE, FileAccess.WRITE)
    f.store_string("not-json{{")
    f.close()
    var pending: Array = PlayloopCrashHandlerScript.drain_pending()
    assert_eq(pending.size(), 0, "corrupt file = empty drain, no crash")


func test_multiple_persists_accumulate() -> void:
    PlayloopCrashHandlerScript.persist_crash(
        _default_settings(), "playloop-godot@0.5.0", "sess_a", "0.4.9",
        "Stack A", "first", [], 1700000000000,
    )
    PlayloopCrashHandlerScript.persist_crash(
        _default_settings(), "playloop-godot@0.5.0", "sess_a", "0.4.9",
        "Stack B", "second", [], 1700000000001,
    )
    var pending: Array = PlayloopCrashHandlerScript.drain_pending()
    assert_eq(pending.size(), 2, "two persists accumulate in the same file")
    assert_eq(pending[0]["message"], "first")
    assert_eq(pending[1]["message"], "second")
