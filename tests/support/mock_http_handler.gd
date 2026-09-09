class_name PlayloopMockHttpHandler
extends "res://addons/playloop/http/http_handler.gd"

# Records every request and returns a configurable response. Tests inject this
# via Playloop.configure({"http": ...}).

const PlayloopHttpResponseScript = preload("res://addons/playloop/http/http_response.gd")

# Each captured call: { method, url, headers, json_body (PackedByteArray),
#                       form_fields, files }
var calls: Array[Dictionary] = []

# Responder is a Callable taking the inbound PlayloopHttpRequest and returning
# a PlayloopHttpResponse. Default returns 200 "[]".
var responder: Callable = _default_responder


func _default_responder(_req):
    return PlayloopHttpResponseScript.new(200, "[]", { "content-type": "application/json" })


func send(request):
    var snapshot := {
        "method": request.method,
        "url": request.url,
        "headers": request.headers.duplicate(true),
        "json_body": request.json_body.duplicate() if request.has_json_body else PackedByteArray(),
        "has_json_body": request.has_json_body,
        "form_fields": request.form_fields.duplicate(true),
        "files": request.files.duplicate(true),
    }
    calls.append(snapshot)
    return responder.call(request)


# ─────────────────── call filtering helpers ───────────────────
# Since configure() now fires a fire-and-forget GET /api/telemetry/resolve
# warm-up (+ a per-event-config prefetch), tests that assert on "the call"
# should filter by URL rather than index into calls[0]. These helpers
# exclude the resolve + event-config bookkeeping requests.

# Calls whose URL contains `needle`.
func calls_to(needle: String) -> Array:
    var out: Array = []
    for c in calls:
        if String(c.get("url", "")).find(needle) != -1:
            out.append(c)
    return out


# First call whose URL contains `needle`, or an empty Dictionary.
func first_call_to(needle: String) -> Dictionary:
    var matches := calls_to(needle)
    return matches[0] if matches.size() > 0 else {}


# Calls excluding the resolve warm-up + event-config prefetch, i.e. the
# "real" requests a test issued. Use when a test wants "the only call".
func feature_calls() -> Array:
    var out: Array = []
    for c in calls:
        var url := String(c.get("url", ""))
        if url.find("/api/telemetry/resolve") != -1:
            continue
        if url.find("/event-config") != -1:
            continue
        out.append(c)
    return out


# ─────────────────── factory helpers ───────────────────

static func returns_json(body: String, status: int = 200, headers: Dictionary = {}) -> PlayloopMockHttpHandler:
    var handler := PlayloopMockHttpHandler.new()
    var merged := { "content-type": "application/json" }
    for k in headers:
        merged[k] = headers[k]
    handler.responder = func(_req): return PlayloopHttpResponseScript.new(status, body, merged)
    return handler


static func returns_status(status: int, body: String = "") -> PlayloopMockHttpHandler:
    var handler := PlayloopMockHttpHandler.new()
    handler.responder = func(_req): return PlayloopHttpResponseScript.new(status, body, {})
    return handler
