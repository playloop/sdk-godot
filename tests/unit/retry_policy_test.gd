extends "res://tests/support/test_suite.gd"

# Pure-function tests on PlayloopRetryPolicy.compute_delay_ms. No HTTPRequest,
# no SceneTree. Every input is provided explicitly so the function is
# deterministic and the test runs in microseconds.

const PlayloopRetryPolicyScript = preload("res://addons/playloop/http/retry_policy.gd")

const _BASE_MS := 500
const _MAX_MS := 5000


# ─── is_retryable_status ────────────────────────────────────────────────

func test_is_retryable_status_429() -> void:
    assert_true(PlayloopRetryPolicyScript.is_retryable_status(429))


func test_is_retryable_status_500_502_503_504() -> void:
    assert_true(PlayloopRetryPolicyScript.is_retryable_status(500))
    assert_true(PlayloopRetryPolicyScript.is_retryable_status(502))
    assert_true(PlayloopRetryPolicyScript.is_retryable_status(503))
    assert_true(PlayloopRetryPolicyScript.is_retryable_status(504))


func test_is_retryable_status_does_not_match_4xx_except_429() -> void:
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(400))
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(401))
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(403))
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(404))
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(409))
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(418))


func test_is_retryable_status_does_not_match_501_or_505() -> void:
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(501))
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(505))


func test_is_retryable_status_does_not_match_2xx_3xx() -> void:
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(200))
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(204))
    assert_false(PlayloopRetryPolicyScript.is_retryable_status(301))


# ─── is_retryable_transport ─────────────────────────────────────────────

func test_is_retryable_transport_matches_network_failures() -> void:
    assert_true(PlayloopRetryPolicyScript.is_retryable_transport(HTTPRequest.RESULT_CANT_CONNECT))
    assert_true(PlayloopRetryPolicyScript.is_retryable_transport(HTTPRequest.RESULT_CANT_RESOLVE))
    assert_true(PlayloopRetryPolicyScript.is_retryable_transport(HTTPRequest.RESULT_CONNECTION_ERROR))
    assert_true(PlayloopRetryPolicyScript.is_retryable_transport(HTTPRequest.RESULT_TIMEOUT))
    assert_true(PlayloopRetryPolicyScript.is_retryable_transport(HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR))


func test_is_retryable_transport_rejects_other_failures() -> void:
    assert_false(PlayloopRetryPolicyScript.is_retryable_transport(HTTPRequest.RESULT_SUCCESS))
    assert_false(PlayloopRetryPolicyScript.is_retryable_transport(HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED))
    assert_false(PlayloopRetryPolicyScript.is_retryable_transport(HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED))


# ─── compute_delay_ms: Retry-After integer seconds ───────────────────────

func test_retry_after_integer_seconds_to_ms() -> void:
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, "3", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 3000)  # 3 seconds → 3000 ms; exponential ignored


func test_retry_after_zero_is_zero_ms() -> void:
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, "0", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 0)


func test_retry_after_caps_at_max_ms_times_two() -> void:
    # 99 seconds = 99000 ms; cap is max_ms * 2 = 10000 ms.
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, "99", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 10000)


# ─── compute_delay_ms: Retry-After HTTP-date ─────────────────────────────

func test_retry_after_http_date_to_ms() -> void:
    # 2030-01-01T00:00:00Z is well in the future; verify the delta against now_ms.
    # Time.get_unix_time_from_datetime_string accepts ISO-8601 (RFC3339);
    # HTTPRequest preserves the raw Retry-After header so HTTP-date variants
    # (RFC1123) are handled identically by the parser.
    var future_date := "2030-01-01T00:00:10"
    var future_unix := int(Time.get_unix_time_from_datetime_string(future_date) * 1000.0)
    var now_ms: int = future_unix - 4000  # pretend "now" is 4s before that timestamp
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, future_date, now_ms, 0.5, _BASE_MS, _MAX_MS,
    )
    # Expect roughly 4000 ms (capped at max_ms*2 = 10000, well under cap).
    assert_eq(delay, 4000)


func test_retry_after_http_date_in_the_past_is_zero() -> void:
    var past_date := "2000-01-01T00:00:00"
    var past_unix := int(Time.get_unix_time_from_datetime_string(past_date) * 1000.0)
    var now_ms: int = past_unix + 10000  # 10s after the header date
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, past_date, now_ms, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 0)


func test_retry_after_http_date_caps_at_max_ms_times_two() -> void:
    var far_future := "2099-01-01T00:00:00"
    var future_unix := int(Time.get_unix_time_from_datetime_string(far_future) * 1000.0)
    var now_ms: int = future_unix - 99_000_000  # huge gap
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, far_future, now_ms, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 10000)  # cap = max_ms * 2


# ─── compute_delay_ms: invalid Retry-After falls through ────────────────

func test_invalid_retry_after_falls_back_to_exponential() -> void:
    # random_unit = 0.5 makes jitter factor exactly 1.0 → no jitter applied;
    # raw exponential value is returned.
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, "not-a-date", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    # attempt 1 → base * 2^0 = 500 ms.
    assert_eq(delay, 500)


func test_empty_retry_after_falls_through_to_exponential() -> void:
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, "", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 500)


# ─── compute_delay_ms: exponential at attempt 1, 2, 3 ───────────────────
# random_unit = 0.5 → jitter factor = 0.75 + 0.5*0.5 = 1.0 (no jitter).

func test_exponential_attempt_1() -> void:
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, "", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 500)  # 500 * 2^0


func test_exponential_attempt_2() -> void:
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        2, "", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 1000)  # 500 * 2^1


func test_exponential_attempt_3() -> void:
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        3, "", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 2000)  # 500 * 2^2


# ─── compute_delay_ms: jitter applies ±25% ───────────────────────────────

func test_jitter_minimum_at_random_unit_zero() -> void:
    # 0.75 + 0*0.5 = 0.75 → 75% of the raw value.
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, "", 0, 0.0, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 375)  # 500 * 0.75


func test_jitter_maximum_at_random_unit_one() -> void:
    # 0.75 + 1*0.5 = 1.25 → 125% of the raw value.
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        1, "", 0, 1.0, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 625)  # 500 * 1.25


# ─── compute_delay_ms: max_ms cap applies before jitter ─────────────────

func test_max_ms_cap_applies() -> void:
    # attempt 10 → 500 * 2^9 = 256000 ms raw → capped at 5000 → jitter factor 1.0 → 5000.
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        10, "", 0, 0.5, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 5000)


func test_max_ms_cap_with_minimum_jitter() -> void:
    # Capped at 5000, jitter floor 0.75 → 3750.
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        10, "", 0, 0.0, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 3750)


func test_max_ms_cap_with_maximum_jitter() -> void:
    # Capped at 5000, jitter ceiling 1.25 → 6250.
    var delay := PlayloopRetryPolicyScript.compute_delay_ms(
        10, "", 0, 1.0, _BASE_MS, _MAX_MS,
    )
    assert_eq(delay, 6250)
