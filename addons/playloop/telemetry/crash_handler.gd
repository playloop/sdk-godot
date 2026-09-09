class_name PlayloopCrashHandler
extends RefCounted

# First-class crash reports.
#
# GDScript doesn't expose a global uncaught-exception trap the way
# other runtimes do, so the Godot SDK's crash story is a hybrid:
#
#   1. `push_error()` calls AND error reports surfaced by the engine
#      (via `Engine.get_script_language_handlers` doesn't exist as a
#      public API), so v1 relies on the dev calling
#      `Playloop.report_crash(stack, message)` from their own
#      try/except OR from a `_unhandled_input` / process error handler.
#      Future: hook `OS.crash_handler` if Godot exposes one.
#   2. On `NOTIFICATION_WM_CLOSE_REQUEST` we attempt a best-effort
#      session_summary flush; if the process is being torn down by an
#      unrecoverable engine error we can't intercept it from GDScript.
#
# Persistence + drain works identically to the other SDKs: persist
# each crash to `user://playloop-pending-crashes.json` and replay on
# the NEXT session start as a `crash_reported` event.
#
# Settings: pulled from the per-game event-config endpoint. When
# `crashes_enabled = false`, persistence is a no-op AND drained
# crashes are dropped on next flush.

const STORAGE_FILE := "user://playloop-pending-crashes.json"
const MAX_PERSISTED_BYTES := 64 * 1024
const MAX_STACK_BYTES := 12 * 1024
const MAX_RECENT_EVENTS := 50


# Default per-game crash settings: applied when the event-config
# fetch hasn't completed or returns no game block.
static func default_settings() -> Dictionary:
    return {
        "enabled": true,
        "recent_events_count": 5,
        "sample_rate": 1.0,
    }


# Read everything pending from disk, then clear the file. Returns the
# array of payloads as Dictionaries shaped per the SDK contract
# §8.1 (camelCase keys matching the wire format).
static func drain_pending() -> Array:
    if not FileAccess.file_exists(STORAGE_FILE):
        return []
    var f := FileAccess.open(STORAGE_FILE, FileAccess.READ)
    if f == null:
        return []
    var raw: String = f.get_as_text()
    f.close()
    var parsed: Variant = JSON.parse_string(raw)
    var out: Array = []
    if parsed is Array:
        for entry in parsed:
            if entry is Dictionary:
                out.append(entry)
    # Clear the file unconditionally so a malformed JSON doesn't
    # re-poison the next launch.
    var err: int = DirAccess.remove_absolute(ProjectSettings.globalize_path(STORAGE_FILE))
    if err != OK:
        # Fallback: write an empty array. user:// path may not
        # support remove on every platform.
        var w := FileAccess.open(STORAGE_FILE, FileAccess.WRITE)
        if w != null:
            w.store_string("[]")
            w.close()
    return out


# Persist one crash report to disk. Called from `Playloop.report_crash()`
# OR from a NOTIFICATION_CRASH-style hook when the engine surfaces one.
# `settings` is the resolved per-game crash settings; on `enabled=false`
# this is a no-op. Best-effort: I/O failures never raise.
static func persist_crash(
    settings: Dictionary,
    sdk_version: String,
    current_session_id: String,
    build_version: String,
    stack_trace: String,
    message: String,
    recent_events: Array,
    crashed_at_ms: int,
) -> void:
    if not bool(settings.get("enabled", true)):
        return
    var rate: float = float(settings.get("sample_rate", 1.0))
    if rate < 1.0 and randf() >= rate:
        return
    if stack_trace == "":
        return

    var capped_stack := stack_trace
    if capped_stack.length() > MAX_STACK_BYTES:
        capped_stack = capped_stack.substr(0, MAX_STACK_BYTES)
    var capped_message := message
    if capped_message.length() > 1000:
        capped_message = capped_message.substr(0, 1000)

    var count: int = int(settings.get("recent_events_count", 5))
    if count < 0:
        count = 0
    if count > MAX_RECENT_EVENTS:
        count = MAX_RECENT_EVENTS
    var recent: Array = []
    if count > 0 and recent_events.size() > 0:
        var start: int = max(0, recent_events.size() - count)
        for i in range(start, recent_events.size()):
            recent.append(recent_events[i])

    var platform_label := "Godot/%s" % OS.get_name()
    var payload := {
        "crashedSessionId": current_session_id,
        "stackTrace": capped_stack,
        "message": capped_message,
        "buildVersion": build_version,
        "sdkVersion": sdk_version,
        "platform": platform_label,
        "recentEvents": recent,
        "crashedAtMs": crashed_at_ms,
    }

    # Read-modify-write: accumulate alongside any prior persisted
    # crashes so a crash storm doesn't lose data.
    var existing: Array = []
    if FileAccess.file_exists(STORAGE_FILE):
        var rf := FileAccess.open(STORAGE_FILE, FileAccess.READ)
        if rf != null:
            var raw: String = rf.get_as_text()
            rf.close()
            var parsed: Variant = JSON.parse_string(raw)
            if parsed is Array:
                existing = parsed
    existing.append(payload)

    # Trim oldest until under quota. Crash-loops shouldn't fill user
    # storage. Re-serialize each iteration since the byte count of
    # a single payload varies.
    var serialized: String = JSON.stringify(existing)
    while existing.size() > 0 and serialized.length() > MAX_PERSISTED_BYTES:
        existing.pop_front()
        serialized = JSON.stringify(existing)

    var wf := FileAccess.open(STORAGE_FILE, FileAccess.WRITE)
    if wf == null:
        return
    wf.store_string(serialized)
    wf.close()
