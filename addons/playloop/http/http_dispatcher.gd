class_name PlayloopHttpDispatcher
extends RefCounted

# Internal JSON wrapper. Mirrors the role of `JsonHttpClient` in the Unity SDK
# and `HttpClient` in the TS/Python ones. Adds Authorization + Accept, JSON-
# encodes bodies, and maps non-2xx responses to PlayloopError.
#
# Wraps every dispatch in the canonical retry/backoff policy
# (PlayloopRetryPolicy): exponential backoff with ±25% jitter, Retry-After
# header awareness, and parity with the Unity / Python / TypeScript SDKs.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const PlayloopHttpRequestScript = preload("res://addons/playloop/http/http_request_spec.gd")
const PlayloopRetryPolicyScript = preload("res://addons/playloop/http/retry_policy.gd")

var _handler
var _base_url: String
var _api_key: String
var _environment: String
var _retry_policy
var _parent: Node = null


func _init(handler, base_url: String, api_key: String, environment: String = "production", retry_policy = null, parent: Node = null) -> void:
    _handler = handler
    _base_url = base_url.rstrip("/")
    _api_key = api_key
    _environment = _normalize_environment(environment)
    _retry_policy = retry_policy if retry_policy != null else PlayloopRetryPolicyScript.new()
    _parent = parent


# Lowercase + trim once at construction. Empty/whitespace falls back to "production".
# Slug shape is validated server-side; the SDK just normalizes for header consistency.
static func _normalize_environment(raw: String) -> String:
    var trimmed := raw.strip_edges().to_lower()
    if trimmed == "":
        return "production"
    return trimmed


# Returns a Variant: either the parsed JSON value, null on 204, or a
# PlayloopError instance (callers MUST check with `is PlayloopError`).
# Errors are returned, not raised. GDScript has no exceptions for user code.
# `extra_headers` merges request-specific headers (e.g. the Discord relay
# secret) on top of the standard auth/environment set.
func request_json(method: String, path: String, body: Variant = null, extra_headers: Dictionary = {}) -> Variant:
    var headers := _auth_headers()
    for key in extra_headers:
        headers[key] = extra_headers[key]
    var spec
    if body == null:
        spec = PlayloopHttpRequestScript.make_simple(method, _join_url(path), headers)
    else:
        var encoded := JSON.stringify(body).to_utf8_buffer()
        spec = PlayloopHttpRequestScript.make_json(method, _join_url(path), headers, encoded)
    return await _send(spec)


func request_multipart(method: String, path: String, fields: Dictionary, files: Array) -> Variant:
    var headers := _auth_headers()
    var spec = PlayloopHttpRequestScript.make_multipart(method, _join_url(path), headers, fields, files)
    return await _send(spec)


func _send(spec) -> Variant:
    var response = await _send_with_retry(spec)
    var request_id: String = response.headers.get("x-playloop-request-id", "")

    if response.status_code == 0:
        return PlayloopErrorScript.new(
            "Network request failed: %s" % response.body,
            0, null, request_id)

    if response.status_code >= 400:
        var parsed_err = _parse_body_safe(response.body)
        var message := _extract_error_message(parsed_err)
        if message == "":
            message = "Playloop API returned %d" % response.status_code
        return PlayloopErrorScript.new(message, response.status_code, parsed_err, request_id)

    if response.status_code == 204 or response.body == "":
        return null

    return _parse_body_safe(response.body)


# Issues a request through `_handler`, retrying on retryable transport or HTTP
# failures up to `_retry_policy.attempts` total calls. Returns the final
# response (success OR last error) so `_send` can map it normally.
func _send_with_retry(spec):
    var attempts: int = _retry_policy.attempts
    if attempts < 1:
        attempts = 1
    var last_response = null
    var attempt: int = 1

    while attempt <= attempts:
        last_response = await _handler.send(spec)

        # Success: short-circuit.
        if last_response.status_code >= 200 and last_response.status_code < 300:
            return last_response

        # Decide retryability.
        var retryable: bool = false
        if last_response.status_code == 0:
            # Transport-level failure. Only retry the configured network result codes.
            # transport_result == -1 means the handler didn't populate it (e.g.
            # the mock handler in tests): treat as retryable so injected
            # transport failures behave like real ones.
            if last_response.transport_result == -1 \
                    or PlayloopRetryPolicyScript.is_retryable_transport(last_response.transport_result):
                retryable = true
        else:
            retryable = PlayloopRetryPolicyScript.is_retryable_status(last_response.status_code)

        # Last attempt or non-retryable → return whatever we have.
        if not retryable or attempt >= attempts:
            return last_response

        # Compute delay using the canonical policy (Retry-After wins when present).
        var retry_after: String = ""
        if last_response.headers != null:
            var ra_value: Variant = last_response.headers.get("retry-after", "")
            if ra_value is String:
                retry_after = ra_value
            elif ra_value != null:
                retry_after = str(ra_value)
        var now_ms: int = int(Time.get_unix_time_from_system() * 1000.0)
        var delay_ms: int = PlayloopRetryPolicyScript.compute_delay_ms(
            attempt,
            retry_after,
            now_ms,
            randf(),
            _retry_policy.base_ms,
            _retry_policy.max_ms,
        )

        await _await_delay(delay_ms)
        attempt += 1

    return last_response


# Sleep for `delay_ms` using a SceneTree timer. Falls back to a no-op when the
# dispatcher wasn't given a parent (unit tests or fully-headless usage that
# can't access the SceneTree). Tests with the mock handler don't need real
# delay because the responder is synchronous.
func _await_delay(delay_ms: int) -> void:
    if delay_ms <= 0:
        return
    if _parent != null and is_instance_valid(_parent) and _parent.is_inside_tree():
        await _parent.get_tree().create_timer(delay_ms / 1000.0).timeout
        return
    var tree := Engine.get_main_loop() as SceneTree
    if tree != null:
        await tree.create_timer(delay_ms / 1000.0).timeout


func _auth_headers() -> Dictionary:
    return {
        "Authorization": "Bearer %s" % _api_key,
        "Accept": "application/json",
        "X-Playloop-Environment": _environment,
        # Tells the platform which SDK card to attribute the session to on
        # /integrations. Without it, /api/telemetry falls back to
        # source='unity-telemetry' for back-compat.
        "X-Playloop-SDK": "godot",
    }


func _join_url(path: String) -> String:
    if path.begins_with("/"):
        return _base_url + path
    return "%s/%s" % [_base_url, path]


static func _parse_body_safe(body: String) -> Variant:
    if body == "":
        return null
    var parsed = JSON.parse_string(body)
    if parsed == null:
        return body  # surface the raw text when it isn't JSON
    return parsed


static func _extract_error_message(body: Variant) -> String:
    if body is Dictionary:
        var err = body.get("error", null)
        if err is String and err != "":
            return err
        var msg = body.get("message", null)
        if msg is String and msg != "":
            return msg
    if body is String and body != "":
        return body
    return ""
