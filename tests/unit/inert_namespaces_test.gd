extends "res://tests/support/test_suite.gd"

# Inert-namespace safety: the SDK must never raise on the nested namespaces,
# even before (or without) a successful configure(). Before this fix, a blank
# api_key or invalid parent left telemetry/experiments/state/... null, so the
# first client.telemetry.track(...) threw "Attempt to call function on a null
# instance" and aborted the caller's game logic. These tests lock in that every
# namespace method is callable with a correct inert return in the unconfigured,
# blank-key, and invalid-parent states, that a successful configure() swaps in
# real behavior, and that close() reverts to the inert state.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopInertScript = preload("res://addons/playloop/inert_namespaces.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")


func _make_test_node() -> Node:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    return node


# Exercise every nested-namespace method on an unconfigured client and assert
# the inert return. Shared by the unconfigured, blank-key, and invalid-parent
# cases below.
func _assert_all_namespaces_inert(client) -> void:
    assert_false(client.is_configured(), "client must not be configured")

    # Telemetry: writes drop, reads return empty/neutral.
    client.telemetry.track("something", { "a": 1 })   # must not crash
    client.telemetry.start_session({ "x": 1 })
    client.telemetry.auto_batch()
    client.telemetry.start_auto_instrument()
    assert_eq(client.telemetry.pending_count(), 0, "inert telemetry buffers nothing")
    assert_array_eq(client.telemetry.snapshot_pending(), [], "inert telemetry snapshot is empty")
    assert_str_eq(client.telemetry.current_session_id(), "", "inert telemetry has no session id")
    assert_null(await client.telemetry.flush(), "inert flush returns null (success/no-op)")
    assert_null(await client.telemetry.end_session(), "inert end_session returns null")

    # Experiments: null == assigned-to-control.
    assert_null(await client.experiments.variant("exp_anything"), "inert variant is control (null)")
    assert_null(await client.experiments.get_config("exp_anything"), "inert get_config is null (no config)")
    assert_eq(client.experiments.snapshot(), {}, "inert experiments snapshot is empty")

    # State: writes no-op, reads empty.
    client.state.set_state({ "score": 10 })
    client.state.increment_state({ "kills": 1 })
    client.state.clear_state()
    client.state.flush_session_end()
    assert_eq(client.state.snapshot(), {}, "inert state snapshot is empty")
    assert_eq(client.state.field_count(), 0, "inert state has no fields")
    assert_false(client.state.has_flushed(), "inert state never flushed")

    # Heartbeat: never starts.
    client.heartbeat.start()
    assert_false(client.heartbeat.is_running(), "inert heartbeat never runs")
    assert_eq(client.heartbeat.tick_number(), 0, "inert heartbeat has no ticks")
    client.heartbeat.emit_once()  # must not crash
    client.heartbeat.stop()

    # Feedback form: failed outcome without building any UI.
    var form_result: Dictionary = await client.feedback_form.open({ "title": "Hi" })
    assert_eq(form_result, { "outcome": "failed" }, "inert feedback_form.open returns failed outcome")

    # Bug reports: soft failure ({ ok = false }) with no network call, no error.
    var bug_result = await client.bug_reports.submit({ "title": "t", "description": "d" })
    assert_true(bug_result is Dictionary, "inert bug_reports.submit returns a Dictionary")
    assert_false(bug_result["ok"], "inert bug_reports.submit fails soft")
    assert_false(bug_result.has("error"), "inert bug_reports.submit never errors")
    var bug_form_result: Dictionary = await client.bug_report_form.open({ "title": "Hi" })
    assert_eq(bug_form_result, { "outcome": "failed" }, "inert bug_report_form.open returns failed outcome")

    # Request-shaped namespaces: a PlayloopError "failed response" object.
    assert_is_error(await client.sessions.ingest_bytes(PackedByteArray([1, 2, 3]), "game"), "inert sessions.ingest_bytes")
    assert_is_error(await client.sessions.list(), "inert sessions.list")
    assert_is_error(await client.sessions.get_session("s1"), "inert sessions.get_session")
    assert_is_error(await client.sessions.analyze("s1"), "inert sessions.analyze")
    assert_is_error(await client.discord.ingest({ "channel_id": "c", "game": "g" }), "inert discord.ingest")
    assert_is_error(await client.playtest.link_tester({}), "inert playtest.link_tester")
    assert_is_error(await client.feedback.submit({}), "inert feedback.submit")

    # Event config + resolver.
    assert_null(client.event_config.lookup("evt"), "inert event_config.lookup")
    assert_eq(client.event_config.game_settings(), {}, "inert event_config.game_settings")
    assert_false(client.event_config.loaded(), "inert event_config not loaded")
    assert_str_eq(client.resolver.resolve_game_id(), "", "inert resolver has no game id")
    assert_str_eq(client.resolver.resolve_slug(), "", "inert resolver has no slug")
    assert_is_error(await client.resolver.resolve(), "inert resolver.resolve")

    # Top-level convenience wrappers stay guarded (push_error + null, no crash).
    assert_null(await client.link_tester({}), "unconfigured link_tester returns null")
    assert_null(await client.submit_feedback({}), "unconfigured submit_feedback returns null")
    assert_null(await client.submit_bug_report({}), "unconfigured submit_bug_report returns null")

    # report_crash must fully no-op (no persistence, no crash) while unconfigured.
    client.report_crash("StackTrace\nline 2", "boom")  # must not crash


func test_unconfigured_client_every_namespace_is_callable() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    # No configure() at all.
    await _assert_all_namespaces_inert(client)
    node.queue_free()


func test_blank_key_configure_leaves_namespaces_inert() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    # Blank/missing api_key: configure() early-returns before wiring reals.
    client.configure({ "http": MockHandlerScript.new() })
    await _assert_all_namespaces_inert(client)
    node.queue_free()


func test_invalid_parent_configure_leaves_namespaces_inert() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    node.queue_free()  # invalidate the parent
    await Engine.get_main_loop().process_frame
    client.configure({ "api_key": "pl_ik_test", "http": MockHandlerScript.new() })
    await _assert_all_namespaces_inert(client)


func test_successful_configure_swaps_in_real_namespaces() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({ "api_key": "pl_ik_test", "http": MockHandlerScript.new() })
    assert_true(client.is_configured(), "client must be configured")

    # Real telemetry actually buffers (inert never would).
    client.telemetry.clear_buffer()  # drop the session_start anchor
    client.telemetry.track("real_event", { "k": "v" })
    assert_eq(client.telemetry.pending_count(), 1, "real telemetry buffers the tracked event")

    # The live objects are NOT the inert stubs.
    assert_false(client.telemetry is PlayloopInertScript.InertTelemetry, "telemetry is the live object")
    assert_false(client.state is PlayloopInertScript.InertState, "state is the live object")

    client.close()
    node.queue_free()


func test_close_reverts_namespaces_to_inert() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({ "api_key": "pl_ik_test", "http": MockHandlerScript.new() })
    client.close()
    assert_false(client.is_configured(), "closed client is unconfigured")
    assert_true(client.telemetry is PlayloopInertScript.InertTelemetry, "close() restores the inert telemetry")
    # A post-close track drops instead of buffering into a dead client.
    client.telemetry.track("after_close", {})
    assert_eq(client.telemetry.pending_count(), 0, "post-close telemetry buffers nothing")
    node.queue_free()


# Parity guard: every public method on each live namespace class must exist on
# its inert stand-in, so a new method added to a namespace can't reintroduce a
# null-crash window through the inert path. Reflects over the real class's own
# declared public methods and asserts the inert instance responds to each.
func test_inert_stubs_cover_every_public_method() -> void:
    var pairs := [
        ["res://addons/playloop/sessions/sessions_api.gd", PlayloopInertScript.InertSessions.new()],
        ["res://addons/playloop/telemetry/telemetry_api.gd", PlayloopInertScript.InertTelemetry.new()],
        ["res://addons/playloop/discord/discord_api.gd", PlayloopInertScript.InertDiscord.new()],
        ["res://addons/playloop/playtest/playtest_api.gd", PlayloopInertScript.InertPlaytest.new()],
        ["res://addons/playloop/feedback/feedback_api.gd", PlayloopInertScript.InertFeedback.new()],
        ["res://addons/playloop/feedback/feedback_form.gd", PlayloopInertScript.InertFeedbackForm.new()],
        ["res://addons/playloop/bug_reports/bug_report_api.gd", PlayloopInertScript.InertBugReports.new()],
        ["res://addons/playloop/bug_reports/bug_report_form.gd", PlayloopInertScript.InertBugReportForm.new()],
        ["res://addons/playloop/telemetry/state_api.gd", PlayloopInertScript.InertState.new()],
        ["res://addons/playloop/telemetry/heartbeat_emitter.gd", PlayloopInertScript.InertHeartbeat.new()],
        ["res://addons/playloop/telemetry/event_config_store.gd", PlayloopInertScript.InertEventConfig.new()],
        ["res://addons/playloop/telemetry/experiments_api.gd", PlayloopInertScript.InertExperiments.new()],
        ["res://addons/playloop/telemetry/game_resolver.gd", PlayloopInertScript.InertResolver.new()],
    ]
    for pair in pairs:
        var real_script: Script = load(pair[0])
        var inert = pair[1]
        for method in real_script.get_script_method_list():
            var name: String = method["name"]
            # Only instance-level public API surface. Skip private/lifecycle
            # methods (leading underscore, incl. _init) and static methods
            # (called on the class, e.g. default_fields()/is_open(); they never
            # touch instance state so they can't open a null-crash window).
            if name.begins_with("_"):
                continue
            if int(method.get("flags", 0)) & METHOD_FLAG_STATIC:
                continue
            assert_true(
                inert.has_method(name),
                "inert stub for %s is missing public method %s()" % [pair[0].get_file(), name],
            )
