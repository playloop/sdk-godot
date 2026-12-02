extends "res://tests/support/test_suite.gd"

# Integration tests for the configure()-level wiring of the new feature-parity
# additions: the engine fingerprint on session_start, the environment
# auto-derive, the suppress-in-editor gate, and the auto-instrument Node
# spawn/teardown.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const RuntimeEnvScript = preload("res://addons/playloop/telemetry/runtime_env.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")


func _make_node() -> Node:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    return node


func _configure(node: Node, handler, extra: Dictionary = {}) -> Playloop:
    var cfg: Dictionary = {
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "heartbeat_sec": 0.0,
        "install_shutdown_hooks": false,
    }
    for k in extra:
        cfg[k] = extra[k]
    var client := PlayloopScript.new(node)
    client.configure(cfg)
    return client


# ─────────────────── runtime env ───────────────────

func test_runtime_env_engine_name_is_godot() -> void:
    assert_str_eq(RuntimeEnvScript.ENGINE_NAME, "godot")


func test_runtime_env_engine_version_nonempty() -> void:
    assert_true(RuntimeEnvScript.engine_version().length() > 0, "engine version string present")


func test_runtime_env_derives_dev_under_editor_build() -> void:
    # Headless test process runs under the `editor` feature → development
    # build → "dev".
    assert_true(RuntimeEnvScript.is_development_build())
    assert_str_eq(RuntimeEnvScript.derive_environment(), "dev")


# ─────────────────── engine fingerprint on session_start ───────────────────

func test_session_start_carries_engine_fingerprint() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var node := _make_node()
    var client := _configure(node, handler, { "send_in_editor": true })
    # The constructor fires session_start synchronously. Inspect the buffer
    # before it's flushed.
    var pending: Array = client.telemetry.snapshot_pending()
    var start_event: Dictionary = {}
    for ev in pending:
        if ev is Dictionary and ev.get("name", "") == "session_start":
            start_event = ev
            break
    assert_true(not start_event.is_empty(), "session_start must be buffered on configure()")
    var data: Dictionary = start_event.get("data", {})
    assert_str_eq(data.get("engine", ""), "godot", "engine fingerprint = godot")
    assert_true(str(data.get("engineVersion", "")).length() > 0, "engineVersion present")
    assert_true(data.has("isEditor"), "isEditor stamped")
    assert_true(data.get("isEditor", false) is bool, "isEditor is a bool")
    client.close()
    node.queue_free()


# ─────────────────── env auto-derive via configure ───────────────────

func test_explicit_environment_overrides_derive() -> void:
    var handler := MockHandlerScript.returns_json("[]")
    var node := _make_node()
    var client := _configure(node, handler, { "environment": "staging" })
    await client.sessions.list()
    assert_str_eq(handler.feature_calls()[0]["headers"]["X-Playloop-Environment"], "staging")
    client.close()
    node.queue_free()


func test_default_environment_auto_derives() -> void:
    var handler := MockHandlerScript.returns_json("[]")
    var node := _make_node()
    var client := _configure(node, handler)  # no environment key
    await client.sessions.list()
    assert_str_eq(handler.feature_calls()[0]["headers"]["X-Playloop-Environment"], "dev")
    client.close()
    node.queue_free()


# ─────────────────── suppress-in-editor gate ───────────────────

func test_suppress_in_editor_swallows_flush_by_default() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var node := _make_node()
    # send_in_editor defaults to false → suppressed in this dev build.
    var client := _configure(node, handler)
    client.telemetry.clear_buffer()
    client.telemetry.track("death")
    var result = await client.telemetry.flush()
    assert_null(result, "suppressed flush returns null, not an error")
    assert_eq(handler.feature_calls().size(), 0, "no telemetry leaves the process when suppressed")
    assert_eq(client.telemetry.pending_count(), 0, "buffer is drained so it can't grow unbounded")
    client.close()
    node.queue_free()


func test_send_in_editor_true_allows_flush() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var node := _make_node()
    var client := _configure(node, handler, { "send_in_editor": true })
    client.telemetry.clear_buffer()
    client.telemetry.track("death")
    var result = await client.telemetry.flush()
    assert_null(result)
    assert_eq(handler.feature_calls().size(), 1, "send_in_editor=true lets the flush through")
    client.close()
    node.queue_free()


# ─────────────────── auto-instrument node lifecycle ───────────────────

func test_auto_instrument_node_spawns_when_enabled() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var node := _make_node()
    var client := _configure(node, handler, {
        "send_in_editor": true,
        "auto_instrument_scenes": true,
    })
    var found := node.get_node_or_null("PlayloopAutoInstrument")
    assert_not_null(found, "auto-instrument node must spawn when an arm is enabled")
    client.close()
    # queue_free() defers the actual free to end-of-frame; assert it was at
    # least scheduled for deletion synchronously.
    assert_true(found.is_queued_for_deletion(),
        "close() must tear the auto-instrument node down")
    node.queue_free()


func test_auto_instrument_node_absent_when_all_disabled() -> void:
    var handler := MockHandlerScript.returns_status(204)
    var node := _make_node()
    var client := _configure(node, handler, {
        "send_in_editor": true,
        "auto_instrument_scenes": false,
        "auto_instrument_idle": false,
        "auto_instrument_fps": false,
        "auto_instrument_memory": false,
    })
    assert_null(node.get_node_or_null("PlayloopAutoInstrument"),
        "no auto-instrument node when every arm is off")
    client.close()
    node.queue_free()


func test_auto_instrument_node_pauses_fps_on_focus_out() -> void:
    # Drive the real Node through Godot's focus notifications and check the
    # engine it owns follows them.
    var node := _make_node()
    var client := _configure(node, MockHandlerScript.returns_status(204), {
        "send_in_editor": true,
        "auto_instrument_fps": true,
    })
    var inst := node.get_node_or_null("PlayloopAutoInstrument")
    assert_not_null(inst, "auto-instrument node must spawn")
    if inst != null:
        assert_true(inst._engine.is_focused(), "starts focused")
        inst.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
        assert_false(inst._engine.is_focused(), "focus out pauses fps sampling")
        inst.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
        assert_true(inst._engine.is_focused(), "focus in resumes fps sampling")
    client.close()
    node.queue_free()


const AutoInstrumentScript = preload("res://addons/playloop/telemetry/auto_instrument.gd")


func _spawn_instrument(focused_at_start: bool, is_web: bool = false) -> Node:
    var inst = AutoInstrumentScript.new(func(_n, _d): pass, { "fps": true })
    inst._focus_probe = func() -> bool: return focused_at_start
    inst._is_web = is_web
    Engine.get_main_loop().root.add_child(inst)
    return inst


func test_auto_instrument_reads_initial_focus_on_ready() -> void:
    # Godot only notifies on transitions: a game launched in the background
    # never gets a focus-out, so the starting state must be read.
    var inst := _spawn_instrument(false)
    assert_false(inst._engine.is_focused(), "an unfocused start pauses fps sampling")
    var fired := false
    for i in 200:
        if inst._engine.record_frame(1.0 / 15.0, float(i) / 15.0).get("fire", false):
            fired = true
    assert_false(fired, "background frames before any focus-in never fire fps_drop")
    inst.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
    assert_true(inst._engine.is_focused(), "the first focus-in starts sampling")
    inst.queue_free()
    var inst2 := _spawn_instrument(true)
    assert_true(inst2._engine.is_focused(), "a focused start samples as before")
    inst2.queue_free()


func test_auto_instrument_web_follows_window_focus() -> void:
    # Godot's Web backend sends canvas focus as window focus, never as
    # application focus.
    var inst := _spawn_instrument(true, true)
    inst.notification(Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT)
    assert_false(inst._engine.is_focused(), "web: canvas focus-out pauses sampling")
    inst.notification(Node.NOTIFICATION_WM_WINDOW_FOCUS_IN)
    assert_true(inst._engine.is_focused(), "web: canvas focus-in resumes sampling")
    inst.queue_free()


func test_focus_from_notification_per_platform() -> void:
    var f := AutoInstrumentScript.focus_from_notification
    assert_eq(f.call(Node.NOTIFICATION_APPLICATION_FOCUS_OUT, false), 0, "desktop: app focus-out")
    assert_eq(f.call(Node.NOTIFICATION_APPLICATION_FOCUS_IN, false), 1, "desktop: app focus-in")
    assert_eq(f.call(Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT, false), -1, "desktop ignores window focus (game sub-windows)")
    assert_eq(f.call(Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT, true), 0, "web: window focus-out")
    assert_eq(f.call(Node.NOTIFICATION_WM_WINDOW_FOCUS_IN, true), 1, "web: window focus-in")
    assert_eq(f.call(Node.NOTIFICATION_PROCESS, true), -1, "anything else is not focus")
