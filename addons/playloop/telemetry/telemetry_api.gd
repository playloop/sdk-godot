class_name PlayloopTelemetryApi
extends RefCounted

# Telemetry batcher. `track()` is synchronous (just appends to an in-memory
# buffer). `flush()` is async, so `await` it. `auto_batch()` spawns a Timer on
# the SceneTree root that calls `flush()` every `flush_interval_ms`.
#
# Single-flight: a `_flushing` flag prevents concurrent network calls. GDScript
# is single-threaded so a bool is enough: no lock needed.
#
# Per-launch session cache:
#   The server returns a `sessionId` on the first flush. We cache it on this
#   instance and send it back on every subsequent flush so the server treats
#   them as one continuous session. `start_session()` stages a deviceId +
#   metadata that ride along on the FIRST flush only (server stamps these on
#   session create). `end_session()` flushes with `sessionEnded: true` so the
#   server can kick AI analysis exactly once, then clears the cached state.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const PlayloopFocusListenerScript = preload("res://addons/playloop/telemetry/focus_listener.gd")
const PlayloopAutoInstrumentScript = preload("res://addons/playloop/telemetry/auto_instrument.gd")
const PlayloopRuntimeEnvScript = preload("res://addons/playloop/telemetry/runtime_env.gd")

var _http
var _parent: Node
var _flush_interval_ms: int
var _max_buffer_size: int

var _buffer: Array = []
var _flushing: bool = false
var _timer: Timer = null
# Internal Node child of _parent that forwards OS focus changes to track().
# Created in _init() so the consumer never has to wire it. Freed alongside
# the auto-batch timer in stop_auto_batch().
var _focus_listener: Node = null
# Internal Node child of _parent that auto-emits scene_changed / fps_drop /
# idle_start / idle_end / memory_pressure. Spawned in auto_batch() (so it
# shares the auto-batch lifecycle), freed in stop_auto_batch(). Stays null
# when no auto-instrument arm is enabled. Configured via
# set_auto_instrument_options().
var _auto_instrument: Node = null
var _auto_instrument_options: Dictionary = {}

# Suppress-in-editor gate. When false (the default), telemetry sends are
# suppressed while running in the editor or a development build so local
# playtesting doesn't pollute real session data. Set true to send anyway.
# Wired by Playloop.configure(); the legacy default keeps the long-standing
# "always send" behaviour for direct constructions in tests.
var _send_in_editor: bool = true
# Guards the one-time suppression warning so a long editor session logs once.
var _suppression_warned: bool = false

# Per-launch session state. Empty string == "no session yet"; we send no
# sessionId on the first flush and let the server mint one for us.
var _current_session_id: String = ""
# Staged by start_session(); sent on the FIRST flush only. Cleared once
# `_current_session_id` is set (either by start_session calling end_session
# first, or after the first successful flush).
var _device_id: String = ""
var _session_metadata: Dictionary = {}
# Tracks whether the staged device_id / metadata still need to be included
# on the next flush. Flips to false on first successful flush. Set true
# again by start_session().
var _pending_session_init: bool = false
# Tracks whether `start_session()` has been EXPLICITLY called for the
# current logical session. Used by the idempotency guard so that a
# second `start_session()` call before the first flush is a no-op
# (matches the cross-SDK contract). Distinct from `_pending_session_init`
# because configure-time auto-staging of `device_id` sets the latter but
# NOT this one. Otherwise `start_session(metadata, override_device_id)`
# after `configure({ "device_id": auto })` would be silently dropped.
var _explicit_session_started: bool = false

# Event-config hooks. Wired by Playloop.configure() so track()
# can consult sdk_ignore (drop on the wire) and link_to_summary
# (auto-merge into State). The hooks short-circuit when the ingest key
# can't be resolved to a game. Every track() then flows through
# unchanged. Shape: a Dictionary
# with keys "lookup" (Callable: event_name -> entry|null) and
# "merge_into_summary" (Callable: data -> void).
var _event_config_hooks: Variant = null

# Experiment-tags provider. A Callable returning Dictionary<exp_id,
# variant_key>. Wired by Playloop.configure() so the FIRST flush of a
# launch can tag the session with the SDK's pre-fetched A/B assignments
# Stays null until wired; an empty map means no experimentTags
# field is sent, so games that never use experiments have byte-for-byte
# unchanged payloads.
var _experiment_tags_provider: Variant = null


# Install the event-config hooks. Wired once by
# Playloop.configure() so track() can consult per-event flags without
# importing the state surface here.
func set_event_config_hooks(hooks: Variant) -> void:
    _event_config_hooks = hooks


# Install the experiment-tags provider. Wired once by
# Playloop.configure() so the first flush can attach the SDK's pre-fetched
# A/B assignments. Pass a Callable returning Dictionary, or null to detach.
func set_experiment_tags_provider(provider: Variant) -> void:
    _experiment_tags_provider = provider


# Install the auto-instrument options + suppress-in-editor flag. Wired once
# by Playloop.configure() before auto_batch() spawns the instrument Node.
# `options` mirrors PlayloopAutoInstrument._init's options (scenes / idle /
# fps / memory bools + idle_threshold_sec / fps_drop_threshold). `send_in_editor`
# gates the suppress-in-editor flush behaviour.
func set_auto_instrument_options(options: Dictionary, send_in_editor: bool) -> void:
    _auto_instrument_options = options.duplicate(true)
    _send_in_editor = send_in_editor


func _init(http, parent: Node, flush_interval_ms: int, max_buffer_size: int, device_id: String = "") -> void:
    _http = http
    _parent = parent
    _flush_interval_ms = flush_interval_ms
    _max_buffer_size = max_buffer_size
    _device_id = device_id
    # If a device_id was supplied via configure(), stage it for the next flush
    # without forcing the user to also call start_session().
    if device_id != "":
        _pending_session_init = true
    _start_focus_listener()


# Focus tracking: OS-level window focus changes emit `focus_lost` /
# `focus_gained` events so server-side can compute active play time
# (wall time minus idle gaps). Event names match the Unity SDK exactly
# so server-side math doesn't branch by SDK.
#
# Activated automatically in _init(). The consumer never wires this.
func _start_focus_listener() -> void:
    if _parent == null or not is_instance_valid(_parent):
        return
    if _focus_listener != null and is_instance_valid(_focus_listener):
        return
    _focus_listener = PlayloopFocusListenerScript.new(
        Callable(self, "_on_focus_lost"),
        Callable(self, "_on_focus_gained"),
    )
    _focus_listener.name = "PlayloopFocusListener"
    _parent.add_child(_focus_listener)


func _stop_focus_listener() -> void:
    if _focus_listener == null:
        return
    if is_instance_valid(_focus_listener):
        _focus_listener.queue_free()
    _focus_listener = null


func _on_focus_lost() -> void:
    track("focus_lost", { "timestampMs": int(Time.get_unix_time_from_system() * 1000.0) })


func _on_focus_gained() -> void:
    track("focus_gained", { "timestampMs": int(Time.get_unix_time_from_system() * 1000.0) })


# Queue an event for the next flush. Synchronous: no network call.
# Each event gets a short random hex id (12 chars) so the server can dedup
# per-session if a flush retry resends the same batch.
func track(name: String, data: Variant = null) -> void:
    if name == "":
        push_warning("telemetry.track() requires an event name.")
        return

    # Event-config consultation. The store stays empty until the ingest
    # key resolves to a game AND the prefetch settles. Events fired before
    # that flow through unchanged.
    if _event_config_hooks != null:
        var lookup: Callable = _event_config_hooks.get("lookup")
        var merge: Callable = _event_config_hooks.get("merge_into_summary")
        var flags: Variant = lookup.call(name) if lookup.is_valid() else null
        if flags is Dictionary:
            if flags.get("sdk_ignore", false) == true:
                return
            if flags.get("link_to_summary", false) == true and data is Dictionary and (data as Dictionary).size() > 0 and merge.is_valid():
                merge.call(data)

    var event: Dictionary = {
        "id": _generate_event_id(),
        "name": name,
        "timestamp": int(Time.get_unix_time_from_system() * 1000.0),
    }
    if data != null:
        event["data"] = data
    _buffer.append(event)
    if _buffer.size() > _max_buffer_size:
        _buffer.pop_front()  # evict oldest


# Short random id used for server-side dedup. 6 random bytes hex-encoded →
# 12 chars, well within the server's 1-24 char window.
func _generate_event_id() -> String:
    var crypto := Crypto.new()
    var bytes: PackedByteArray = crypto.generate_random_bytes(6)
    return bytes.hex_encode()


# Number of events currently buffered.
func pending_count() -> int:
    return _buffer.size()


# Defensive copy of the current pending-event buffer. Exposed for
# tests + diagnostics. Production callers should use flush() to
# actually deliver events.
func snapshot_pending() -> Array:
    return _buffer.duplicate(true)


# Test-only: drop every event currently in the buffer without sending
# it. Production code should call flush() to actually deliver events;
# this exists so tests can discard the constructor-fired session_start
# anchor row before asserting on subsequent track() calls.
func clear_buffer() -> void:
    _buffer.clear()


# Returns the cached session id (empty string if none yet).
func current_session_id() -> String:
    return _current_session_id


# Stage a session boundary. Doesn't hit the network. The staged device_id +
# metadata ride along on the next flush (which is when the server actually
# creates the session).
#
# Idempotent: if a session is already active (either staged via a prior
# start_session() or cached after the first flush returned a sessionId),
# this is a no-op. Staged metadata and device_id are NOT replaced. To start
# a fresh session with new metadata, call end_session() first (which clears
# state) and then call start_session() again. This matches the canonical TS
# SDK semantics: most forgiving in a long-running game loop, doesn't lose
# in-flight data, doesn't crash on accidental double-call from gameplay code.
#
# `device_id` is optional. If empty here AND a device_id was passed via
# `configure({ "device_id": ... })`, the configured value is preserved.
func start_session(metadata: Dictionary = {}, device_id: String = "") -> void:
    if _explicit_session_started or _current_session_id != "":
        # Already inside an active session, so ignore. Idempotent no-op,
        # matches TS SDK semantics. Call end_session() first if you want a
        # new session with different metadata. Note: we check the explicit
        # flag, NOT `_pending_session_init`, because configure() may have
        # pre-staged a device_id via `_pending_session_init` even though
        # the user never explicitly called start_session. That path must
        # still allow override here.
        return
    _session_metadata = metadata.duplicate(true)
    if device_id != "":
        _device_id = device_id
    _pending_session_init = true
    _explicit_session_started = true


# Flush whatever is currently buffered and signal session end so the server
# can kick AI analysis once. Clears cached session state on success so a
# follow-up start_session() / track() starts fresh.
#
# Returns null on success (including no-op when nothing was buffered + no
# session existed), or a PlayloopError on transport / API failure.
# Idempotent: calling it twice in a row when there's no state is a no-op.
func end_session() -> Variant:
    # Nothing to send AND no session was ever established. Nothing to do.
    if _buffer.is_empty() and _current_session_id == "":
        # Still clear any staged init so a follow-up start_session works clean.
        _device_id = ""
        _session_metadata = {}
        _pending_session_init = false
        _explicit_session_started = false
        return null

    var result = await _flush_internal(true)
    if result is PlayloopErrorScript:
        # Leave cached state intact so the caller can retry end_session().
        return result

    # Success. Clear all session state. Next track()/flush() starts fresh.
    _current_session_id = ""
    _device_id = ""
    _session_metadata = {}
    _pending_session_init = false
    _explicit_session_started = false
    return null


# Flush whatever is currently buffered. No-op if empty.
# Returns null on success, PlayloopError on failure (event order preserved).
func flush() -> Variant:
    return await _flush_internal(false)


# Internal flush. `session_ended` controls the sessionEnded payload flag.
func _flush_internal(session_ended: bool) -> Variant:
    if _flushing:
        return null

    # Suppress-in-editor gate. When send_in_editor is off (default for
    # configured clients) and we're in the editor or a development build,
    # nothing leaves the process. Local playtesting must not pollute real
    # session data. We still drain the buffer so it can't grow unbounded over
    # a long editor session, clear any staged session-init, and log a one-time
    # warning so the suppression is never a silent mystery. No-op in a release
    # export (is_development_build() is false).
    if not _send_in_editor and PlayloopRuntimeEnvScript.is_development_build():
        _buffer.clear()
        _pending_session_init = false
        _warn_editor_suppression_once()
        return null

    if _buffer.is_empty() and not session_ended:
        return null
    # session_ended with empty buffer + no cached session id is unreachable
    # because end_session() short-circuits that case above. But if the buffer
    # is empty and a session DOES exist, we still want to POST so the server
    # records the end-of-session signal.

    _flushing = true
    var events: Array = _buffer.duplicate()
    _buffer.clear()

    var body: Dictionary = { "events": events }
    if _current_session_id != "":
        body["sessionId"] = _current_session_id
    if _pending_session_init:
        if _device_id != "":
            body["deviceId"] = _device_id
        if not _session_metadata.is_empty():
            body["sessionMetadata"] = _session_metadata
        # Cross-game identity. Read from the persistent
        # PlayloopIdentityStore at flush time so a set_linked_id /
        # set_consent call between start_session and first flush picks
        # up. Godot SDK doesn't auto-detect a vendor id; callers wire
        # one explicitly if needed.
        var linked_id: String = PlayloopIdentityStore.get_linked_id()
        if not linked_id.is_empty():
            body["linkedId"] = linked_id
        var consent: String = PlayloopIdentityStore.get_consent()
        if not consent.is_empty():
            body["consentLevel"] = consent
        # Experiment assignments. Sent only on session-create
        # (first flush); the server re-validates and persists the matches.
        # Omitted entirely when no experiments were fetched, so payloads
        # for games that don't use experiments are unchanged.
        if _experiment_tags_provider is Callable and _experiment_tags_provider.is_valid():
            var tags: Variant = _experiment_tags_provider.call()
            if tags is Dictionary and (tags as Dictionary).size() > 0:
                body["experimentTags"] = tags
    if session_ended:
        body["sessionEnded"] = true

    var result = await _http.request_json("POST", "/api/telemetry", body)
    _flushing = false

    if result is PlayloopErrorScript:
        # Re-queue at the FRONT so order is preserved.
        var combined: Array = []
        combined.append_array(events)
        combined.append_array(_buffer)
        _buffer = combined
        return result

    # Cache the session id the server minted (or echoed back).
    if result is Dictionary:
        var sid = result.get("sessionId", null)
        if sid is String and sid != "":
            _current_session_id = sid

    # First flush succeeded. Staged session init has been delivered.
    _pending_session_init = false
    return null


# Start a background timer that flushes on an interval. Safe to call multiple
# times. Second call is a no-op.
func auto_batch() -> void:
    if _timer != null and is_instance_valid(_timer):
        return
    if _parent == null or not is_instance_valid(_parent):
        push_error("telemetry.auto_batch() requires a valid parent node.")
        return
    _timer = Timer.new()
    _timer.wait_time = float(_flush_interval_ms) / 1000.0
    _timer.autostart = true
    _timer.one_shot = false
    _parent.add_child(_timer)
    _timer.timeout.connect(_on_timer_tick)


func stop_auto_batch() -> void:
    # Also tears down the focus listener + auto-instrument node. All
    # background children of _parent should die together when the consumer
    # calls close(). The auto-batch timer itself is unchanged.
    _stop_focus_listener()
    _stop_auto_instrument()
    if _timer == null:
        return
    if is_instance_valid(_timer):
        _timer.queue_free()
    _timer = null


# Internal: never await directly; just kicks off a flush coroutine.
func _on_timer_tick() -> void:
    var _result = await flush()  # swallow errors, keep the timer firing


# Spawn the auto-instrument Node if at least one arm is enabled. Routes its
# events through track() so they flow the normal buffer → flush path (incl.
# the suppress-in-editor gate). Activated on configure() the same way the
# focus listener is, independent of auto_batch(). Idempotent + a no-op when
# no arm is enabled.
func start_auto_instrument() -> void:
    if _auto_instrument != null and is_instance_valid(_auto_instrument):
        return
    if _parent == null or not is_instance_valid(_parent):
        return
    var any_enabled := (
        bool(_auto_instrument_options.get("scenes", false)) or
        bool(_auto_instrument_options.get("idle", false)) or
        bool(_auto_instrument_options.get("fps", false)) or
        bool(_auto_instrument_options.get("memory", false))
    )
    if not any_enabled:
        return
    _auto_instrument = PlayloopAutoInstrumentScript.new(
        Callable(self, "track"),
        _auto_instrument_options,
    )
    _auto_instrument.name = "PlayloopAutoInstrument"
    _parent.add_child(_auto_instrument)


func _stop_auto_instrument() -> void:
    if _auto_instrument == null:
        return
    if is_instance_valid(_auto_instrument):
        _auto_instrument.queue_free()
    _auto_instrument = null


func _warn_editor_suppression_once() -> void:
    if _suppression_warned:
        return
    _suppression_warned = true
    push_warning(
        "[Playloop] Telemetry sends are suppressed in the editor / development " +
        "builds so local playtesting doesn't pollute your real session data. " +
        "Set send_in_editor=true in configure() (or the PlayloopSettings " +
        "resource) to send anyway. Pair it with environment=\"dev\" so the " +
        "editor traffic is easy to filter out."
    )
