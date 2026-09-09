class_name PlayloopStateApi
extends RefCounted

# Session-state accumulator.
#
# Canonical four-event SDK contract:
# `session_start` / `event` / `session_heartbeat` / `session_summary`.
# The snapshot lives at the event's TOP level: no nested `summary:`
# sub-key in heartbeats, no `_pl_source: "auto"` precedence marker.
#
# Mental model:
#   client.telemetry.track(name, props): IMMUTABLE historical events.
#   client.state.set_state({...}) /
#   client.state.increment_state({...}): MUTABLE accumulator.
#   The SDK fires the snapshot on every heartbeat AND once at session
#   end (auto-flush on NOTIFICATION_WM_CLOSE_REQUEST /
#   NOTIFICATION_APPLICATION_PAUSED on mobile, or manual via
#   client.end_session()).
#
# Reliability: best-effort. Clean shutdown → auto-flush fires
# session_summary with the final snapshot. Force-quit / OS-eviction →
# the SDK's last heartbeat event (which already carried the snapshot
# at top level) serves as the recovery source server-side. If a field
# MUST survive a crash, also fire it as a normal telemetry.track().


# Buffer maps field_name → value. Last-writer-wins per key. Null
# values are explicit deletes.
var _buffer: Dictionary = {}

# True once the FIRST flush of this accumulator's lifecycle has fired.
# Subsequent flushes are no-ops until clear_state() resets state.
var _flushed_once: bool = false

# Reference to the telemetry API so flush_session_end() can append
# the `session_summary` event to the outgoing batch. Set at construction.
var _telemetry: Object = null


func _init(telemetry: Object) -> void:
    _telemetry = telemetry


# Merge `partial` into the accumulator. Last-writer-wins per key.
# Null values explicitly DELETE the key. Null / missing input is a
# no-op.
func set_state(partial: Variant) -> void:
    if partial == null:
        return
    if not (partial is Dictionary):
        push_error("set_state() requires a Dictionary (or null)")
        return
    for key in partial.keys():
        var key_str: String = String(key)
        if key_str == "":
            continue
        var value: Variant = partial[key]
        if value == null:
            _buffer.erase(key_str)
            continue
        _buffer[key_str] = value


# Numeric-add into the accumulator. Falls back to set_state semantics
# (last-writer-wins) for non-numeric values or non-numeric existing
# keys. Useful for counters:
#
#   client.state.increment_state({ "harvests": 1, "jar_clicks": 1 })
func increment_state(partial: Variant) -> void:
    if partial == null:
        return
    if not (partial is Dictionary):
        push_error("increment_state() requires a Dictionary (or null)")
        return
    for key in partial.keys():
        var key_str: String = String(key)
        if key_str == "":
            continue
        var value: Variant = partial[key]
        if value == null:
            _buffer.erase(key_str)
            continue

        var has_existing: bool = _buffer.has(key_str)
        var existing: Variant = _buffer.get(key_str) if has_existing else null

        var value_is_num: bool = _is_numeric(value)
        var existing_is_num: bool = _is_numeric(existing)

        if value_is_num and existing_is_num:
            _buffer[key_str] = existing + value
        elif value_is_num and not has_existing:
            _buffer[key_str] = value
        else:
            # Non-numeric value, or existing key holds non-numeric
            # data. Fall through to set_state semantics.
            _buffer[key_str] = value


# Reset the accumulator mid-session. Drops all buffered fields AND
# clears the flush guard, so a subsequent flush_session_end() can fire
# again. Useful when a session-restart-without-end_session is needed.
func clear_state() -> void:
    _buffer.clear()
    _flushed_once = false


# Defensive copy of the current accumulator state. Used by the
# heartbeat emitter to attach the snapshot to every beat at TOP level
# no nested `summary:` sub-key.
#
# Returns an empty Dictionary when no state has been set. Heartbeats
# fire regardless of state.
func snapshot() -> Dictionary:
    return _buffer.duplicate()


# Flush the accumulator as a `session_summary` event. Idempotent: once
# flushed, subsequent calls within the same accumulator lifecycle are
# no-ops until clear_state() resets the state.
#
# Unlike the v0.2 PlayloopSummaryApi.flush(), this ALWAYS fires (even
# with an empty buffer). A missing session_summary row makes it
# ambiguous whether the session ended cleanly. The cost of an empty
# session_summary is one telemetry row; the cost of a missing one is a
# fall back to the last heartbeat and a less reliable result.
func flush_session_end() -> void:
    if _flushed_once:
        return
    _flushed_once = true
    var snap: Dictionary = _buffer.duplicate()
    if _telemetry == null:
        push_error("flush_session_end(): telemetry reference is null. Was configure() called?")
        return
    _telemetry.track("session_summary", snap)


# Number of buffered fields. Exposed for diagnostics.
func field_count() -> int:
    return _buffer.size()


# Whether flush_session_end() has already fired in this accumulator lifecycle.
func has_flushed() -> bool:
    return _flushed_once


# Internal: is the value a numeric type (int / float)? Excludes bool
# even though bool is convertible to int in GDScript. Devs don't
# want incrementing a bool to numerically add 1.
func _is_numeric(v: Variant) -> bool:
    if v is bool:
        return false
    return v is int or v is float
