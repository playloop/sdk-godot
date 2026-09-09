extends "res://tests/support/test_suite.gd"

# Tests for the JSON-over-HTTP dispatcher: auth header, base-url join,
# error mapping, 204 handling, transport failure mapping.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")
const HttpResponseScript = preload("res://addons/playloop/http/http_response.gd")


func _make_test_node() -> Node:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    return node


func _new_client(handler) -> Playloop:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        # Retry coverage lives in retry_dispatcher_test.gd. Disable retries here
        # so 5xx / transport-failure tests don't fan out into multiple calls
        # against handlers that always return the same response.
        "retry_attempts": 1,
    })
    return client


func test_sets_bearer_authorization_header() -> void:
    var handler := MockHandlerScript.returns_json("[]")
    var client := _new_client(handler)
    await client.sessions.list()

    assert_eq(handler.feature_calls().size(), 1)
    assert_str_eq(handler.feature_calls()[0]["headers"]["Authorization"], "Bearer pl_ik_test_key")
    assert_str_eq(handler.feature_calls()[0]["headers"]["Accept"], "application/json")
    # Default env stamped on every request. Left unset, it auto-derives from
    # the build. The headless test process is a development build, so "dev".
    assert_str_eq(handler.feature_calls()[0]["headers"]["X-Playloop-Environment"], "dev")
    # SDK identifier so /api/telemetry can attribute sessions to the Godot card.
    assert_str_eq(handler.feature_calls()[0]["headers"]["X-Playloop-SDK"], "godot")


func test_sends_environment_header_when_configured() -> void:
    var handler := MockHandlerScript.returns_json("[]")
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "environment": "play_test",
        "http": handler,
    })
    await client.sessions.list()
    assert_str_eq(handler.feature_calls()[0]["headers"]["X-Playloop-Environment"], "play_test")


func test_lowercases_and_trims_environment_at_construction() -> void:
    var handler := MockHandlerScript.returns_json("[]")
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "environment": "  STAGING  ",
        "http": handler,
    })
    await client.sessions.list()
    assert_str_eq(handler.feature_calls()[0]["headers"]["X-Playloop-Environment"], "staging")


func test_empty_environment_auto_derives_from_build() -> void:
    # Unset / whitespace-only / default "production" environment is no longer
    # a hardcoded value. It auto-derives from the build (development → "dev",
    # release → "production"). The headless test process is a development
    # build, so the derived value is "dev". An explicit non-default slug still
    # wins (see test_sends_environment_header_when_configured).
    var handler := MockHandlerScript.returns_json("[]")
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "environment": "   ",
        "http": handler,
    })
    await client.sessions.list()
    assert_str_eq(handler.feature_calls()[0]["headers"]["X-Playloop-Environment"], "dev")


func test_joins_base_url_with_trailing_slash() -> void:
    var handler := MockHandlerScript.returns_json("[]")
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg/",
        "http": handler,
    })
    await client.sessions.list()
    assert_str_eq(handler.feature_calls()[0]["url"], "https://api.test.playloop.gg/api/sessions")


func test_parses_json_response() -> void:
    var handler := MockHandlerScript.returns_json('[{"id":"ses_1","title":"a"}]')
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_false(result is PlayloopError, "should not be an error")
    assert_eq(result.size(), 1)
    assert_str_eq(result[0]["id"], "ses_1")


func test_returns_null_for_204() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    client.telemetry.track("ping")
    var result = await client.telemetry.flush()
    assert_null(result, "flush() must return null on 204")


func test_returns_playloop_error_on_4xx() -> void:
    var handler := MockHandlerScript.returns_json(
        '{"error":"unauthorized"}',
        401,
        { "x-playloop-request-id": "req_abc" },
    )
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_is_error(result)
    assert_error_status(result, 401)
    assert_str_eq(result.message, "unauthorized")
    assert_str_eq(result.request_id, "req_abc")


func test_falls_back_to_message_field() -> void:
    var handler := MockHandlerScript.returns_json('{"message":"server fell over"}', 500)
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_is_error(result)
    assert_str_eq(result.message, "server fell over")


func test_falls_back_to_default_message_on_empty_error() -> void:
    var handler := MockHandlerScript.returns_json("{}", 502)
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_is_error(result)
    assert_contains(result.message, "502")


func test_carries_non_json_error_body_as_text() -> void:
    var handler := MockHandlerScript.returns_json(
        "Internal Server Error",
        500,
        { "content-type": "text/plain" },
    )
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_is_error(result)
    assert_eq(result.status, 500)
    assert_eq(result.body, "Internal Server Error")


func test_wraps_transport_failure_with_status_zero() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = func(_req): return HttpResponseScript.new(0, "connection refused")
    var client := _new_client(handler)
    var result = await client.sessions.list()
    assert_is_error(result)
    assert_eq(result.status, 0)
    assert_contains(result.message, "Network request failed")
