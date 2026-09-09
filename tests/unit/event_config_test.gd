extends "res://tests/support/test_suite.gd"

# EventConfigStore + telemetry integration. Mirrors the TypeScript /
# Python / Unity event-config test fixtures.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")
const PlayloopHttpResponseScript = preload("res://addons/playloop/http/http_response.gd")


# The slug the resolve endpoint returns for resolvable clients. The
# event-config store resolves this from the ingest key, then fetches
# `/api/v1/games/<slug>/event-config`.
const RESOLVED_SLUG := "necromancers-army"


func _new_client(handler) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    var cfg: Dictionary = {
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "install_shutdown_hooks": false,
        # Disable the periodic heartbeat in tests so the timer doesn't
        # fire spurious events while assertions are running. Tests that
        # exercise heartbeat behavior call heartbeat.emit_once() directly.
        "heartbeat_sec": 0.0,
        # Headless test runs are a development build; opt past the
        # suppress-in-editor gate so any telemetry flush still hits the mock.
        "send_in_editor": true,
    }
    client.configure(cfg)
    # Drop the constructor-fired session_start anchor so this suite's
    # existing assertions on pending_count() don't have to account for
    # it. Tests that want to see session_start construct directly.
    client.telemetry.clear_buffer()
    return client


# Serve the resolve endpoint so the event-config store can resolve a slug
# from the ingest key. `slug == ""` simulates a key that doesn't resolve
# to a game (the store then stays inert).
func _resolve_response(slug: String):
    if slug == "":
        return PlayloopHttpResponseScript.new(
            200, '{}', { "content-type": "application/json" })
    var body := JSON.stringify({ "gameId": "game_abc", "slug": slug, "name": "Necromancer's Army" })
    return PlayloopHttpResponseScript.new(200, body, { "content-type": "application/json" })


# Build a responder that resolves the given slug from the ingest key,
# returns `{events: rows}` for the event-config endpoint, and a generic
# telemetry-OK payload for everything else. `resolved_slug == ""` makes
# the resolve return no game so the store stays inert.
func _event_config_responder(rows: Array, resolved_slug: String = RESOLVED_SLUG) -> Callable:
    var fn := func(request):
        var url := String(request.url)
        if url.find("/api/telemetry/resolve") != -1:
            return _resolve_response(resolved_slug)
        if url.find("/event-config") != -1:
            var body := JSON.stringify({ "events": rows })
            return PlayloopHttpResponseScript.new(200, body, { "content-type": "application/json" })
        return PlayloopHttpResponseScript.new(
            200,
            '{"ok":true,"sessionId":"sess_test"}',
            { "content-type": "application/json" },
        )
    return fn


func _wait_for_loaded(client: Playloop, max_frames: int = 50) -> void:
    for i in range(max_frames):
        if client.event_config != null and client.event_config.loaded():
            return
        # Yield a frame so background coroutines run.
        await Engine.get_main_loop().process_frame


func _telemetry_body(handler) -> Dictionary:
    for call in handler.calls:
        if String(call.get("url", "")).ends_with("/api/telemetry"):
            var bytes: PackedByteArray = call["json_body"]
            return JSON.parse_string(bytes.get_string_from_utf8())
    return {}


func test_no_fetch_when_key_does_not_resolve() -> void:
    # The ingest key resolves to no game → the store stays inert and never
    # fetches event-config.
    var handler := MockHandlerScript.new()
    handler.responder = _event_config_responder([], "")
    var client := _new_client(handler)
    # Let the prefetch coroutine + resolve settle.
    for i in range(10):
        await Engine.get_main_loop().process_frame
    var config_calls := 0
    for c in handler.calls:
        if String(c.get("url", "")).find("/event-config") != -1:
            config_calls += 1
    assert_eq(config_calls, 0)


func test_prefetch_on_configure_resolves_slug_from_key() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _event_config_responder([])
    var client := _new_client(handler)
    await _wait_for_loaded(client)
    assert_true(client.event_config.loaded(), "prefetch never settled")

    var config_calls: Array = []
    for c in handler.calls:
        if String(c.get("url", "")).find("/event-config") != -1:
            config_calls.append(c)
    assert_eq(config_calls.size(), 1)
    assert_true(String(config_calls[0]["url"]).ends_with(
        "/api/v1/games/necromancers-army/event-config"))
    assert_str_eq(String(config_calls[0]["method"]), "GET")


func test_url_encodes_resolved_slug() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _event_config_responder([], "game with spaces")
    var client := _new_client(handler)
    await client.refresh_event_config()
    var found := false
    for c in handler.calls:
        if String(c.get("url", "")).find("game%20with%20spaces") != -1:
            found = true
            break
    assert_true(found, "URL should encode spaces in the resolved slug")


func test_sdk_ignore_drops_event_before_buffer() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _event_config_responder([
        { "eventName": "spammy_event", "sdkIgnore": true },
    ])
    var client := _new_client(handler)
    await client.refresh_event_config()

    client.telemetry.track("spammy_event", { "noisy": "data" })
    client.telemetry.track("important_event", { "x": 1 })
    assert_eq(client.telemetry.pending_count(), 1)
    await client.telemetry.flush()

    var body := _telemetry_body(handler)
    assert_true(body.has("events"))
    var names: Array = []
    for ev in body["events"]:
        names.append(ev["name"])
    assert_true("important_event" in names)
    assert_false("spammy_event" in names)


func test_link_to_summary_merges_into_state_and_event_still_ships() -> void:
    # The server-side `link_to_summary` flag (named for v0.2) still
    # means "auto-merge this event's props into the accumulator."
    # Under the new contract that accumulator is `client.state` and
    # flushes as a `session_summary` event.
    var handler := MockHandlerScript.new()
    handler.responder = _event_config_responder([
        { "eventName": "wishlist_clicked", "linkToSummary": true },
    ])
    var client := _new_client(handler)
    await client.refresh_event_config()

    client.telemetry.track("wishlist_clicked", { "source": "main_menu", "count": 1 })
    assert_eq(client.telemetry.pending_count(), 1)

    client.state.set_state({ "final_souls": 268000 })
    client.end_session()
    await client.telemetry.flush()

    var body := _telemetry_body(handler)
    var session_end_event: Variant = null
    for ev in body["events"]:
        if ev["name"] == "session_summary":
            session_end_event = ev
            break
    assert_not_null(session_end_event)
    var data: Dictionary = session_end_event["data"]
    assert_str_eq(String(data["source"]), "main_menu")
    assert_eq(int(data["count"]), 1)
    assert_eq(int(data["final_souls"]), 268000)


func test_unconfigured_events_flow_through_unchanged() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _event_config_responder([
        { "eventName": "specifically_configured", "sdkIgnore": true },
    ])
    var client := _new_client(handler)
    await client.refresh_event_config()

    client.telemetry.track("unrelated_event", { "x": 1 })
    assert_eq(client.telemetry.pending_count(), 1)
    await client.telemetry.flush()

    var body := _telemetry_body(handler)
    var names: Array = []
    for ev in body["events"]:
        names.append(ev["name"])
    assert_true("unrelated_event" in names)


func test_sparse_rows_treated_as_all_false() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = _event_config_responder([
        { "eventName": "partial_row" },
    ])
    var client := _new_client(handler)
    await client.refresh_event_config()

    var entry = client.event_config.lookup("partial_row")
    assert_not_null(entry)
    assert_false(entry["sdk_ignore"])
    assert_false(entry["link_to_summary"])
    assert_false(entry["hide_from_ai"])


func test_game_settings_parses_show_branding() -> void:
    var handler := MockHandlerScript.new()
    handler.responder = func(request):
        if String(request.url).find("/api/telemetry/resolve") != -1:
            return _resolve_response(RESOLVED_SLUG)
        if String(request.url).find("/event-config") != -1:
            var body := JSON.stringify({"events": [], "game": {"showBranding": false}})
            return PlayloopHttpResponseScript.new(200, body, {"content-type": "application/json"})
        return PlayloopHttpResponseScript.new(
            200, '{"ok":true,"sessionId":"sess_test"}', {"content-type": "application/json"})
    var client := _new_client(handler)
    await _wait_for_loaded(client)
    assert_false(client.event_config.game_settings()["show_branding"])


func test_game_settings_defaults_show_branding_true_when_absent() -> void:
    var handler := MockHandlerScript.new()
    # _event_config_responder emits no `game` block, so the store applies
    # its defaults.
    handler.responder = _event_config_responder([])
    var client := _new_client(handler)
    await _wait_for_loaded(client)
    assert_true(client.event_config.game_settings()["show_branding"])


# The v0.2 adoption-telemetry events (`session.summary_flushed` with
# source = "auto"/"manual") were dropped from the new SDK contract:
# `session_summary` is unambiguous so no precedence marker is needed.
# Coverage for the new state accumulator lives in state_test.gd.
