extends "res://tests/support/test_suite.gd"

# Player Feedback: default Control-node form (Godot).
#
# Exercises PlayloopFeedbackForm.open(): argument validation, the
# single-overlay concurrent-open guard, submit-time session-id
# resolution (including the session_id_provider path), and the submit /
# dismiss flows. The form is async (awaits the player's button press),
# so each driving test connects a one-shot process_frame callback that
# fires once the form has built and suspended, presses the relevant
# button, then awaits the open() result.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopFeedbackFormScript = preload("res://addons/playloop/feedback/feedback_form.gd")
const PlayloopBrandingLogoScript = preload("res://addons/playloop/feedback/branding_logo.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")


# Stub event-config store exposing only game_settings(), so a test can
# force the show_branding flag without a live fetch.
class _StubEventConfig:
    extends RefCounted
    var _branding: bool
    func _init(branding: bool) -> void:
        _branding = branding
    func game_settings() -> Dictionary:
        return {"show_branding": _branding}

var _parents: Array[Node] = []


func _new_client(handler) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    _parents.append(node)
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "device_id": "dev_abc",
    })
    return client


func _new_parent() -> Node:
    var parent := Node.new()
    Engine.get_main_loop().root.add_child(parent)
    _parents.append(parent)
    return parent


func after_each() -> void:
    # Release the shared static guard so a test that leaves a form open
    # (or a failed assertion) can't bleed into the next test.
    PlayloopFeedbackFormScript._is_open = false
    for node in _parents:
        if is_instance_valid(node):
            node.queue_free()
    _parents.clear()


# ─────────────────────────── helpers ───────────────────────────

func _tree() -> SceneTree:
    return Engine.get_main_loop() as SceneTree


func _frames(count: int) -> void:
    for _i in count:
        await _tree().process_frame


func _collect_buttons(node: Node, out: Array) -> void:
    for child in node.get_children():
        if child is Button:
            out.append(child)
        _collect_buttons(child, out)


func _collect_line_edits(node: Node, out: Array) -> void:
    for child in node.get_children():
        if child is LineEdit:
            out.append(child)
        _collect_line_edits(child, out)


func _press(parent: Node, label: String) -> bool:
    var buttons: Array = []
    _collect_buttons(parent, buttons)
    for b in buttons:
        if (b as Button).text == label:
            (b as Button).pressed.emit()
            return true
    return false


func _fill_first_line_edit(parent: Node, value: String) -> void:
    var lines: Array = []
    _collect_line_edits(parent, lines)
    if not lines.is_empty():
        (lines[0] as LineEdit).text = value


func _find_named(node: Node, target: String) -> Node:
    for child in node.get_children():
        if String(child.name) == target:
            return child
        var found := _find_named(child, target)
        if found != null:
            return found
    return null


func _find_first_panel(node: Node) -> PanelContainer:
    for child in node.get_children():
        if child is PanelContainer:
            return child
        var found := _find_first_panel(child)
        if found != null:
            return found
    return null


func _find_escape_catcher(parent: Node) -> Node:
    var canvas := _find_named(parent, "PlayloopFeedbackForm")
    if canvas == null:
        return null
    for child in canvas.get_children():
        if child.has_signal("escaped"):
            return child
    return null


# Connect a one-shot driver that runs after the form builds + suspends.
func _drive_once(callable: Callable) -> void:
    _tree().process_frame.connect(callable, CONNECT_ONE_SHOT)


# Start open() as a detached coroutine, recording its result into `sink`.
func _run_open(form, opts: Dictionary, sink: Dictionary) -> void:
    sink["result"] = await form.open(opts)
    sink["done"] = true


const _SHORT_TEXT_FIELD := [{"id": "q2", "label": "What worked?", "kind": "short-text"}]


# ─────────────────────────── validation ───────────────────────────

func test_open_requires_form_id() -> void:
    var client := _new_client(MockHandlerScript.returns_json("{}"))
    var result = await client.feedback_form.open({"parent": _new_parent()})
    assert_str_eq(result["outcome"], "failed")
    assert_contains(result["error"].message, "form_id is required")


func test_open_requires_session_or_provider() -> void:
    var client := _new_client(MockHandlerScript.returns_json("{}"))
    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "parent": _new_parent(),
        "fields": _SHORT_TEXT_FIELD,
    })
    assert_str_eq(result["outcome"], "failed")
    assert_contains(result["error"].message, "session_id or session_id_provider")


# ─────────────────────────── submit flow ───────────────────────────

func test_open_submit_flow_posts_responses() -> void:
    var handler := MockHandlerScript.returns_json(
        '{"ok":true,"submissionId":"fs_abc","formId":"ff_xyz",'
        + '"sessionId":"sess_1","responseIds":["fr_1"]}')
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void:
        _fill_first_line_edit(parent, "great pacing")
        _press(parent, "Send"))

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "submitted")
    assert_eq(handler.feature_calls().size(), 1)
    var call = handler.feature_calls()[0]
    assert_str_eq(call["method"], "POST")
    assert_contains(call["url"], "/api/telemetry/feedback")
    var body = JSON.parse_string(call["json_body"].get_string_from_utf8())
    assert_str_eq(body["sessionId"], "sess_1")
    assert_str_eq(body["responses"][0]["fieldId"], "q2")
    assert_str_eq(body["responses"][0]["value"], "great pacing")
    # Guard released once the overlay was freed.
    assert_false(PlayloopFeedbackFormScript.is_open())


func test_cancel_dismisses_and_releases_guard() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void: _press(parent, "Cancel"))

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "dismissed")
    assert_eq(handler.feature_calls().size(), 0)
    assert_false(PlayloopFeedbackFormScript.is_open())


# ─────────────────────────── concurrent-open guard ───────────────────────────

func test_concurrent_open_is_rejected() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var parent := _new_parent()

    var sink := {"done": false, "result": null}
    _run_open(client.feedback_form, {
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    }, sink)

    # Let the first form build + claim the guard.
    await _frames(2)
    assert_true(PlayloopFeedbackFormScript.is_open())

    var second = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })
    assert_str_eq(second["outcome"], "failed")
    assert_contains(second["error"].message, "already open")

    # Dismiss the first so the test leaves no overlay behind.
    _press(parent, "Cancel")
    for _i in 50:
        if sink["done"]:
            break
        await _tree().process_frame
    assert_true(sink["done"])
    assert_str_eq(sink["result"]["outcome"], "dismissed")
    assert_false(PlayloopFeedbackFormScript.is_open())


# ─────────────────────────── session-id provider ───────────────────────────

func test_session_id_provider_resolved_at_submit() -> void:
    var handler := MockHandlerScript.returns_json(
        '{"ok":true,"submissionId":"fs_abc","formId":"ff_xyz",'
        + '"sessionId":"sess_late","responseIds":["fr_1"]}')
    var client := _new_client(handler)
    var parent := _new_parent()

    # Provider yields a value only at submit time, mirroring an early
    # prompt opened before the first telemetry flush minted the id.
    var provider := func() -> String: return "sess_late"

    _drive_once(func() -> void:
        _fill_first_line_edit(parent, "loved it")
        _press(parent, "Send"))

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id_provider": provider,
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "submitted")
    assert_eq(handler.feature_calls().size(), 1)
    var body = JSON.parse_string(handler.feature_calls()[0]["json_body"].get_string_from_utf8())
    assert_str_eq(body["sessionId"], "sess_late")


func test_provider_returning_empty_fails_soft() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var parent := _new_parent()

    var provider := func() -> String: return ""

    _drive_once(func() -> void:
        _fill_first_line_edit(parent, "answered anyway")
        _press(parent, "Send"))

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id_provider": provider,
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "failed")
    assert_contains(result["error"].message, "No active session")
    # No submission was attempted against a blank session id.
    assert_eq(handler.feature_calls().size(), 0)
    assert_false(PlayloopFeedbackFormScript.is_open())


# ─────────────────────────── branding badge ───────────────────────────

func test_branding_logo_decodes() -> void:
    var tex := PlayloopBrandingLogoScript.texture()
    assert_not_null(tex)
    assert_true(tex.get_width() > 0)
    assert_true(tex.get_height() > 0)


func test_branding_badge_shown_by_default() -> void:
    var client := _new_client(MockHandlerScript.returns_json("{}"))
    var parent := _new_parent()

    var found := {"badge": null}
    _drive_once(func() -> void:
        found["badge"] = _find_named(parent, "PlayloopBrandingBadge")
        _press(parent, "Cancel"))

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "dismissed")
    assert_not_null(found["badge"])
    assert_str_eq((found["badge"] as Button).text, "Powered by Playloop")


func test_branding_badge_hidden_when_show_branding_false() -> void:
    var client := _new_client(MockHandlerScript.returns_json("{}"))
    var parent := _new_parent()
    # Paid studio turned branding off server-side.
    client.feedback_form.set_event_config(_StubEventConfig.new(false))

    var found := {"badge": "sentinel"}
    _drive_once(func() -> void:
        found["badge"] = _find_named(parent, "PlayloopBrandingBadge")
        _press(parent, "Cancel"))

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "dismissed")
    assert_null(found["badge"])


# ─────────────────────────── UI polish: close / escape / sizing ───────────────────────────

func test_close_button_dismisses() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void:
        var close := _find_named(parent, "PlayloopFeedbackClose")
        if close != null:
            (close as Button).pressed.emit())

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "dismissed")
    assert_eq(handler.feature_calls().size(), 0)
    assert_false(PlayloopFeedbackFormScript.is_open())


func test_escape_dismisses() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var parent := _new_parent()

    # Drive the Escape action through the catcher's key handler, exercising
    # the ui_cancel -> escaped -> dismiss wiring without relying on engine
    # input routing in headless mode.
    _drive_once(func() -> void:
        var catcher := _find_escape_catcher(parent)
        if catcher != null:
            var ev := InputEventKey.new()
            ev.keycode = KEY_ESCAPE
            ev.physical_keycode = KEY_ESCAPE
            ev.pressed = true
            catcher._unhandled_key_input(ev))

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "dismissed")
    assert_eq(handler.feature_calls().size(), 0)
    assert_false(PlayloopFeedbackFormScript.is_open())


func test_form_is_centered_with_capped_width() -> void:
    var handler := MockHandlerScript.returns_json("{}")
    var client := _new_client(handler)
    var parent := _new_parent()

    var found := {"panel": null}
    _drive_once(func() -> void:
        found["panel"] = _find_first_panel(parent)
        _press(parent, "Cancel"))

    var result = await client.feedback_form.open({
        "form_id": "ff_xyz",
        "session_id": "sess_1",
        "parent": parent,
        "fields": _SHORT_TEXT_FIELD,
    })

    assert_str_eq(result["outcome"], "dismissed")
    var panel := found["panel"] as PanelContainer
    assert_not_null(panel)
    # Modest card: capped at 520, never collapses below the 280 floor.
    assert_true(panel.custom_minimum_size.x <= 520.0)
    assert_true(panel.custom_minimum_size.x >= 280.0)
    # Centered via a CenterContainer rather than hard positioning.
    assert_true(panel.get_parent() is CenterContainer)
