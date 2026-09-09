class_name PlayloopInert
extends RefCounted

# Inert (disabled-mode) stand-ins for every nested namespace.
#
# Playloop.new() constructs these up front so the primary API is callable with
# ZERO null windows even before configure() succeeds: blank/missing api_key,
# invalid parent Node, or simply forgot-to-configure. Without them the nested
# namespaces (telemetry / experiments / state / feedback_form / sessions /
# discord / heartbeat / …) stay null and the first
#   client.telemetry.track(...)   /   await client.experiments.variant(...)
# throws "Attempt to call function on a null instance", aborting the caller's
# game logic. That breaks the SDK's never-raise contract.
#
# Every method here is a silent no-op that returns the SAME shape the live
# namespace returns on a failed/empty call: reads that yield a value return the
# empty/neutral one (null variant → control, 0, "", {}, []), fire-and-forget
# writes drop, and the request-shaped calls (sessions / discord / feedback
# submit / resolve) return a PlayloopError "failed response" object. A
# successful configure() swaps every one of these out for the live object.
#
# Parity with the live classes is guarded by tests/unit/inert_namespaces_test.gd,
# which reflects over each real class and asserts the matching inert stub
# exposes every public method. Add a public method to a namespace → add it here.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")

# Shared "not configured" failure returned by request-shaped inert calls.
static func failed_response() -> PlayloopError:
    return PlayloopErrorScript.new(
        "Playloop is not configured. Call configure() with a valid api_key before using this API.",
        0,
        null,
    )


# ─────────────────────────── Telemetry ───────────────────────────
class InertTelemetry extends RefCounted:
    func set_event_config_hooks(_hooks: Variant) -> void: pass
    func set_experiment_tags_provider(_provider: Variant) -> void: pass
    func set_auto_instrument_options(_options: Dictionary, _send_in_editor: bool) -> void: pass
    func track(_name: String, _data: Variant = null) -> void: pass
    func pending_count() -> int: return 0
    func snapshot_pending() -> Array: return []
    func clear_buffer() -> void: pass
    func current_session_id() -> String: return ""
    func start_session(_metadata: Dictionary = {}, _device_id: String = "") -> void: pass
    # null == the live "success / nothing to send" return.
    func end_session() -> Variant: return null
    func flush() -> Variant: return null
    func auto_batch() -> void: pass
    func stop_auto_batch() -> void: pass
    func start_auto_instrument() -> void: pass


# ─────────────────────────── Experiments ─────────────────────────
class InertExperiments extends RefCounted:
    # null == the assigned-to-control answer, so unconfigured play never
    # accidentally lands a treatment.
    func variant(_experiment_id: String) -> Variant: return null
    # null == the no-config answer (unknown experiment / no payload), matching
    # the live get_config() contract for a failed/empty resolve.
    func get_config(_experiment_id: String) -> Variant: return null
    func refresh() -> void: pass
    func snapshot() -> Dictionary: return {}


# ───────────────────────────── State ─────────────────────────────
class InertState extends RefCounted:
    func set_state(_partial: Variant) -> void: pass
    func increment_state(_partial: Variant) -> void: pass
    func clear_state() -> void: pass
    func snapshot() -> Dictionary: return {}
    func flush_session_end() -> void: pass
    func field_count() -> int: return 0
    func has_flushed() -> bool: return false


# ─────────────────────────── Heartbeat ───────────────────────────
class InertHeartbeat extends RefCounted:
    # Never starts a timer, so no beats fire while unconfigured.
    func start() -> void: pass
    func stop() -> void: pass
    func emit_once() -> void: pass
    func tick_number() -> int: return 0
    func is_running() -> bool: return false


# ─────────────────────────── Sessions ────────────────────────────
class InertSessions extends RefCounted:
    func ingest_bytes(_bytes: PackedByteArray, _game: String, _options: Dictionary = {}) -> Variant:
        return PlayloopInert.failed_response()
    func ingest_file(_path: String, _game: String, _options: Dictionary = {}) -> Variant:
        return PlayloopInert.failed_response()
    func list(_options: Dictionary = {}) -> Variant:
        return PlayloopInert.failed_response()
    func get_session(_session_id: String) -> Variant:
        return PlayloopInert.failed_response()
    func analyze(_session_id: String) -> Variant:
        return PlayloopInert.failed_response()


# ──────────────────────────── Discord ────────────────────────────
class InertDiscord extends RefCounted:
    func ingest(_options: Dictionary) -> Variant:
        return PlayloopInert.failed_response()


# ──────────────────────────── Playtest ───────────────────────────
class InertPlaytest extends RefCounted:
    func link_tester(_options: Dictionary) -> Variant:
        return PlayloopInert.failed_response()
    func get_current_tester(_options: Dictionary = {}) -> Variant:
        return PlayloopInert.failed_response()
    func unlink_tester(_options: Dictionary = {}) -> Variant:
        return PlayloopInert.failed_response()


# ──────────────────────────── Feedback ───────────────────────────
class InertFeedback extends RefCounted:
    func submit(_options: Dictionary) -> Variant:
        return PlayloopInert.failed_response()


# ────────────────────────── Feedback form ────────────────────────
class InertFeedbackForm extends RefCounted:
    # Matches the live form's failure return so callers can branch the same way.
    func open(_options: Dictionary) -> Dictionary:
        return {"outcome": "failed"}
    func set_event_config(_event_config) -> void: pass


# ────────────────────────── Bug reports ───────────────────────────
class InertBugReports extends RefCounted:
    # Disabled client: fail soft with the live success shape's keys so callers
    # branch on `ok` exactly as they would for a server-side reject. No network
    # call, no error object.
    func submit(_options: Dictionary) -> Variant:
        return {"ok": false, "bug_report_id": "", "routing_status": ""}


# ──────────────────────── Bug report form ─────────────────────────
class InertBugReportForm extends RefCounted:
    # Matches the live form's failure return so callers can branch the same way.
    func open(_options: Dictionary) -> Dictionary:
        return {"outcome": "failed"}
    func set_event_config(_event_config) -> void: pass


# ───────────────────────── Event config ──────────────────────────
class InertEventConfig extends RefCounted:
    func lookup(_event_name: String) -> Variant: return null
    func game_settings() -> Dictionary: return {}
    func loaded() -> bool: return false
    func refresh() -> Variant: return null


# ─────────────────────────── Resolver ────────────────────────────
class InertResolver extends RefCounted:
    func resolve() -> Variant:
        return PlayloopInert.failed_response()
    func resolve_game_id() -> String: return ""
    func resolve_slug() -> String: return ""
    func prefetch() -> void: pass
