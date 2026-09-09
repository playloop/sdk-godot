extends "res://tests/support/test_suite.gd"

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")
const HttpResponseScript = preload("res://addons/playloop/http/http_response.gd")


func _new_client(handler, flush_interval_ms: int = 5000, max_buffer_size: int = 200) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "telemetry_flush_interval_ms": flush_interval_ms,
        "telemetry_max_buffer_size": max_buffer_size,
        # Disable the periodic heartbeat in tests so the timer doesn't
        # fire spurious events while assertions are running. Tests
        # that exercise heartbeats call heartbeat.emit_once() directly.
        "heartbeat_sec": 0.0,
        "install_shutdown_hooks": false,
        # Tests run headless under the editor feature (a development build),
        # so the suppress-in-editor gate would otherwise swallow every flush.
        # Opt in so assertions on the network surface still fire.
        "send_in_editor": true,
    })
    # Drop the constructor-fired session_start anchor so existing
    # tests that assert on pending_count() don't have to account for
    # it. Tests that want to see session_start construct directly.
    client.telemetry.clear_buffer()
    return client


func test_track_buffers_synchronously() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    client.telemetry.track("death", { "room": "tutorial_02" })
    client.telemetry.track("quit")
    assert_eq(client.telemetry.pending_count(), 2)
    assert_eq(handler.feature_calls().size(), 0, "track() must not hit the network")


func test_track_with_empty_name_is_noop() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    client.telemetry.track("")
    assert_eq(client.telemetry.pending_count(), 0)


func test_flush_on_empty_buffer_is_noop() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    var result = await client.telemetry.flush()
    assert_null(result)
    assert_eq(handler.feature_calls().size(), 0)


func test_flush_posts_buffered_events_and_clears() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    client.telemetry.track("a", { "x": 1 })
    client.telemetry.track("b")
    var result = await client.telemetry.flush()
    assert_null(result)
    assert_eq(client.telemetry.pending_count(), 0)
    assert_eq(handler.feature_calls().size(), 1)
    assert_str_eq(handler.feature_calls()[0]["method"], "POST")
    assert_contains(handler.feature_calls()[0]["url"], "/api/telemetry")

    var body_bytes: PackedByteArray = handler.feature_calls()[0]["json_body"]
    var body = JSON.parse_string(body_bytes.get_string_from_utf8())
    assert_eq(body["events"].size(), 2)
    assert_str_eq(body["events"][0]["name"], "a")
    assert_eq(body["events"][0]["data"]["x"], 1)
    assert_str_eq(body["events"][1]["name"], "b")
    assert_false(body["events"][1].has("data"), "null data should be omitted")
    assert_true(body["events"][0].has("id"), "events must carry an id for server-side dedup")
    assert_true(body["events"][1].has("id"), "events must carry an id for server-side dedup")


func test_flush_requeues_events_on_failure() -> void:
    var handler := MockHandlerScript.returns_json('{"error":"fail"}', 500)
    var client := _new_client(handler)
    client.telemetry.track("a")
    client.telemetry.track("b")
    var result = await client.telemetry.flush()
    assert_is_error(result)
    assert_eq(client.telemetry.pending_count(), 2)


func test_buffer_evicts_oldest_at_cap() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler, 5000, 3)
    client.telemetry.track("a")
    client.telemetry.track("b")
    client.telemetry.track("c")
    client.telemetry.track("d")
    assert_eq(client.telemetry.pending_count(), 3)


func test_auto_batch_flushes_on_interval() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler, 30)  # 30ms interval
    client.telemetry.track("a")
    client.telemetry.auto_batch()

    # Wait up to ~1s for the timer to fire.
    var tree := Engine.get_main_loop() as SceneTree
    var max_wait_ms := 1000
    var elapsed := 0
    while client.telemetry.pending_count() > 0 and elapsed < max_wait_ms:
        await tree.create_timer(0.02).timeout
        elapsed += 20

    assert_eq(client.telemetry.pending_count(), 0)
    assert_true(handler.feature_calls().size() >= 1, "auto_batch must have fired at least once")
    client.telemetry.stop_auto_batch()


func test_auto_batch_is_idempotent() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler, 5000)
    client.telemetry.auto_batch()
    client.telemetry.auto_batch()  # second call must not stack
    client.telemetry.stop_auto_batch()


func test_stop_auto_batch_before_start_is_noop() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    client.telemetry.stop_auto_batch()  # must not crash


# ─────────────────── per-launch session cache ───────────────────

func _telemetry_body(handler, index: int) -> Dictionary:
    var body_bytes: PackedByteArray = handler.feature_calls()[index]["json_body"]
    return JSON.parse_string(body_bytes.get_string_from_utf8())


func test_first_flush_sends_no_session_id_then_caches_it() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true,"sessionId":"ses_abc123","appended":1,"eventsIngested":1,"analyzeKicked":false}', 200)
    var client := _new_client(handler)
    assert_str_eq(client.telemetry.current_session_id(), "", "no session id cached before first flush")
    client.telemetry.track("a")
    var result = await client.telemetry.flush()
    assert_null(result)

    var body := _telemetry_body(handler, 0)
    assert_false(body.has("sessionId"), "first flush must omit sessionId so the server mints one")
    assert_str_eq(client.telemetry.current_session_id(), "ses_abc123", "minted session id must be cached")


func test_second_flush_sends_cached_session_id() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true,"sessionId":"ses_xyz","appended":1,"eventsIngested":1,"analyzeKicked":false}', 200)
    var client := _new_client(handler)
    client.telemetry.track("a")
    await client.telemetry.flush()
    client.telemetry.track("b")
    await client.telemetry.flush()

    assert_eq(handler.feature_calls().size(), 2)
    var second := _telemetry_body(handler, 1)
    assert_true(second.has("sessionId"), "second flush must include cached sessionId")
    assert_str_eq(second["sessionId"], "ses_xyz")


func test_start_session_stages_metadata_and_device_id_on_first_post() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true,"sessionId":"ses_first","appended":1,"eventsIngested":1,"analyzeKicked":false}', 200)
    var client := _new_client(handler)
    client.telemetry.start_session({ "build": "1.2.3", "platform": "macos" }, "device-godot-42")
    client.telemetry.track("hello")
    await client.telemetry.flush()

    var body := _telemetry_body(handler, 0)
    assert_str_eq(body["deviceId"], "device-godot-42")
    assert_str_eq(body["sessionMetadata"]["build"], "1.2.3")
    assert_str_eq(body["sessionMetadata"]["platform"], "macos")
    assert_false(body.has("sessionId"), "first flush still must not send sessionId")

    # Second flush. Staged init must NOT appear again.
    client.telemetry.track("again")
    await client.telemetry.flush()
    var second := _telemetry_body(handler, 1)
    assert_false(second.has("deviceId"), "deviceId is sent only on the first flush")
    assert_false(second.has("sessionMetadata"), "sessionMetadata is sent only on the first flush")
    assert_str_eq(second["sessionId"], "ses_first")


func test_end_session_flushes_with_session_ended_and_clears_state() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true,"sessionId":"ses_done","appended":1,"eventsIngested":1,"analyzeKicked":true}', 200)
    var client := _new_client(handler)
    client.telemetry.start_session({ "build": "1.0.0" }, "device-77")
    client.telemetry.track("a")
    var result = await client.telemetry.end_session()
    assert_null(result)

    var body := _telemetry_body(handler, 0)
    assert_true(body.get("sessionEnded", false), "sessionEnded must be true on end_session flush")
    assert_str_eq(body["deviceId"], "device-77")

    # Cached state must be cleared.
    assert_str_eq(client.telemetry.current_session_id(), "", "session id cleared after end_session")

    # Idempotent: a second end_session() with nothing buffered is a no-op.
    var second_result = await client.telemetry.end_session()
    assert_null(second_result)
    assert_eq(handler.feature_calls().size(), 1, "second end_session must not POST")


func test_end_session_failure_preserves_cached_state() -> void:
    var handler := MockHandlerScript.returns_json('{"error":"down"}', 500)
    var client := _new_client(handler)
    client.telemetry.start_session({ "build": "1.0.0" }, "device-99")
    client.telemetry.track("a")
    var result = await client.telemetry.end_session()
    assert_is_error(result)
    # Events re-queued so a retry still has them.
    assert_eq(client.telemetry.pending_count(), 1)


# ─────────────────── event id (server-side dedup) ───────────────────

func test_track_assigns_distinct_ids_to_consecutive_events() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    client.telemetry.track("a")
    client.telemetry.track("b")
    await client.telemetry.flush()

    var body := _telemetry_body(handler, 0)
    var id_a: String = body["events"][0]["id"]
    var id_b: String = body["events"][1]["id"]
    assert_true(id_a.length() >= 1 and id_a.length() <= 24, "id length must fit server window (1-24)")
    assert_true(id_b.length() >= 1 and id_b.length() <= 24, "id length must fit server window (1-24)")
    assert_ne(id_a, id_b, "consecutive track() calls must produce distinct ids")


func test_track_event_id_appears_on_flushed_request_body() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    client.telemetry.track("only_event", { "k": "v" })
    await client.telemetry.flush()

    var body := _telemetry_body(handler, 0)
    assert_eq(body["events"].size(), 1)
    var ev: Dictionary = body["events"][0]
    assert_true(ev.has("id"), "flushed event must include id field")
    var id_str: String = ev["id"]
    assert_true(id_str.length() >= 1 and id_str.length() <= 24, "id must be 1-24 chars")
    assert_str_eq(ev["name"], "only_event")


func test_configure_device_id_is_threaded_through() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true,"sessionId":"ses_cfg","appended":1,"eventsIngested":1,"analyzeKicked":false}', 200)
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "device_id": "from-configure",
        "send_in_editor": true,
        "heartbeat_sec": 0.0,
        "install_shutdown_hooks": false,
    })
    client.telemetry.clear_buffer()
    client.telemetry.track("a")
    await client.telemetry.flush()
    var body := _telemetry_body(handler, 0)
    assert_str_eq(body["deviceId"], "from-configure", "configure() device_id must ride the first flush")


# ─────────────────── focus tracking ───────────────────
#
# Headless tests can't trigger real OS focus changes, so we locate the
# internal PlayloopFocusListener child and dispatch the Godot 4 focus
# notifications directly. This proves the listener is wired to track().

# Use the Node class constants directly rather than hardcoded literals. The
# numeric values changed at least once historically (4.3+ uses 2016/2017).
const NOTIFICATION_APPLICATION_FOCUS_IN_VALUE := Node.NOTIFICATION_APPLICATION_FOCUS_IN
const NOTIFICATION_APPLICATION_FOCUS_OUT_VALUE := Node.NOTIFICATION_APPLICATION_FOCUS_OUT


func _find_focus_listener(client: Playloop) -> Node:
    var parent: Node = client._parent
    for child in parent.get_children():
        if child.name == "PlayloopFocusListener":
            return child
    return null


func test_focus_listener_is_attached_after_configure() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    var listener := _find_focus_listener(client)
    assert_not_null(listener, "PlayloopFocusListener must be added to the host node by configure()")


func test_focus_out_emits_focus_lost_event() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    var listener := _find_focus_listener(client)
    assert_not_null(listener)
    var before: int = client.telemetry.pending_count()
    listener.notification(NOTIFICATION_APPLICATION_FOCUS_OUT_VALUE)
    assert_eq(client.telemetry.pending_count(), before + 1, "focus out must enqueue exactly one event")
    await client.telemetry.flush()
    var body := _telemetry_body(handler, 0)
    var last: Dictionary = body["events"][body["events"].size() - 1]
    assert_str_eq(last["name"], "focus_lost", "event name must match server-side canonical")
    assert_true(last.has("data"), "focus event must carry a data payload")
    assert_true(last["data"].has("timestampMs"), "focus event data must include timestampMs")
    assert_true(float(last["data"]["timestampMs"]) > 0.0, "timestampMs must be positive unix ms")


func test_focus_in_emits_focus_gained_event() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    var listener := _find_focus_listener(client)
    assert_not_null(listener)
    listener.notification(NOTIFICATION_APPLICATION_FOCUS_IN_VALUE)
    assert_eq(client.telemetry.pending_count(), 1)
    await client.telemetry.flush()
    var body := _telemetry_body(handler, 0)
    var ev: Dictionary = body["events"][0]
    assert_str_eq(ev["name"], "focus_gained")
    assert_true(ev["data"].has("timestampMs"))


func test_close_tears_down_focus_listener() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var client := _new_client(handler)
    var listener := _find_focus_listener(client)
    assert_not_null(listener)
    client.close()
    # queue_free is deferred. Wait one frame for the listener to leave the tree.
    var tree := Engine.get_main_loop() as SceneTree
    await tree.process_frame
    assert_null(_find_focus_listener(client), "focus listener must be freed after close()")
