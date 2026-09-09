extends "res://tests/support/test_suite.gd"

# PlayloopGameResolver: resolves the game identity from the ingest key
# via GET /api/telemetry/resolve. Mirrors the TS `GameResolver` contract:
# lazy, cached, single-flight, never raises (returns null on failure).

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const ResolverScript = preload("res://addons/playloop/telemetry/game_resolver.gd")
const PlayloopDispatcherScript = preload("res://addons/playloop/http/http_dispatcher.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")
const PlayloopHttpResponseScript = preload("res://addons/playloop/http/http_response.gd")


func _make_dispatcher(handler) -> PlayloopHttpDispatcher:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    return PlayloopDispatcherScript.new(handler, "https://api.test.playloop.gg", "pl_ik_test", "dev", null, node)


func _resolve_responder(body: String, status: int = 200) -> Callable:
    return func(request):
        if String(request.url).find("/api/telemetry/resolve") != -1:
            return PlayloopHttpResponseScript.new(status, body, { "content-type": "application/json" })
        return PlayloopHttpResponseScript.new(200, "{}", { "content-type": "application/json" })


func _resolve_count(handler) -> int:
    var n := 0
    for c in handler.calls:
        if String(c.get("url", "")).find("/api/telemetry/resolve") != -1:
            n += 1
    return n


func test_resolve_returns_game_identity() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _resolve_responder('{"gameId":"game_abc","slug":"my-game","name":"My Game"}')
    var resolver := ResolverScript.new(_make_dispatcher(handler))

    var game = await resolver.resolve()
    assert_not_null(game)
    assert_str_eq(String(game["game_id"]), "game_abc")
    assert_str_eq(String(game["slug"]), "my-game")
    assert_str_eq(String(game["name"]), "My Game")


func test_resolve_hits_the_resolve_endpoint() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _resolve_responder('{"gameId":"g","slug":"s","name":"n"}')
    var resolver := ResolverScript.new(_make_dispatcher(handler))

    await resolver.resolve()
    var found := false
    for c in handler.calls:
        if String(c.get("url", "")).ends_with("/api/telemetry/resolve"):
            assert_str_eq(String(c.get("method", "")), "GET")
            found = true
    assert_true(found, "resolve() should GET /api/telemetry/resolve")


func test_resolve_is_cached_single_request() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _resolve_responder('{"gameId":"g","slug":"s","name":"n"}')
    var resolver := ResolverScript.new(_make_dispatcher(handler))

    await resolver.resolve()
    await resolver.resolve()
    await resolver.resolve_slug()
    assert_eq(_resolve_count(handler), 1, "the result is cached for the client's lifetime")


func test_resolve_failure_caches_null_never_raises() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _resolve_responder('{"error":"boom"}', 500)
    var resolver := ResolverScript.new(_make_dispatcher(handler))

    var game = await resolver.resolve()
    var initial_attempts := _resolve_count(handler)
    assert_true(initial_attempts >= 1, "first resolution attempts the transport")
    assert_null(game, "a failed resolve returns null, never an error")
    assert_str_eq(await resolver.resolve_slug(), "")
    assert_str_eq(await resolver.resolve_game_id(), "")
    # The failure is cached: no retry on subsequent calls.
    assert_eq(_resolve_count(handler), initial_attempts, "a cached failure must not retry")


func test_resolve_empty_body_caches_null() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _resolve_responder("{}")
    var resolver := ResolverScript.new(_make_dispatcher(handler))

    var game = await resolver.resolve()
    assert_null(game, "a well-formed but empty response resolves to null")


func test_resolve_convenience_getters() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _resolve_responder('{"gameId":"game_xyz","slug":"the-slug","name":"The Game"}')
    var resolver := ResolverScript.new(_make_dispatcher(handler))

    assert_str_eq(await resolver.resolve_game_id(), "game_xyz")
    assert_str_eq(await resolver.resolve_slug(), "the-slug")
