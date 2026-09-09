class_name PlayloopRetryPolicy
extends RefCounted

# Canonical retry/backoff policy for the Playloop Godot SDK.
#
# Matches the policy shipped in the Unity, Python, and TypeScript SDKs verbatim.
# When you change defaults or trigger sets here, change them there too.
#
# Retry triggers:
#   • HTTP 429
#   • HTTP 500, 502, 503, 504
#   • Network errors: HTTPRequest.RESULT_CANT_CONNECT, RESULT_CANT_RESOLVE,
#     RESULT_CONNECTION_ERROR, RESULT_TIMEOUT, RESULT_TLS_HANDSHAKE_ERROR
#
# Never retry:
#   • HTTP 4xx EXCEPT 429
#   • HTTP 501, 505
#   • Client-side validation errors

@export var attempts: int = 3
@export var base_ms: int = 500
@export var max_ms: int = 5000


func _init(p_attempts: int = 3, p_base_ms: int = 500, p_max_ms: int = 5000) -> void:
    attempts = p_attempts
    base_ms = p_base_ms
    max_ms = p_max_ms


# ─── retryability ────────────────────────────────────────────────────────

static func is_retryable_status(status: int) -> bool:
    if status == 429:
        return true
    if status == 500 or status == 502 or status == 503 or status == 504:
        return true
    return false


# HTTPRequest result codes that warrant a retry (network-layer transients).
const RETRYABLE_RESULTS := [
    HTTPRequest.RESULT_CANT_CONNECT,
    HTTPRequest.RESULT_CANT_RESOLVE,
    HTTPRequest.RESULT_CONNECTION_ERROR,
    HTTPRequest.RESULT_TIMEOUT,
    HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR,
]


static func is_retryable_transport(result_code: int) -> bool:
    return RETRYABLE_RESULTS.has(result_code)


# ─── delay computation ──────────────────────────────────────────────────
#
# Pure function: no Godot-runtime calls except Time.get_unix_time_from_datetime_string
# for HTTP-date parsing. Deterministic when `random_unit` is fixed. Used by both
# the live dispatcher (with randf()) and unit tests (with explicit values).
#
# `attempt` is 1-based: the 1st retry passes attempt=1, the 2nd retry passes 2, etc.
# `retry_after_header` may be empty/blank; on empty or parse failure we fall through
# to the exponential formula.
# `now_ms` is the current Unix time in ms; only used for HTTP-date math.
# `random_unit` must be in [0.0, 1.0]; clamped if not.
static func compute_delay_ms(
    attempt: int,
    retry_after_header: String,
    now_ms: int,
    random_unit: float,
    base_ms: int,
    max_ms: int,
) -> int:
    var cap_max: int = max_ms * 2

    # 1) Retry-After header wins when present + parseable.
    var trimmed: String = retry_after_header.strip_edges()
    if trimmed != "":
        # Try integer seconds first.
        if trimmed.is_valid_int():
            var seconds: int = int(trimmed)
            if seconds >= 0:
                var ms: int = seconds * 1000
                if ms > cap_max:
                    ms = cap_max
                return ms

        # Fall through to HTTP-date format.
        var unix_seconds: float = Time.get_unix_time_from_datetime_string(trimmed)
        if unix_seconds > 0.0:
            var target_ms: int = int(unix_seconds * 1000.0)
            var diff_ms: int = target_ms - now_ms
            if diff_ms < 0:
                diff_ms = 0
            if diff_ms > cap_max:
                diff_ms = cap_max
            return diff_ms

        # Else: unparseable header, fall through to exponential.

    # 2) Exponential backoff with ±25% jitter.
    var exp_power: int = attempt - 1
    if exp_power < 0:
        exp_power = 0
    var raw_f: float = float(base_ms) * pow(2.0, float(exp_power))
    var capped: float = min(float(max_ms), raw_f)
    var unit: float = clamp(random_unit, 0.0, 1.0)
    var jittered: float = capped * (0.75 + unit * 0.5)
    return int(round(jittered))
