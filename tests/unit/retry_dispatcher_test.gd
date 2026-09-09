extends "res://tests/support/test_suite.gd"

# Integration tests for the retry wrapper inside PlayloopHttpDispatcher.
#
# The mock handler returns a queued sequence of canned responses (one per call)
# so we can assert exactly how many times the dispatcher invokes send() and
# what final result percolates back to the caller.
#
# These tests configure tiny base_ms/max_ms (1 ms) so the SceneTree.create_timer
# inside the dispatcher's await loop completes within a frame; the 7th scenario
# uses Retry-After: 1 and verifies the elapsed time is roughly 1 second.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const HttpResponseScript = preload("res://addons/playloop/http/http_response.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")


func _make_test_node() -> Node:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    return node


# Build a handler that returns canned responses in order, one per send().
# `responses` is an Array of PlayloopHttpResponse instances.
func _queue_handler(responses: Array) -> PlayloopMockHttpHandler:
    var handler := MockHandlerScript.new()
    var idx_ref := { "i": 0 }
    handler.responder = func(_req):
        # configure() fires a GET /api/telemetry/resolve warm-up. Answer it
        # out of band (empty resolve) so it never consumes a queued response
        # meant for the endpoint under test.
        if String(_req.url).find("/api/telemetry/resolve") != -1:
            return HttpResponseScript.new(200, "{}", { "content-type": "application/json" })
        var i: int = idx_ref["i"]
        # Last response repeats forever if the dispatcher overruns the queue:
        # makes failure modes obvious instead of crashing on out-of-bounds.
        if i >= responses.size():
            return responses[responses.size() - 1]
        idx_ref["i"] = i + 1
        return responses[i]
    return handler


# Build a fully-wired client with deterministic, near-zero retry delays so
# tests run fast. Override defaults via `extra_config`.
func _new_client(handler, extra_config: Dictionary = {}) -> Playloop:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    var config := {
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        # Defaults match the canonical retry policy (attempts=3) but with a
        # negligible delay so the test suite doesn't sit on create_timer.
        "retry_attempts": 3,
        "retry_base_ms": 1,
        "retry_max_ms": 2,
    }
    for k in extra_config:
        config[k] = extra_config[k]
    client.configure(config)
    return client


# ─── Scenario 1: 2xx first try → 1 call ─────────────────────────────────

func test_success_first_try_makes_one_call() -> void:
    var handler := _queue_handler([
        HttpResponseScript.new(200, "[]", { "content-type": "application/json" }),
    ])
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_false(result is PlayloopError, "should not be an error")
    assert_eq(handler.feature_calls().size(), 1)


# ─── Scenario 2: 429 then 200 → 2 calls ─────────────────────────────────

func test_429_then_200_makes_two_calls() -> void:
    var handler := _queue_handler([
        HttpResponseScript.new(429, '{"error":"rate limited"}', {}),
        HttpResponseScript.new(200, "[]", { "content-type": "application/json" }),
    ])
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_false(result is PlayloopError, "should ultimately succeed")
    assert_eq(handler.feature_calls().size(), 2)


# ─── Scenario 3: 503 × 2 then 200 → 3 calls ─────────────────────────────

func test_503_twice_then_200_makes_three_calls() -> void:
    var handler := _queue_handler([
        HttpResponseScript.new(503, "", {}),
        HttpResponseScript.new(503, "", {}),
        HttpResponseScript.new(200, "[]", { "content-type": "application/json" }),
    ])
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_false(result is PlayloopError, "should succeed on third try")
    assert_eq(handler.feature_calls().size(), 3)


# ─── Scenario 4: 500 × 3 → 3 calls, returns 500 error ───────────────────

func test_500_thrice_returns_error_after_three_calls() -> void:
    var handler := _queue_handler([
        HttpResponseScript.new(500, '{"error":"boom"}', {}),
        HttpResponseScript.new(500, '{"error":"boom"}', {}),
        HttpResponseScript.new(500, '{"error":"boom"}', {}),
    ])
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_is_error(result)
    assert_error_status(result, 500)
    assert_eq(handler.feature_calls().size(), 3)


# ─── Scenario 5: 400 → 1 call, returns 400 error (no retry) ─────────────

func test_400_returns_error_after_one_call_no_retry() -> void:
    var handler := _queue_handler([
        HttpResponseScript.new(400, '{"error":"bad request"}', {}),
    ])
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_is_error(result)
    assert_error_status(result, 400)
    assert_eq(handler.feature_calls().size(), 1)


# ─── Scenario 6: transport timeout then 200 → 2 calls ───────────────────

func test_transport_timeout_then_200_makes_two_calls() -> void:
    var handler := _queue_handler([
        HttpResponseScript.new(0, "Request timed out", {}, HTTPRequest.RESULT_TIMEOUT),
        HttpResponseScript.new(200, "[]", { "content-type": "application/json" }),
    ])
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_false(result is PlayloopError, "should recover on retry")
    assert_eq(handler.feature_calls().size(), 2)


# ─── Scenario 7: 429 with Retry-After: 1 → ~1s elapsed before retry ─────

func test_429_with_retry_after_one_second_waits_one_second() -> void:
    var handler := _queue_handler([
        HttpResponseScript.new(429, '{"error":"rate limited"}', { "retry-after": "1" }),
        HttpResponseScript.new(200, "[]", { "content-type": "application/json" }),
    ])
    # Don't override retry timings. We want the real Retry-After path. Use
    # default (attempts=3, base=500, max=5000); Retry-After: 1 → 1000 ms wait
    # capped at max_ms*2=10000, so we expect ~1s.
    var client := _new_client(handler, {
        "retry_attempts": 3,
        "retry_base_ms": 500,
        "retry_max_ms": 5000,
    })

    var start_ms: int = Time.get_ticks_msec()
    var result = await client.sessions.list()
    var elapsed_ms: int = Time.get_ticks_msec() - start_ms

    assert_false(result is PlayloopError, "should ultimately succeed")
    assert_eq(handler.feature_calls().size(), 2)
    # Allow generous slack on both ends: SceneTree.create_timer fires on the
    # next frame, plus mock overhead. ~900-1500ms is realistic.
    assert_true(elapsed_ms >= 900, "expected >= 900 ms, got %d" % elapsed_ms)
    assert_true(elapsed_ms < 2000, "expected < 2000 ms, got %d" % elapsed_ms)


# ─── Bonus: retry_attempts = 1 disables retries on a retryable status ──

func test_retry_attempts_one_disables_retries() -> void:
    var handler := _queue_handler([
        HttpResponseScript.new(503, "", {}),
    ])
    var client := _new_client(handler, { "retry_attempts": 1 })
    var result = await client.sessions.list()
    assert_is_error(result)
    assert_error_status(result, 503)
    assert_eq(handler.feature_calls().size(), 1)
