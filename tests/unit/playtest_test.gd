extends "res://tests/support/test_suite.gd"

# Tester Keys correlation SDK methods (Godot).
#
# Verifies playloop.link_tester / get_current_tester / unlink_tester
# against MockHandler.
#
# The game id is resolved from the ingest key (via
# GET /api/telemetry/resolve), not a config field. The responders below
# serve resolve with a fixed gameId so the tester methods can resolve it.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")
const PlayloopHttpResponseScript = preload("res://addons/playloop/http/http_response.gd")

# The gameId the resolve endpoint hands back; tester payloads carry it.
const RESOLVED_GAME_ID := "game_abc"


func _new_client(handler, extra_config: Dictionary = {}) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    var config: Dictionary = {
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "device_id": "dev_abc",
        "install_shutdown_hooks": false,
        "heartbeat_sec": 0.0,
    }
    for key in extra_config:
        config[key] = extra_config[key]
    client.configure(config)
    return client


# Build a responder that serves GET /api/telemetry/resolve with a fixed
# game (so tester-key methods can resolve the gameId from the key) and the
# given `body`/`status` for the claim + tester endpoints. `resolvable=false`
# makes resolve return no game so the methods surface a resolve error.
func _tester_responder(body: String, status: int = 200, resolvable: bool = true) -> Callable:
    return func(request):
        var url := String(request.url)
        if url.find("/api/telemetry/resolve") != -1:
            if not resolvable:
                return PlayloopHttpResponseScript.new(200, '{}', { "content-type": "application/json" })
            var r := JSON.stringify({ "gameId": RESOLVED_GAME_ID, "slug": "g", "name": "Game" })
            return PlayloopHttpResponseScript.new(200, r, { "content-type": "application/json" })
        return PlayloopHttpResponseScript.new(status, body, { "content-type": "application/json" })


# Find the first recorded call whose URL contains `needle`.
func _call_to(handler, needle: String) -> Dictionary:
    for c in handler.calls:
        if String(c.get("url", "")).find(needle) != -1:
            return c
    return {}


func test_link_tester_posts_claim_payload() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder(
        '{"ok":true,"alreadyLinked":false,"handle":"RedFox42","claimedAt":123}'
    )
    var client := _new_client(handler)
    var result = await client.link_tester({ "claim_token": "pl_tt_xxx" })

    assert_false(result is PlayloopError)
    assert_true(result["ok"])
    assert_false(result["alreadyLinked"])
    assert_str_eq(result["handle"], "RedFox42")
    assert_eq(result["claimedAt"], 123)

    var call = _call_to(handler, "/api/telemetry/claim")
    assert_str_eq(call["method"], "POST")
    assert_contains(call["url"], "/api/telemetry/claim")

    var body = JSON.parse_string(call["json_body"].get_string_from_utf8())
    assert_str_eq(body["claimToken"], "pl_tt_xxx")
    assert_str_eq(body["gameId"], RESOLVED_GAME_ID)
    assert_str_eq(body["deviceId"], "dev_abc")


func test_link_tester_requires_claim_token() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder("{}")
    var client := _new_client(handler)
    var result = await client.link_tester({})
    assert_is_error(result)
    assert_contains(result.message, "claim_token")


func test_link_tester_errors_when_key_does_not_resolve() -> void:
    # The ingest key resolves to no game → the method surfaces a clear
    # resolve error rather than calling the claim endpoint.
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder("{}", 200, false)
    var client := _new_client(handler)
    var result = await client.link_tester({ "claim_token": "pl_tt_x" })
    assert_is_error(result)
    assert_contains(result.message, "game_id")


func test_link_tester_already_linked_idempotent() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder(
        '{"ok":true,"alreadyLinked":true,"handle":"h","claimedAt":1}'
    )
    var client := _new_client(handler)
    var result = await client.link_tester({ "claim_token": "pl_tt_x" })
    assert_false(result is PlayloopError)
    assert_true(result["alreadyLinked"])


func test_link_tester_409_returns_playloop_error() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder(
        '{"ok":false,"reason":"already_linked_to_another_device","message":"different device"}',
        409
    )
    var client := _new_client(handler)
    var result = await client.link_tester({ "claim_token": "pl_tt_x" })
    assert_is_error(result)
    assert_error_status(result, 409)
    assert_eq(result.body["reason"], "already_linked_to_another_device")


func test_link_tester_403_wrong_game_returns_playloop_error() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder(
        '{"ok":false,"reason":"wrong_game"}', 403
    )
    var client := _new_client(handler)
    var result = await client.link_tester({ "claim_token": "pl_tt_x" })
    assert_is_error(result)
    assert_error_status(result, 403)
    assert_eq(result.body["reason"], "wrong_game")


func test_get_current_tester_returns_linked_state() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder(
        '{"linked":true,"handle":"RedFox42","claimedAt":999}'
    )
    var client := _new_client(handler)
    var result = await client.get_current_tester()

    assert_false(result is PlayloopError)
    assert_true(result["linked"])
    assert_str_eq(result["handle"], "RedFox42")
    assert_eq(result["claimedAt"], 999)

    var call = _call_to(handler, "/api/telemetry/tester?")
    assert_str_eq(call["method"], "GET")
    assert_contains(call["url"], "/api/telemetry/tester?")
    assert_contains(call["url"], "gameId=%s" % RESOLVED_GAME_ID)
    assert_contains(call["url"], "deviceId=dev_abc")


func test_get_current_tester_returns_unlinked() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder('{"linked":false}')
    var client := _new_client(handler)
    var result = await client.get_current_tester()
    assert_false(result is PlayloopError)
    assert_false(result["linked"])


func test_unlink_tester_sends_delete_with_claim_token() -> void:
    # unlink_tester requires the original claim_token.
    # Body shape: { claimToken, gameId, deviceId }.
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder('{"ok":true,"unlinked":true}')
    var client := _new_client(handler)
    var result = await client.unlink_tester({ "claim_token": "pl_tt_xxx" })

    assert_false(result is PlayloopError)
    assert_true(result["unlinked"])

    var call = _call_to(handler, "/api/telemetry/claim")
    assert_str_eq(call["method"], "DELETE")
    var body = JSON.parse_string(call["json_body"].get_string_from_utf8())
    assert_str_eq(body["claimToken"], "pl_tt_xxx")
    assert_str_eq(body["gameId"], RESOLVED_GAME_ID)
    assert_str_eq(body["deviceId"], "dev_abc")


func test_unlink_tester_returns_false_when_nothing_linked() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder('{"ok":true,"unlinked":false}')
    var client := _new_client(handler)
    var result = await client.unlink_tester({ "claim_token": "pl_tt_x" })
    assert_false(result["unlinked"])


func test_unlink_tester_requires_claim_token() -> void:
    # claim_token is required.
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder('{"ok":true,"unlinked":false}')
    var client := _new_client(handler)
    var result = await client.unlink_tester({})
    assert_true(result is PlayloopError)
    assert_contains(result.message, "claim_token")


func test_playtest_namespace_matches_top_level() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _tester_responder(
        '{"ok":true,"alreadyLinked":false,"handle":"h","claimedAt":1}'
    )
    var client := _new_client(handler)
    var a = await client.link_tester({ "claim_token": "pl_tt_x" })
    var b = await client.playtest.link_tester({ "claim_token": "pl_tt_y" })
    assert_str_eq(a["handle"], b["handle"])
