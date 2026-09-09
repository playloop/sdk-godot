extends "res://tests/support/test_suite.gd"

# Player Bug Reports: SDK submit surface (Godot).
#
# Verifies playloop.bug_reports.submit / playloop.submit_bug_report against
# MockHandler: the wire body (camelCase, auto idempotencyKey, auto context,
# auto session), overrides, validation, the disabled soft-fail, the idempotent
# mapping, and error mapping.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const PlayloopBugReportsScript = preload("res://addons/playloop/bug_reports/bug_report_api.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")

const _OK_BODY := '{"ok":true,"bugReportId":"br_abc","routingStatus":"pending"}'


func _new_client(handler, extra_config: Dictionary = {}) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    var config: Dictionary = {
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "device_id": "dev_abc",
        "environment": "demo",
    }
    for key in extra_config:
        config[key] = extra_config[key]
    client.configure(config)
    return client


# The one bug-report call a test issued (excludes the resolve + event-config
# warm-up requests).
func _bug_call(handler) -> Dictionary:
    return handler.first_call_to("/api/telemetry/bug-report")


func _bug_body(handler) -> Dictionary:
    var call := _bug_call(handler)
    return JSON.parse_string(call["json_body"].get_string_from_utf8())


func test_submit_posts_camelcase_body_with_defaults() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var result = await client.bug_reports.submit({
        "title": "Fell through the floor",
        "description": "Walked into the boss gate and dropped out of the world.",
    })

    assert_true(result is Dictionary)
    assert_true(result["ok"])
    assert_str_eq(result["bug_report_id"], "br_abc")
    assert_str_eq(result["routing_status"], "pending")
    assert_false(result["idempotent"])

    var call := _bug_call(handler)
    assert_str_eq(call["method"], "POST")
    assert_contains(call["url"], "/api/telemetry/bug-report")

    var body := _bug_body(handler)
    assert_str_eq(body["title"], "Fell through the floor")
    assert_str_eq(body["description"], "Walked into the boss gate and dropped out of the world.")
    # Severity defaults to medium.
    assert_str_eq(body["severity"], "medium")
    # Idempotency key auto-generated (UUID-ish, non-empty).
    assert_true(body.has("idempotencyKey"))
    assert_true(String(body["idempotencyKey"]).length() >= 32)


func test_submit_autofills_context_environment_and_platform() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    await client.bug_reports.submit({
        "title": "t",
        "description": "d",
    })

    var body := _bug_body(handler)
    assert_true(body.has("context"))
    var ctx: Dictionary = body["context"]
    # Environment is the client's configured environment.
    assert_str_eq(ctx["environment"], "demo")
    # Platform is auto-detected (OS.get_name() is always non-empty on a host).
    assert_true(ctx.has("platform"))
    assert_true(String(ctx["platform"]).length() > 0)


func test_caller_context_overrides_autofill() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    await client.bug_reports.submit({
        "title": "t",
        "description": "d",
        "context": {
            "environment": "custom-env",
            "platform": "MyConsole",
            "build_version": "1.4.2",
            "device": {"gpu": "RTX 4090", "ram_gb": 32},
        },
    })

    var ctx: Dictionary = _bug_body(handler)["context"]
    assert_str_eq(ctx["environment"], "custom-env")
    assert_str_eq(ctx["platform"], "MyConsole")
    assert_str_eq(ctx["buildVersion"], "1.4.2")
    assert_str_eq(ctx["device"]["gpu"], "RTX 4090")
    assert_eq(int(ctx["device"]["ram_gb"]), 32)


func test_submit_forwards_severity_player_id_and_session_override() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    await client.bug_reports.submit({
        "title": "t",
        "description": "d",
        "severity": "critical",
        "player_id": "player_42",
        "session_id": "sess_pinned",
        "idempotency_key": "idem-fixed",
    })

    var body := _bug_body(handler)
    assert_str_eq(body["severity"], "critical")
    assert_str_eq(body["playerId"], "player_42")
    assert_str_eq(body["sessionId"], "sess_pinned")
    # Caller-supplied idempotency key wins over the auto-generated one.
    assert_str_eq(body["idempotencyKey"], "idem-fixed")


func test_submit_omits_session_when_unresolved() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    # No flush has happened, so telemetry.current_session_id() is empty and no
    # explicit session_id is passed: sessionId is omitted rather than sent blank.
    await client.bug_reports.submit({"title": "t", "description": "d"})
    assert_false(_bug_body(handler).has("sessionId"))


func test_submit_requires_title() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var result = await client.bug_reports.submit({"description": "d"})
    assert_false(result["ok"])
    assert_is_error(result["error"])
    assert_contains(result["error"].message, "title")
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 0)


func test_submit_requires_description() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var result = await client.bug_reports.submit({"title": "t"})
    assert_false(result["ok"])
    assert_is_error(result["error"])
    assert_contains(result["error"].message, "description")
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 0)


func test_submit_rejects_unknown_severity() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var result = await client.bug_reports.submit({
        "title": "t", "description": "d", "severity": "catastrophic",
    })
    assert_false(result["ok"])
    assert_is_error(result["error"])
    assert_contains(result["error"].message, "severity")
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 0)


func test_submit_rejects_overlong_title() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var long_title := "x".repeat(201)
    var result = await client.bug_reports.submit({"title": long_title, "description": "d"})
    assert_false(result["ok"])
    assert_contains(result["error"].message, "at most 200")
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 0)


func test_idempotent_response_maps_the_flag() -> void:
    var handler := MockHandlerScript.returns_json(
        '{"ok":true,"bugReportId":"br_dup","routingStatus":"routed","idempotent":true}', 200)
    var client := _new_client(handler)
    var result = await client.bug_reports.submit({"title": "t", "description": "d"})
    assert_true(result["ok"])
    assert_str_eq(result["bug_report_id"], "br_dup")
    assert_str_eq(result["routing_status"], "routed")
    assert_true(result["idempotent"])


func test_server_error_maps_to_error_outcome() -> void:
    var handler := MockHandlerScript.returns_json('{"error":"rate limited"}', 429)
    var client := _new_client(handler)
    var result = await client.bug_reports.submit({"title": "t", "description": "d"})
    assert_false(result["ok"])
    assert_is_error(result["error"])
    assert_error_status(result["error"], 429)


func test_unexpected_shape_maps_to_error_outcome() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true}', 201)
    var client := _new_client(handler)
    var result = await client.bug_reports.submit({"title": "t", "description": "d"})
    assert_false(result["ok"])
    assert_is_error(result["error"])
    assert_contains(result["error"].message, "unexpected shape")


func test_disabled_client_soft_fails_with_no_network_call() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    # Never configured: bug_reports is the inert stand-in.
    var client := PlayloopScript.new(node)
    var result = await client.bug_reports.submit({"title": "t", "description": "d"})
    assert_true(result is Dictionary)
    assert_false(result["ok"])
    assert_str_eq(result["bug_report_id"], "")
    assert_str_eq(result["routing_status"], "")
    assert_false(result.has("error"))
    assert_eq(handler.calls.size(), 0)
    node.queue_free()


func test_submit_bug_report_top_level_shortcut_hits_same_route() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var result = await client.submit_bug_report({"title": "t", "description": "d"})
    assert_true(result["ok"])
    assert_str_eq(result["bug_report_id"], "br_abc")
    assert_contains(_bug_call(handler)["url"], "/api/telemetry/bug-report")


func test_severities_constant_matches_server_enum() -> void:
    assert_array_eq(PlayloopBugReportsScript.SEVERITIES, ["low", "medium", "high", "critical"])
