extends "res://tests/support/test_suite.gd"

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")


func _new_client(handler, extra_config: Dictionary = {}) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    var config := {
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
    }
    for key in extra_config:
        config[key] = extra_config[key]
    client.configure(config)
    return client


func test_ingest_posts_json_with_snake_case_body() -> void:
    var handler := MockHandlerScript.returns_json('{"sessionsCreated":1,"messagesIngested":142}')
    var client := _new_client(handler)
    var result = await client.discord.ingest({
        "channel_id": "channel_123",
        "game": "necromancers-army",
    })
    assert_false(result is PlayloopError)
    assert_eq(result["sessionsCreated"], 1)
    assert_eq(result["messagesIngested"], 142)

    var call = handler.feature_calls()[0]
    assert_str_eq(call["method"], "POST")
    assert_contains(call["url"], "/api/webhooks/discord")

    var body = JSON.parse_string(call["json_body"].get_string_from_utf8())
    assert_str_eq(body["channel_id"], "channel_123")
    assert_str_eq(body["game"], "necromancers-army")
    assert_false(body.has("thread_id"))


func test_ingest_includes_thread_id_when_provided() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    await client.discord.ingest({ "channel_id": "c", "game": "g", "thread_id": "t" })
    var body = JSON.parse_string(handler.feature_calls()[0]["json_body"].get_string_from_utf8())
    assert_str_eq(body["thread_id"], "t")


func test_ingest_requires_channel_id() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var result = await client.discord.ingest({ "game": "g" })
    assert_is_error(result)
    assert_contains(result.message, "channel_id")


func test_ingest_requires_game() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var result = await client.discord.ingest({ "channel_id": "c" })
    assert_is_error(result)
    assert_contains(result.message, "game")


func test_ingest_sends_client_level_relay_secret_header() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler, { "relay_secret": "rs_client" })
    await client.discord.ingest({ "channel_id": "c", "game": "g" })
    var headers = handler.feature_calls()[0]["headers"]
    assert_str_eq(headers.get("x-playloop-secret", ""), "rs_client")


func test_ingest_per_call_relay_secret_overrides_client_level() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler, { "relay_secret": "rs_client" })
    await client.discord.ingest({ "channel_id": "c", "game": "g", "relay_secret": "rs_call" })
    var headers = handler.feature_calls()[0]["headers"]
    assert_str_eq(headers.get("x-playloop-secret", ""), "rs_call")


func test_ingest_omits_relay_secret_header_when_not_configured() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    await client.discord.ingest({ "channel_id": "c", "game": "g" })
    var headers = handler.feature_calls()[0]["headers"]
    assert_false(headers.has("x-playloop-secret"))
