class_name PlayloopFeedbackApi
extends RefCounted

# Player Feedback: Godot SDK.
#
# Submit multi-field forms defined in the studio dashboard at
# /games/[slug]/feedback. The SDK is transport-only for the logic surface;
# `addons/playloop/feedback/feedback_form.gd` ships a programmatic Control
# default UI you can drop into any scene without authoring a prefab scene.
#
# Mirrors the TypeScript / Python / Unity contract:
#   - submit(options) -> Variant
#       On success: Dictionary { ok, submissionId, formId, sessionId, responseIds }
#       On failure: PlayloopError instance
#
# Errors of note (check `result.body.get("reason")`):
#   - "unknown_field" (400): one of the responses references a fieldId not on the form
#   - "no_responses" (400): responses array was empty
#   - "form_not_found" / "session_not_found" (404)
#   - "cross_tenant" (403)
#   - "inactive" (410): form exists but is paused
#
# Player Feedback is free for every studio. No plan-based throttling at the
# SDK layer.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")

# Field kinds supported by Player Feedback.
const FIELD_KIND_RATING_1_5 := "rating-1-5"
const FIELD_KIND_SHORT_TEXT := "short-text"
const FIELD_KIND_LONG_TEXT := "long-text"
const FIELD_KIND_YES_NO := "yes-no"

const FIELD_KINDS: Array[String] = [
    FIELD_KIND_RATING_1_5,
    FIELD_KIND_SHORT_TEXT,
    FIELD_KIND_LONG_TEXT,
    FIELD_KIND_YES_NO,
]

# Default field set: matches the dashboard's "New form" starter. Keep
# in sync with the TS DEFAULT_FEEDBACK_FIELDS and Python
# DEFAULT_FEEDBACK_FIELDS so a code-defined form renders the same
# across engines.
static func default_fields() -> Array[Dictionary]:
    return [
        {"id": "q1", "label": "How was your session?", "kind": FIELD_KIND_RATING_1_5, "required": true},
        {"id": "q2", "label": "What worked?", "kind": FIELD_KIND_SHORT_TEXT},
        {"id": "q3", "label": "What didn't?", "kind": FIELD_KIND_LONG_TEXT},
    ]

var _http


func _init(http) -> void:
    _http = http


# Submit a multi-field feedback response. Wraps POST /api/telemetry/feedback.
#
# options:
#   form_id (required):          String, e.g. "ff_xyz_from_dashboard"
#   session_id (required):       String
#   responses (required):        Array[Dictionary] with at least one
#                                entry, each { field_id, value } where
#                                both are non-empty Strings. For ratings,
#                                stringify the numeric value ("5"). For
#                                yes/no, "yes" or "no".
#   asked_at_sec (optional):     Unix seconds when the form was shown.
#   answered_at_sec (optional):  Unix seconds when the player submitted.
#
# Returns Dictionary on success:
#   { ok, submissionId, formId, sessionId, responseIds }.
# Returns PlayloopError on failure.
func submit(options: Dictionary) -> Variant:
    var form_id: String = options.get("form_id", "")
    if form_id == "":
        return PlayloopErrorScript.new("form_id is required.", 0, null)

    var session_id: String = options.get("session_id", "")
    if session_id == "":
        return PlayloopErrorScript.new("session_id is required.", 0, null)

    var responses_raw: Variant = options.get("responses", null)
    if not (responses_raw is Array) or (responses_raw as Array).is_empty():
        return PlayloopErrorScript.new("responses must contain at least one entry.", 0, null)

    # Normalize each entry to the camelCase wire shape, validating
    # field_id + value up front so the caller gets a clean error
    # instead of a server-side 400.
    var wire_responses: Array[Dictionary] = []
    for i in (responses_raw as Array).size():
        var entry: Variant = (responses_raw as Array)[i]
        if not (entry is Dictionary):
            return PlayloopErrorScript.new(
                "responses[%d] must be a Dictionary." % i, 0, null)
        var entry_dict := entry as Dictionary
        var field_id: String = entry_dict.get("field_id", "")
        if field_id == "":
            return PlayloopErrorScript.new(
                "responses[%d].field_id is required." % i, 0, null)
        var value_raw: Variant = entry_dict.get("value", "")
        if not (value_raw is String) or String(value_raw) == "":
            return PlayloopErrorScript.new(
                "responses[%d].value is required (non-empty String)." % i, 0, null)
        wire_responses.append({
            "fieldId": field_id,
            "value": String(value_raw),
        })

    var body: Dictionary = {
        "requestId": options.get("request_id", Crypto.new().generate_random_bytes(16).hex_encode()),
        "formId": form_id,
        "sessionId": session_id,
        "responses": wire_responses,
    }
    # Optional timestamps: included only when the caller passed them
    # so the wire shape matches the other SDKs' "drop null fields"
    # behaviour.
    if options.has("asked_at_sec") and options["asked_at_sec"] != null:
        body["askedAtSec"] = options["asked_at_sec"]
    if options.has("answered_at_sec") and options["answered_at_sec"] != null:
        body["answeredAtSec"] = options["answered_at_sec"]

    return await _http.request_json("POST", "/api/telemetry/feedback", body)
