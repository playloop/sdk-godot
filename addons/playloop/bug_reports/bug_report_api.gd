class_name PlayloopBugReportsApi
extends RefCounted

# Player Bug Reports: Godot SDK.
#
# A player hits a bug mid-playtest and reports it from inside your game at a
# moment YOU choose (pause menu, a "Report a bug" button, right after a weird
# moment). Your game code captures a title + description and calls
# `bug_reports.submit(...)`. The API is transport-only; the drop-in default UI
# lives in `addons/playloop/bug_reports/bug_report_form.gd`.
#
# Each report is stored in Playloop, shows up on the game's dashboard, and
# routes to your studio's connected issue tracker automatically. The player
# writes the report; the SDK carries it and stamps on what it already knows
# about the launch (session, environment, platform, build version) so you don't
# have to thread that context through your UI.
#
# Mirrors the TypeScript / Python / Unity contract. Because GDScript has no
# exceptions, submit() RETURNS an outcome Dictionary rather than raising:
#   - submit(options) -> Variant (Dictionary)
#       On success: { ok = true, bug_report_id, routing_status, idempotent }
#       On failure: { ok = false, error = PlayloopError }
#       Disabled client (never configured): { ok = false, bug_report_id = "",
#           routing_status = "" } (handled by the inert namespace stand-in;
#           no network call, no error).
#
# Player Bug Reports is free for every studio. No plan-based throttling at the
# SDK layer.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")

# Severity levels the player can flag. Defaults to "medium" when the caller
# leaves it unset, matching the server default.
const SEVERITY_LOW := "low"
const SEVERITY_MEDIUM := "medium"
const SEVERITY_HIGH := "high"
const SEVERITY_CRITICAL := "critical"

const SEVERITIES: Array[String] = [
    SEVERITY_LOW,
    SEVERITY_MEDIUM,
    SEVERITY_HIGH,
    SEVERITY_CRITICAL,
]

# Max lengths mirror the server's validation so a bad call fails fast,
# client-side, instead of eating a round-trip for a 400.
const MAX_TITLE_LEN := 200
const MAX_DESCRIPTION_LEN := 8000

var _http
# Telemetry surface, read for current_session_id() at SUBMIT time (same timing
# rule as Player Feedback). Null in logic-only / test setups that construct the
# API directly, which then just omit the session id.
var _telemetry = null
# The client's resolved environment slug, auto-filled into context. Empty when
# constructed without one.
var _environment: String = ""


func _init(http, telemetry = null, environment: String = "") -> void:
    _http = http
    _telemetry = telemetry
    _environment = environment


# Submit a player-initiated bug report. Wraps
# POST /api/telemetry/bug-report.
#
# options:
#   title (required):          String, 1..200 chars. Short summary.
#   description (required):    String, 1..8000 chars. What happened / repro.
#   severity (optional):       "low" | "medium" | "high" | "critical".
#                              Defaults to "medium".
#   session_id (optional):     String. When omitted, resolved from
#                              telemetry.current_session_id() at submit time
#                              (empty until the first flush mints it; a report
#                              filed before then is submitted with no session id
#                              and still lands). Pass a value to override.
#   player_id (optional):      String. Your own account id, if you correlate
#                              reports to your accounts.
#   idempotency_key (optional):String. Auto-generated as a UUID per submit call
#                              and baked into the body so a network retry can't
#                              create a duplicate report; a repeated key returns
#                              the original report with idempotent = true. Pass
#                              your own to control the dedupe window.
#   context (optional):        Dictionary. environment + platform + build_version
#                              are auto-filled from what the SDK already knows;
#                              any field you pass wins. Keys:
#                                build_version (String ≤120)
#                                environment   (String ≤60)
#                                platform      (String ≤120)
#                                device        (Dictionary of String -> String|
#                                               number|bool)
#
# Returns a Dictionary (see top-of-file shapes).
func submit(options: Dictionary) -> Variant:
    var title: String = options.get("title", "")
    if title == "":
        return _fail("title is required.")
    if title.length() > MAX_TITLE_LEN:
        return _fail("title must be at most %d characters." % MAX_TITLE_LEN)

    var description: String = options.get("description", "")
    if description == "":
        return _fail("description is required.")
    if description.length() > MAX_DESCRIPTION_LEN:
        return _fail("description must be at most %d characters." % MAX_DESCRIPTION_LEN)

    var severity: String = String(options.get("severity", SEVERITY_MEDIUM))
    if severity == "":
        severity = SEVERITY_MEDIUM
    if not SEVERITIES.has(severity):
        return _fail("severity must be one of %s." % ", ".join(SEVERITIES))

    # Auto-generate the idempotency key once and bake it into the body so the
    # shared retry layer redelivers the SAME key: a network retry can't create a
    # duplicate report. Caller override wins.
    var idempotency_key: String = String(options.get("idempotency_key", ""))
    if idempotency_key == "":
        idempotency_key = _generate_idempotency_key()

    var body: Dictionary = {
        "title": title,
        "description": description,
        "severity": severity,
        "idempotencyKey": idempotency_key,
    }

    # Resolve the session id at submit time from telemetry unless the caller
    # pinned one. Same timing rule as Player Feedback; omit when unresolved.
    var session_id: String = _resolve_session_id(options)
    if session_id != "":
        body["sessionId"] = session_id

    var player_id: String = String(options.get("player_id", ""))
    if player_id != "":
        body["playerId"] = player_id

    var context: Variant = _resolve_context(options.get("context", null))
    if context != null:
        body["context"] = context

    var result = await _http.request_json("POST", "/api/telemetry/bug-report", body)
    return _map_response(result)


# Merge the auto-filled context (environment + platform + build_version, from
# what the SDK already knows) with the caller's context. Caller-supplied fields
# win. Returns null when there is nothing to send so the body stays minimal.
func _resolve_context(caller: Variant) -> Variant:
    var merged: Dictionary = {}
    if _environment != "":
        merged["environment"] = _environment
    var platform := _detect_platform()
    if platform != "":
        merged["platform"] = platform
    var build_version := _detect_build_version()
    if build_version != "":
        merged["buildVersion"] = build_version

    if caller is Dictionary:
        var c := caller as Dictionary
        # Accept snake_case (Godot convention) with a camelCase fallback so a
        # caller mirroring the wire shape still lands, matching how the feedback
        # form reads help_text / helpText.
        if c.has("build_version") or c.has("buildVersion"):
            merged["buildVersion"] = String(c.get("build_version", c.get("buildVersion", "")))
        if c.has("environment"):
            merged["environment"] = String(c["environment"])
        if c.has("platform"):
            merged["platform"] = String(c["platform"])
        if c.has("device") and c["device"] is Dictionary:
            merged["device"] = (c["device"] as Dictionary).duplicate(true)

    return merged if not merged.is_empty() else null


# Resolve the session id: an explicit non-empty caller value wins, else the
# telemetry surface's current session (empty until the first flush).
func _resolve_session_id(options: Dictionary) -> String:
    var explicit: String = String(options.get("session_id", ""))
    if explicit != "":
        return explicit
    if _telemetry != null and _telemetry.has_method("current_session_id"):
        return String(_telemetry.current_session_id())
    return ""


# Best-effort platform label, read from the same surface the session_start
# anchor uses (OS.get_name()). Empty when unavailable rather than guessing.
static func _detect_platform() -> String:
    if OS != null:
        return String(OS.get_name())
    return ""


# Best-effort build version, read from the project's configured version
# (Project Settings > Application > Config > Version). the same source the
# crash handler notes for build attribution. Empty when unset.
static func _detect_build_version() -> String:
    if ProjectSettings != null:
        return String(ProjectSettings.get_setting("application/config/version", ""))
    return ""


# Generate an RFC-4122 v4 UUID for the per-submit idempotency key. Non-secret:
# it only needs to be unique per submit call. Built from Crypto random bytes the
# same way telemetry mints its per-event ids.
static func _generate_idempotency_key() -> String:
    var crypto := Crypto.new()
    var bytes: PackedByteArray = crypto.generate_random_bytes(16)
    # Version (4) + variant (10xx) bits per RFC 4122 §4.4.
    bytes[6] = (bytes[6] & 0x0f) | 0x40
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    var hex := bytes.hex_encode()
    return "%s-%s-%s-%s-%s" % [
        hex.substr(0, 8),
        hex.substr(8, 4),
        hex.substr(12, 4),
        hex.substr(16, 4),
        hex.substr(20, 12),
    ]


# Map the dispatcher result to the outcome Dictionary. A PlayloopError (non-2xx
# or transport failure) becomes { ok = false, error }; an unexpected 2xx shape
# is treated as a failure too so a caller never reads a blank success.
func _map_response(result: Variant) -> Dictionary:
    if result is PlayloopErrorScript:
        return {"ok": false, "error": result}
    if not (result is Dictionary):
        return {"ok": false, "error": PlayloopErrorScript.new(
            "bug_reports.submit returned an unexpected shape.", 0, result)}
    var dict := result as Dictionary
    var bug_report_id: Variant = dict.get("bugReportId", null)
    var routing_status: Variant = dict.get("routingStatus", null)
    if dict.get("ok", false) != true or not (bug_report_id is String) or not (routing_status is String):
        return {"ok": false, "error": PlayloopErrorScript.new(
            "bug_reports.submit returned an unexpected shape.", 0, result)}
    return {
        "ok": true,
        "bug_report_id": bug_report_id,
        "routing_status": routing_status,
        "idempotent": dict.get("idempotent", false) == true,
    }


func _fail(message: String) -> Dictionary:
    return {"ok": false, "error": PlayloopErrorScript.new(message, 0, null)}
