class_name Playloop
extends RefCounted

# Official Playloop SDK for Godot.
#
# Usage:
#   var client := Playloop.new(self)
#   client.configure({ "api_key": "pl_ik_..." })
#   var session = await client.sessions.ingest_file("res://session.mp4", "my-game")
#   if session is PlayloopError:
#       push_error(str(session))
#       return
#   print("Got ", session["insights"].size(), " insights")
#
# The `parent` argument is the Node the SDK attaches HTTPRequest + Timer
# children to. Pass `self` from any script attached to a Node, typically
# the script that's calling the SDK.
#
# All network calls are async. `await` the result. Errors are RETURNED as
# PlayloopError instances (not raised), because GDScript has no try/catch.
# Check with `if result is PlayloopError`.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const PlayloopHttpHandlerScript = preload("res://addons/playloop/http/http_handler.gd")
const GodotHttpHandlerScript = preload("res://addons/playloop/http/godot_http_handler.gd")
const PlayloopHttpDispatcherScript = preload("res://addons/playloop/http/http_dispatcher.gd")
const PlayloopRetryPolicyScript = preload("res://addons/playloop/http/retry_policy.gd")

const PlayloopSessionsScript = preload("res://addons/playloop/sessions/sessions_api.gd")
const PlayloopTelemetryScript = preload("res://addons/playloop/telemetry/telemetry_api.gd")
const PlayloopDiscordScript = preload("res://addons/playloop/discord/discord_api.gd")
const PlayloopPlaytestScript = preload("res://addons/playloop/playtest/playtest_api.gd")
const PlayloopFeedbackScript = preload("res://addons/playloop/feedback/feedback_api.gd")
const PlayloopFeedbackFormScript = preload("res://addons/playloop/feedback/feedback_form.gd")
const PlayloopBugReportsScript = preload("res://addons/playloop/bug_reports/bug_report_api.gd")
const PlayloopBugReportFormScript = preload("res://addons/playloop/bug_reports/bug_report_form.gd")
const PlayloopDeviceIdResolverScript = preload("res://addons/playloop/telemetry/device_id_resolver.gd")
const PlayloopStateScript = preload("res://addons/playloop/telemetry/state_api.gd")
const PlayloopHeartbeatScript = preload("res://addons/playloop/telemetry/heartbeat_emitter.gd")
# First-class crash reports. Preloaded so the static helpers
# resolve at parse time without runtime lookups.
const PlayloopCrashHandlerScript = preload("res://addons/playloop/telemetry/crash_handler.gd")
const PlayloopEventConfigStoreScript = preload("res://addons/playloop/telemetry/event_config_store.gd")
const PlayloopExperimentsScript = preload("res://addons/playloop/telemetry/experiments_api.gd")
const PlayloopGameResolverScript = preload("res://addons/playloop/telemetry/game_resolver.gd")
const PlayloopShutdownListenerScript = preload("res://addons/playloop/telemetry/shutdown_listener.gd")
const PlayloopRuntimeEnvScript = preload("res://addons/playloop/telemetry/runtime_env.gd")
# Disabled-mode stand-ins for every nested namespace. Installed at
# Playloop.new() so the primary API is never null before a successful
# configure(). See inert_namespaces.gd.
const PlayloopInertScript = preload("res://addons/playloop/inert_namespaces.gd")

const DEFAULT_BASE_URL := "https://playloop.gg"
# Sentinel default environment. When the consumer leaves environment at this
# value (or empty), the SDK auto-derives "dev"/"production" from the build:
# editor/debug builds resolve to "dev", a release export to "production".
const DEFAULT_ENVIRONMENT := "dev"
const DEFAULT_FLUSH_INTERVAL_MS := 5000
const DEFAULT_MAX_BUFFER := 200
const DEFAULT_TIMEOUT_S := 30.0
const DEFAULT_RETRY_ATTEMPTS := 3
const DEFAULT_RETRY_BASE_MS := 500
const DEFAULT_RETRY_MAX_MS := 5000
const DEFAULT_HEARTBEAT_SEC := 60.0
# Floor on heartbeat cadence. Sub-30s emits a ton of events for
# marginal crash-recovery benefit (a 1s cadence = 3600 events/hr per
# session). `0` is the documented "disabled" sentinel and stays
# allowed; anything in (0, 30) clamps to 30 with a push_warning.
const MIN_HEARTBEAT_SEC := 30.0

# SDK version stamped on every `session_start` event so the dashboard
# can surface "shipped on playloop-godot@X" per session detail page.
# Keep in lockstep with `plugin.cfg`.
const SDK_VERSION := "playloop-godot@0.5.0"

# Editor-side handle to the most recently constructed Playloop
# instance. Used ONLY by the in-editor menu (`Project > Tools >
# Playloop > Send Test Event`) so it can borrow the host app's
# already-configured client while the scene is playing. Consumers
# MUST NOT rely on this from game code. There can be more than one
# Playloop instance over a session and this points at whichever was
# constructed last. The contract is "best-effort editor convenience";
# game code should pass the client around explicitly.
# Left untyped because typed declarations referencing the same
# class_name can fail to resolve until the global class registry is
# populated (see comment on the instance vars below for the same
# reason). Untyped works at every load stage.
static var current = null

var _parent: Node = null
var _configured: bool = false

# Variables left untyped because typed declarations with class_name require
# the global class registry to be populated (only happens after --editor or
# --import). End users opening the SDK in the editor still get autocomplete
# via the class_name on the underlying scripts.
var sessions = null
var telemetry = null
var discord = null
var playtest = null
# Player Feedback: multi-field form submissions. Free for every studio.
# Pair `feedback.submit(...)` (logic) with `feedback_form.open({...})`
# (built-in default UI).
var feedback = null
var feedback_form = null
# Player Bug Reports: player-initiated bug reports. Free for every studio.
# Pair `bug_reports.submit(...)` (logic) with `bug_report_form.open({...})`
# (built-in default UI).
var bug_reports = null
var bug_report_form = null
var state = null
var heartbeat = null
# Per-event config consumer. Resolves the game slug from the ingest key,
# then reads GET /api/v1/games/<slug>/event-config on configure() and
# applies sdk_ignore + link_to_summary to every subsequent
# telemetry.track() call. Inert when the key can't be resolved to a game.
# Use refresh_event_config() for the inspector save-then-pull dev loop.
var event_config = null
# Resolves the game identity (game_id + slug + name) from the ingest key,
# lazily and cached. Telemetry never awaits it; event-config + tester-keys
# do. See telemetry/game_resolver.gd.
var resolver = null
# A/B experiments. `await client.experiments.variant("exp_id")` returns
# the player's server-resolved variant key (or null). Assignments are
# fetched lazily on the first call, cached for the session, and tagged
# onto the session's first telemetry flush. Opt into eager startup fetch
# with configure({ "prefetch_experiments": true }). See experiments_api.gd.
var experiments = null

# Internal Node child that listens for NOTIFICATION_WM_CLOSE_REQUEST so
# we can auto-flush the summary accumulator before Godot tears down the
# window. Cleared by close().
var _shutdown_listener: Node = null

# Fields stashed by configure() for the session_start anchor + later
# diagnostic surfaces.
var _environment: String = ""
var _device_id: String = ""


# `parent` is the Node we attach HTTPRequest + Timer children to. Pass `self`.
func _init(parent: Node) -> void:
    _parent = parent
    # Editor-side bookkeeping (see `static var current` above). Last
    # constructed instance wins; not a real lifecycle handle.
    Playloop.current = self
    # Install disabled-mode namespaces UP FRONT so the primary API
    # (client.telemetry.track(), await client.experiments.variant(), …) is
    # callable with zero null windows before configure() runs, and stays
    # callable if configure() early-returns on a blank key or invalid parent.
    # A successful configure() swaps each one for the live object.
    _install_inert_namespaces()


# Point every nested namespace at its inert stand-in. Called from _init() and
# any time we want the SDK back in the never-configured, never-raise state.
func _install_inert_namespaces() -> void:
    sessions = PlayloopInertScript.InertSessions.new()
    telemetry = PlayloopInertScript.InertTelemetry.new()
    discord = PlayloopInertScript.InertDiscord.new()
    playtest = PlayloopInertScript.InertPlaytest.new()
    feedback = PlayloopInertScript.InertFeedback.new()
    feedback_form = PlayloopInertScript.InertFeedbackForm.new()
    bug_reports = PlayloopInertScript.InertBugReports.new()
    bug_report_form = PlayloopInertScript.InertBugReportForm.new()
    state = PlayloopInertScript.InertState.new()
    heartbeat = PlayloopInertScript.InertHeartbeat.new()
    event_config = PlayloopInertScript.InertEventConfig.new()
    resolver = PlayloopInertScript.InertResolver.new()
    experiments = PlayloopInertScript.InertExperiments.new()


# Required before any API calls. Keys:
#   api_key (required)                       - Playloop API key
#   base_url (optional)                      - default https://playloop.gg
#   environment (optional)                   - default "dev"; stamped onto sessions
#                                              created via this client and sent as
#                                              X-Playloop-Environment on every request
#   device_id (optional)                     - string ≤128; stamped onto the telemetry
#                                              session on FIRST flush. If omitted or
#                                              empty, the SDK resolves a stable per-device
#                                              id via PlayloopDeviceIdResolver (OS hardware
#                                              id, falling back to a persisted GUID under
#                                              `user://playloop_device_id`). Pass an
#                                              explicit non-empty value to override.
#   telemetry_flush_interval_ms (optional)   - default 5000
#   telemetry_max_buffer_size (optional)     - default 200
#   timeout_s (optional)                     - default 30
#   retry_attempts (optional)                - default 3; total attempts including the
#                                              first call (so 2 retries). 1 disables retry.
#   retry_base_ms (optional)                 - default 500; exponential-backoff base.
#   retry_max_ms (optional)                  - default 5000; exponential-backoff cap.
#   prefetch_experiments (optional)          - default false (lazy). When true, the SDK eagerly
#                                              fetches the player's A/B variant assignments on
#                                              configure() instead of on the first variant() call.
#   relay_secret (optional)                  - Discord relay secret, sent as the
#                                              x-playloop-secret header on Discord ingest
#                                              calls. Copy it from Connections > Discord on
#                                              playloop.gg (it's shown once; rotate it there
#                                              any time). Also overridable per call on
#                                              discord.ingest()'s options.
#   http (optional)                          - inject a PlayloopHttpHandler subclass (tests)
func configure(config: Dictionary) -> void:
    var api_key: String = config.get("api_key", "")
    if api_key == "":
        push_error("Playloop.configure(): api_key is required.")
        return
    if _parent == null or not is_instance_valid(_parent):
        push_error("Playloop.configure(): parent node passed to Playloop.new() is invalid.")
        return

    var base_url: String = config.get("base_url", DEFAULT_BASE_URL)
    # Environment auto-derive: when the consumer leaves environment at the
    # default "dev" (or empty), derive it from the build. A development build
    # (editor / debug export) stays "dev", a release export becomes
    # "production". Any explicit non-default slug ("demo", "production", a
    # custom label, …) wins verbatim. The header + session-metadata stamp +
    # diagnostics all read this single resolved value. See
    # telemetry/runtime_env.gd.
    var environment: String = _resolve_environment(config.get("environment", DEFAULT_ENVIRONMENT))
    # device_id: optional override. Empty / missing → resolve a stable default
    # so every consumer gets consistent per-device attribution out of the box.
    # See addons/playloop/telemetry/device_id_resolver.gd for resolution order.
    var device_id_raw: Variant = config.get("device_id", null)
    var device_id: String = ""
    if device_id_raw is String:
        device_id = device_id_raw
    if device_id == "":
        device_id = PlayloopDeviceIdResolverScript.resolve_device_id()
    var timeout_s: float = float(config.get("timeout_s", DEFAULT_TIMEOUT_S))
    var flush_interval_ms: int = int(config.get("telemetry_flush_interval_ms", DEFAULT_FLUSH_INTERVAL_MS))
    var max_buffer_size: int = int(config.get("telemetry_max_buffer_size", DEFAULT_MAX_BUFFER))

    # Retry/backoff policy. Defaults match the canonical cross-SDK contract
    # (Unity / Python / TypeScript). See addons/playloop/http/retry_policy.gd.
    var retry_attempts: int = int(config.get("retry_attempts", DEFAULT_RETRY_ATTEMPTS))
    var retry_base_ms: int = int(config.get("retry_base_ms", DEFAULT_RETRY_BASE_MS))
    var retry_max_ms: int = int(config.get("retry_max_ms", DEFAULT_RETRY_MAX_MS))
    if retry_attempts < 1:
        push_warning("Playloop.configure(): retry_attempts must be >= 1; clamping to 1.")
        retry_attempts = 1
    if retry_base_ms < 0:
        push_warning("Playloop.configure(): retry_base_ms must be >= 0; clamping to 0.")
        retry_base_ms = 0
    if retry_max_ms < retry_base_ms:
        push_warning("Playloop.configure(): retry_max_ms must be >= retry_base_ms; clamping to retry_base_ms.")
        retry_max_ms = retry_base_ms
    var retry_policy = PlayloopRetryPolicyScript.new(retry_attempts, retry_base_ms, retry_max_ms)

    var handler = config.get("http", null)
    if handler == null:
        handler = GodotHttpHandlerScript.new(_parent, timeout_s)

    var dispatcher := PlayloopHttpDispatcherScript.new(handler, base_url, api_key, environment, retry_policy, _parent)
    sessions = PlayloopSessionsScript.new(dispatcher)
    telemetry = PlayloopTelemetryScript.new(dispatcher, _parent, flush_interval_ms, max_buffer_size, device_id)

    # Auto-instrument + suppress-in-editor. Per-event toggles mirror the
    # Unity SDK's AutoInstrumentOptions. `send_in_editor` (default false)
    # gates whether telemetry leaves the process from the editor / a
    # development build. Both are read here and threaded into telemetry
    # before auto_batch() spawns the instrument Node.
    var send_in_editor: bool = bool(config.get("send_in_editor", false))
    telemetry.set_auto_instrument_options({
        "scenes": bool(config.get("auto_instrument_scenes", true)),
        "idle": bool(config.get("auto_instrument_idle", true)),
        "fps": bool(config.get("auto_instrument_fps", true)),
        "memory": bool(config.get("auto_instrument_memory", false)),
        "idle_threshold_sec": float(config.get("auto_instrument_idle_threshold_sec", 0.0)),
        "fps_drop_threshold": float(config.get("auto_instrument_fps_drop_threshold", 0.0)),
    }, send_in_editor)
    # Spawn the auto-instrument Node now, independent of auto_batch(), the
    # same way the focus listener activates on construction. Auto-emitted
    # events buffer through track() and ride the consumer's flush()/auto_batch()
    # cadence. No-op when every arm is disabled.
    telemetry.start_auto_instrument()

    # Discord relay secret, sent as the x-playloop-secret header on Discord
    # ingest calls. Copy it from Connections > Discord on playloop.gg (it's
    # shown once; rotate it there any time).
    var relay_secret_raw: Variant = config.get("relay_secret", null)
    var relay_secret: String = relay_secret_raw if relay_secret_raw is String else ""
    discord = PlayloopDiscordScript.new(dispatcher, relay_secret)

    # Resolves the game identity (game_id + slug + name) from the ingest
    # key, lazily + cached. Telemetry never awaits it; event-config and
    # tester-keys do. A constructor warm-up below overlaps the round-trip
    # with host-app startup. See telemetry/game_resolver.gd.
    resolver = PlayloopGameResolverScript.new(dispatcher)

    # Tester Keys correlation. The ingest key identifies the game, so the
    # playtest API resolves the game_id from the key (via the resolver)
    # rather than a config field.
    playtest = PlayloopPlaytestScript.new(dispatcher, resolver, device_id)
    feedback = PlayloopFeedbackScript.new(dispatcher)
    feedback_form = PlayloopFeedbackFormScript.new(feedback)
    # Player Bug Reports. The API auto-fills session (from telemetry, at submit
    # time) + environment + platform + build version; the drop-in form collects
    # the title / description / severity the player writes.
    bug_reports = PlayloopBugReportsScript.new(dispatcher, telemetry, environment)
    bug_report_form = PlayloopBugReportFormScript.new(bug_reports)
    state = PlayloopStateScript.new(telemetry)

    var heartbeat_sec: float = _resolve_heartbeat_sec(config.get("heartbeat_sec", DEFAULT_HEARTBEAT_SEC))
    heartbeat = PlayloopHeartbeatScript.new(telemetry, state, heartbeat_sec)

    # Per-event config consumer. Resolves the game slug from the ingest
    # key (via the resolver), then fetches the per-event config. Inert when
    # the key can't be resolved to a game. We wire the consumer hooks into
    # telemetry.track() and kick a fire-and-forget prefetch so events fired
    # during host-app startup flow through unchanged until the config lands.
    event_config = PlayloopEventConfigStoreScript.new(dispatcher, resolver)
    # The default feedback + bug-report forms read the server-resolved
    # show_branding flag from the store; wire it now that both exist.
    feedback_form.set_event_config(event_config)
    bug_report_form.set_event_config(event_config)
    telemetry.set_event_config_hooks({
        "lookup": Callable(event_config, "lookup"),
        # Under the new SDK contract the accumulator is `state`. The
        # hook name is named for the v0.2 server contract; we route it
        # into set_state so the link_to_summary flag still works.
        "merge_into_summary": Callable(state, "set_state"),
    })
    # Fire-and-forget. The await is wrapped in a deferred call so
    # configure() stays synchronous. The prefetch progresses on the next
    # idle frame. The store resolves the slug from the key and no-ops if
    # that fails.
    _prefetch_event_config()

    # A/B experiments. Server-resolved variant assignments scoped to the
    # key's game + device_id (the server resolves the game from the key, so
    # no game_id is sent). Lazy by default (first variant() call fetches);
    # eager via prefetch_experiments below. The snapshot rides the first
    # telemetry flush as experimentTags.
    experiments = PlayloopExperimentsScript.new(dispatcher, device_id)
    telemetry.set_experiment_tags_provider(Callable(experiments, "snapshot"))
    var prefetch_experiments: bool = bool(config.get("prefetch_experiments", false))
    if prefetch_experiments:
        # Fire-and-forget eager fetch. ExperimentsAPI swallows errors and
        # falls back to a lazy fetch on the first variant() call if this
        # attempt fails.
        _prefetch_experiments()

    # Auto-install the WM_CLOSE_REQUEST listener so summary.flush()
    # fires before Godot tears down the window. Opt-out via
    # install_shutdown_hooks=false in config. See
    # shutdown_listener.gd for the quit-mode caveat. Projects using
    # the default quit_mode may still need to call client.close()
    # explicitly on their main scene's exit path.
    var install_shutdown_hooks: bool = bool(config.get("install_shutdown_hooks", true))
    if install_shutdown_hooks:
        _shutdown_listener = PlayloopShutdownListenerScript.new(Callable(self, "_on_shutdown_requested"))
        _parent.add_child(_shutdown_listener)

    # Stash for the session_start anchor + diagnostics.
    _environment = environment
    _device_id = device_id

    # Warm up the game-identity resolve so the round-trip overlaps
    # host-app startup. Fire-and-forget; consumers that need it await
    # resolve() directly. No-op effect on telemetry latency.
    _prefetch_resolve()

    # Drain any crashes persisted from the prior launch
    # and replay them as `crash_reported` events. The drain clears
    # the file so re-configure on the same machine is idempotent.
    _drain_pending_crashes()

    # Fire the canonical session_start anchor + start the heartbeat
    # timer. Both fire synchronously here so the row order is always
    # start → beats → end regardless of which lifecycle hook closes
    # the session.
    _emit_session_start()
    heartbeat.start()

    _configured = true


# Manual end-of-session fire. Flushes the state accumulator as a
# `session_summary` event with the current snapshot at top level.
# Idempotent. Repeat calls (manual OR auto-flush from a lifecycle
# hook) are no-ops until state.clear_state() resets the accumulator.
#
# Most games don't need to call this explicitly. The
# WM_CLOSE_REQUEST hook auto-flushes on window close when
# install_shutdown_hooks=true. Call manually for game-defined moments
# like a "Quit to menu" button or the end of a level that
# semantically ends the playtest session.
func end_session() -> void:
    if heartbeat != null:
        heartbeat.stop()
    if state != null:
        state.flush_session_end()


# Resolve the heartbeat cadence with the documented sentinel + floor:
#   - Non-numeric / negative → DEFAULT_HEARTBEAT_SEC (60).
#   - Exactly 0 → 0 (disabled, no heartbeats).
#   - (0, MIN_HEARTBEAT_SEC) → clamped to MIN_HEARTBEAT_SEC + push_warning.
#   - >= MIN_HEARTBEAT_SEC → passes through.
# Resolve the effective environment. When the consumer left it at the default
# "dev" (or empty/whitespace), auto-derive "dev"/"production" from the build.
# Any explicit non-default slug wins verbatim. See runtime_env.gd.
func _resolve_environment(raw) -> String:
    var configured := ""
    if raw is String:
        configured = (raw as String).strip_edges()
    if configured != "" and configured != DEFAULT_ENVIRONMENT:
        return configured
    return PlayloopRuntimeEnvScript.derive_environment()


func _resolve_heartbeat_sec(raw) -> float:
    if not (raw is int or raw is float) or raw < 0:
        return DEFAULT_HEARTBEAT_SEC
    var raw_f: float = float(raw)
    if raw_f == 0.0:
        return 0.0
    if raw_f < MIN_HEARTBEAT_SEC:
        var msg: String = "Playloop.configure(): heartbeat_sec=%s is below the %ss floor; clamping to %ss. Pass 0 to disable heartbeats entirely." % [raw_f, MIN_HEARTBEAT_SEC, MIN_HEARTBEAT_SEC]
        push_warning(msg)
        return MIN_HEARTBEAT_SEC
    return raw_f


func _emit_session_start() -> void:
    if telemetry == null:
        return
    var meta: Dictionary = {
        "sdkVersion": SDK_VERSION,
        "environment": _environment,
        "deviceId": _device_id,
        # Cross-engine fingerprint, stamped on every session-create so the
        # dashboard can attribute + filter by engine. Field names + the
        # "godot" constant match the Unity SDK exactly. `engineVersion` is
        # the Godot version string; `isEditor` flags editor-originated runs.
        "engine": PlayloopRuntimeEnvScript.ENGINE_NAME,
        "engineVersion": PlayloopRuntimeEnvScript.engine_version(),
        "isEditor": PlayloopRuntimeEnvScript.is_editor(),
    }
    # Best-effort platform detection: what we can read for free.
    if OS != null:
        meta["platform"] = OS.get_name()
        meta["osVersion"] = OS.get_distribution_name()
    if Engine != null:
        meta["godotVersion"] = Engine.get_version_info().get("string", "")
    telemetry.track("session_start", meta)


# Called by the internal shutdown listener when the OS asks the window
# to close. Synchronous flush. Appends the session_summary event to the
# telemetry buffer so a subsequent telemetry flush (or a host scene's
# `close()` call) ships it before Godot exits.
func _on_shutdown_requested() -> void:
    if heartbeat != null:
        heartbeat.stop()
    if state != null:
        state.flush_session_end()


# Re-fetch the per-event config from server and apply it to every
# subsequent telemetry.track() call. Designed for the inspector
# save-then-pull dev loop: edit flags in the in-engine inspector,
# click Save, then call this in the host app to see the change live
# without restarting. Production picks up changes on next session
# start automatically (configure() prefetch).
#
# No-op when the ingest key can't be resolved to a game. Returns a
# PlayloopError on fetch failure, null on success.
func refresh_event_config() -> Variant:
    if not _configured:
        return null
    return await event_config.refresh()


# Cross-game player identity.
# Set the player's caller-supplied linked id (typically an email or
# account id). Persists across sessions in
# `user://playloop_identity.cfg`. Pass null to clear. The next
# session-create telemetry POST includes the value so the server-side
# resolver can stitch cross-game identity.
func set_linked_id(linked_id) -> void:
    PlayloopIdentityStore.set_linked_id(linked_id)


# Set the player's tracking-consent preference. Allowed values:
# "anonymous", "studio-wide", "cross-platform", "opt-out". Other
# values are persisted as-is and the server interprets unknown
# values as "anonymous".
func set_consent(level: String) -> void:
    PlayloopIdentityStore.set_consent(level)


# Read the persisted consent level (defaults to "anonymous").
func get_consent() -> String:
    return PlayloopIdentityStore.get_consent()


# Best-effort prefetch fired from configure(). Wrapped in its own
# coroutine so the configure() call returns immediately; errors are
# swallowed because the SDK's default behavior (no filtering) is a
# safe fallback.
func _prefetch_event_config() -> void:
    if event_config == null:
        return
    var _result = await event_config.refresh()
    # Drop any error silently; next track() simply has no config and
    # the event flows through unchanged.


# Best-effort warm-up of the game-identity resolve fired from
# configure(). Wrapped in its own coroutine so configure() returns
# immediately; the resolver swallows errors and caches a null result that
# consumers (event-config, tester-keys) read without retrying.
func _prefetch_resolve() -> void:
    if resolver == null:
        return
    await resolver.prefetch()


# Best-effort eager experiment prefetch fired from configure() when
# prefetch_experiments=true. Wrapped in its own coroutine so configure()
# returns immediately; errors are swallowed inside ExperimentsAPI and the
# first variant() call falls back to a lazy fetch.
func _prefetch_experiments() -> void:
    if experiments == null:
        return
    await experiments.refresh()


# ─────────── Tester Keys: top-level convenience methods ───────────
# Studio integration reads as `playloop.link_tester(...)` instead of
# `playloop.playtest.link_tester(...)`. Both forms work; the nested
# namespace keeps per-feature grouping visible.

func link_tester(options: Dictionary) -> Variant:
    if not _configured:
        push_error("Playloop.link_tester(): call configure() first.")
        return null
    return await playtest.link_tester(options)


func get_current_tester(options: Dictionary = {}) -> Variant:
    if not _configured:
        push_error("Playloop.get_current_tester(): call configure() first.")
        return null
    return await playtest.get_current_tester(options)


func unlink_tester(options: Dictionary = {}) -> Variant:
    if not _configured:
        push_error("Playloop.unlink_tester(): call configure() first.")
        return null
    return await playtest.unlink_tester(options)


# Top-level shortcut for `feedback.submit({...})`. Useful when a
# caller already passes the Playloop instance around and would rather
# not reach through `.feedback`.
func submit_feedback(options: Dictionary) -> Variant:
    if not _configured:
        push_error("Playloop.submit_feedback(): call configure() first.")
        return null
    return await feedback.submit(options)


# Top-level shortcut for `bug_reports.submit({...})`. Useful when a caller
# already passes the Playloop instance around and would rather not reach through
# `.bug_reports`.
func submit_bug_report(options: Dictionary) -> Variant:
    if not _configured:
        push_error("Playloop.submit_bug_report(): call configure() first.")
        return null
    return await bug_reports.submit(options)


# Stop any background timers + release the HTTP handler. Also fires
# one final state.flush_session_end() so the session_summary event lands
# in the telemetry buffer before the host shuts the SDK down.
func close() -> void:
    if heartbeat != null:
        heartbeat.stop()
    if state != null:
        state.flush_session_end()
    if telemetry != null:
        telemetry.stop_auto_batch()
    if _shutdown_listener != null:
        if is_instance_valid(_shutdown_listener):
            _shutdown_listener.queue_free()
        _shutdown_listener = null
    _configured = false
    # Back to the never-configured, never-raise state: the live objects are
    # now stopped, so re-point the namespaces at their inert stand-ins. A
    # post-close client.telemetry.track(...) drops silently instead of
    # buffering into a dead client, and re-configure() rebuilds them.
    _install_inert_namespaces()


func is_configured() -> bool:
    return _configured


# Report a crash from GDScript.
#
# Godot doesn't expose a global uncaught-exception trap to GDScript
# the way other runtimes do, so the dev calls this directly from
# their own try/except / error-handler / `push_error` wrapper. The
# crash is persisted to `user://playloop-pending-crashes.json` and
# flushed on the NEXT session start as a `crash_reported` event.
#
# Honors the per-game `crashes_enabled` / `crash_recent_events_count`
# / `crash_sample_rate` knobs pulled from the event-config endpoint.
# Best-effort. Never raises so a crash report failure doesn't
# amplify the original problem.
func report_crash(stack_trace: String, message: String = "") -> void:
    # No-op until a successful configure(): before that, crash persistence
    # has no game/session context to attach, and the never-raise contract
    # means a pre-configure crash report must fail silent, not persist.
    if not _configured:
        return
    var settings_raw: Dictionary = event_config.game_settings()
    var settings := {
        "enabled": settings_raw.get("crashes_enabled", true),
        "recent_events_count": settings_raw.get("crash_recent_events_count", 5),
        "sample_rate": settings_raw.get("crash_sample_rate", 1.0),
    }
    var recent: Array = []
    if telemetry != null:
        var snap: Array = telemetry.snapshot_pending()
        for ev in snap:
            if ev is Dictionary:
                var item := {"name": ev.get("name", ""), "ts": ev.get("timestamp", 0)}
                if ev.has("data") and ev["data"] != null:
                    item["data"] = ev["data"]
                recent.append(item)
    var session_id: String = ""
    if telemetry != null:
        session_id = telemetry.current_session_id()
    PlayloopCrashHandlerScript.persist_crash(
        settings,
        SDK_VERSION,
        session_id,
        "",  # build version: Godot exposes ProjectSettings.get("application/config/version") if set
        stack_trace,
        message,
        recent,
        int(Time.get_unix_time_from_system() * 1000.0),
    )


# Read every crash the prior launch persisted, replay each as a
# `crash_reported` event, and clear the file. Called once from
# configure() so a fresh session start picks up anything left behind.
func _drain_pending_crashes() -> void:
    var pending: Array = PlayloopCrashHandlerScript.drain_pending()
    if pending.is_empty():
        return
    for payload in pending:
        if not (payload is Dictionary):
            continue
        if telemetry == null:
            break
        telemetry.track("crash_reported", payload)
