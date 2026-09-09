extends "res://tests/support/test_suite.gd"

# Player Feedback: multi-field SDK surface (Godot).
#
# Verifies playloop.feedback.submit / playloop.submit_feedback against
# MockHandler.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")


func _new_client(handler, extra_config: Dictionary = {}) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    var config: Dictionary = {
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "device_id": "dev_abc",
    }
    for key in extra_config:
        config[key] = extra_config[key]
    client.configure(config)
    return client


func test_submit_posts_multi_field_body() -> void:
    var handler := MockHandlerScript.returns_json(
        '{"ok":true,"submissionId":"fs_abc","formId":"ff_xyz",'
        + '"sessionId":"sess_1","responseIds":["fr_1","fr_2"]}')
    var client := _new_client(handler)
    var result = await client.feedback.submit({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "responses": [
            {"field_id": "q1", "value": "5"},
            {"field_id": "q2", "value": "great"},
        ],
        "request_id": "persisted-note-1",
        "asked_at_sec": 12,
        "answered_at_sec": 34,
    })

    assert_false(result is PlayloopError)
    assert_true(result["ok"])
    assert_str_eq(result["submissionId"], "fs_abc")
    assert_str_eq(result["formId"], "ff_xyz")
    assert_eq((result["responseIds"] as Array).size(), 2)

    var call = handler.feature_calls()[0]
    assert_str_eq(call["method"], "POST")
    assert_contains(call["url"], "/api/telemetry/feedback")

    var body = JSON.parse_string(call["json_body"].get_string_from_utf8())
    assert_str_eq(body["requestId"], "persisted-note-1")
    assert_str_eq(body["formId"], "ff_xyz")
    assert_str_eq(body["sessionId"], "sess_1")
    assert_eq((body["responses"] as Array).size(), 2)
    assert_str_eq(body["responses"][0]["fieldId"], "q1")
    assert_str_eq(body["responses"][0]["value"], "5")
    assert_eq(int(body["askedAtSec"]), 12)
    assert_eq(int(body["answeredAtSec"]), 34)


func test_submit_omits_optional_timestamps_when_not_provided() -> void:
    var handler := MockHandlerScript.returns_json(
        '{"ok":true,"submissionId":"fs_x","formId":"ff_x",'
        + '"sessionId":"s","responseIds":["fr_x"]}')
    var client := _new_client(handler)
    await client.feedback.submit({
        "form_id": "ff_x",
        "session_id": "s",
        "responses": [{"field_id": "q1", "value": "yes"}],
    })

    var body = JSON.parse_string(handler.feature_calls()[0]["json_body"].get_string_from_utf8())
    assert_false(body.has("askedAtSec"))
    assert_false(body.has("answeredAtSec"))


func test_submit_requires_form_id() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var result = await client.feedback.submit({
        "session_id": "s",
        "responses": [{"field_id": "q1", "value": "5"}],
    })
    assert_is_error(result)
    assert_contains(result.message, "form_id")


func test_submit_requires_session_id() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var result = await client.feedback.submit({
        "form_id": "ff_x",
        "responses": [{"field_id": "q1", "value": "5"}],
    })
    assert_is_error(result)
    assert_contains(result.message, "session_id")


func test_submit_requires_at_least_one_response() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var result = await client.feedback.submit({
        "form_id": "ff_x",
        "session_id": "s",
        "responses": [],
    })
    assert_is_error(result)
    assert_contains(result.message, "at least one")


func test_submit_rejects_response_missing_field_id() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var result = await client.feedback.submit({
        "form_id": "ff_x",
        "session_id": "s",
        "responses": [{"value": "5"}],
    })
    assert_is_error(result)
    assert_contains(result.message, "field_id")


func test_submit_rejects_response_missing_value() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var result = await client.feedback.submit({
        "form_id": "ff_x",
        "session_id": "s",
        "responses": [{"field_id": "q1", "value": ""}],
    })
    assert_is_error(result)
    assert_contains(result.message, "value")


func test_submit_feedback_top_level_shortcut_hits_same_route() -> void:
    var handler := MockHandlerScript.returns_json(
        '{"ok":true,"submissionId":"fs_top","formId":"ff_x",'
        + '"sessionId":"s","responseIds":["fr_x"]}')
    var client := _new_client(handler)
    var result = await client.submit_feedback({
        "form_id": "ff_x",
        "session_id": "s",
        "responses": [{"field_id": "q1", "value": "5"}],
    })
    assert_false(result is PlayloopError)
    assert_str_eq(result["submissionId"], "fs_top")
    assert_contains(handler.feature_calls()[0]["url"], "/api/telemetry/feedback")


func test_default_fields_match_dashboard_starter() -> void:
    var FeedbackScript = preload("res://addons/playloop/feedback/feedback_api.gd")
    var fields = FeedbackScript.default_fields()
    assert_eq(fields.size(), 3)
    assert_str_eq(fields[0]["id"], "q1")
    assert_str_eq(fields[0]["kind"], FeedbackScript.FIELD_KIND_RATING_1_5)
    assert_true(fields[0]["required"])
    assert_str_eq(fields[1]["kind"], FeedbackScript.FIELD_KIND_SHORT_TEXT)
    assert_str_eq(fields[2]["kind"], FeedbackScript.FIELD_KIND_LONG_TEXT)
