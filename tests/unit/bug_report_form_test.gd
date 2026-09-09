extends "res://tests/support/test_suite.gd"

# Player Bug Reports: default Control-node form (Godot).
#
# Exercises PlayloopBugReportForm.open(): argument validation, the
# single-overlay concurrent-open guard, required-field re-validation, the
# severity selector, the submit / dismiss flows, and the branding badge. The
# form is async (awaits the player's button press), so each driving test
# connects a one-shot process_frame callback that fires once the form has built
# and suspended, fills fields + presses a button, then awaits the open() result.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopBugReportFormScript = preload("res://addons/playloop/bug_reports/bug_report_form.gd")
const PlayloopBrandingLogoScript = preload("res://addons/playloop/feedback/branding_logo.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")

const _OK_BODY := '{"ok":true,"bugReportId":"br_abc","routingStatus":"pending"}'


# Stub event-config store exposing only game_settings(), so a test can force the
# show_branding flag without a live fetch.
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
        "environment": "demo",
    })
    return client


func _new_parent() -> Node:
    var parent := Node.new()
    Engine.get_main_loop().root.add_child(parent)
    _parents.append(parent)
    return parent


func after_each() -> void:
    # Release the shared static guard so a test that leaves a form open (or a
    # failed assertion) can't bleed into the next test.
    PlayloopBugReportFormScript._is_open = false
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


func _collect_text_edits(node: Node, out: Array) -> void:
    for child in node.get_children():
        if child is TextEdit:
            out.append(child)
        _collect_text_edits(child, out)


func _press(parent: Node, label: String) -> bool:
    var buttons: Array = []
    _collect_buttons(parent, buttons)
    for b in buttons:
        if (b as Button).text == label:
            (b as Button).pressed.emit()
            return true
    return false


func _fill_title(parent: Node, value: String) -> void:
    var lines: Array = []
    _collect_line_edits(parent, lines)
    if not lines.is_empty():
        (lines[0] as LineEdit).text = value


func _fill_description(parent: Node, value: String) -> void:
    var areas: Array = []
    _collect_text_edits(parent, areas)
    if not areas.is_empty():
        (areas[0] as TextEdit).text = value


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
    var canvas := _find_named(parent, "PlayloopBugReportForm")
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


func _bug_body(handler) -> Dictionary:
    var call: Dictionary = handler.first_call_to("/api/telemetry/bug-report")
    return JSON.parse_string(call["json_body"].get_string_from_utf8())


# ─────────────────────────── validation ───────────────────────────

func test_open_requires_parent_node() -> void:
    var client := _new_client(MockHandlerScript.returns_json(_OK_BODY, 201))
    var result = await client.bug_report_form.open({})
    assert_str_eq(result["outcome"], "failed")
    assert_contains(result["error"].message, "parent must be a Node")


# ─────────────────────────── submit flow ───────────────────────────

func test_submit_flow_posts_report_with_default_severity() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void:
        _fill_title(parent, "Fell through the floor")
        _fill_description(parent, "Dropped out of the world near the boss gate.")
        _press(parent, "Send report"))

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "submitted")
    assert_true(result["result"]["ok"])
    assert_str_eq(result["result"]["bug_report_id"], "br_abc")
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 1)

    var body := _bug_body(handler)
    assert_str_eq(body["title"], "Fell through the floor")
    assert_str_eq(body["description"], "Dropped out of the world near the boss gate.")
    assert_str_eq(body["severity"], "medium")
    # Guard released once the overlay was freed.
    assert_false(PlayloopBugReportFormScript.is_open())


func test_severity_selection_is_sent() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void:
        _fill_title(parent, "Crash on load")
        _fill_description(parent, "Hard lock at the title screen.")
        _press(parent, "Critical")
        _press(parent, "Send report"))

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "submitted")
    assert_str_eq(_bug_body(handler)["severity"], "critical")


func test_missing_required_fields_keeps_form_open() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var parent := _new_parent()

    var sink := {"done": false, "result": null}
    _run_open(client.bug_report_form, {"parent": parent}, sink)

    await _frames(2)
    # Press Send with empty title + description: the form re-validates, marks the
    # gaps, and stays open. No network call is made.
    _press(parent, "Send report")
    await _frames(2)
    assert_true(PlayloopBugReportFormScript.is_open())
    assert_false(sink["done"])
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 0)

    # Now fill both + send: it submits and resolves.
    _fill_title(parent, "t")
    _fill_description(parent, "d")
    _press(parent, "Send report")
    for _i in 50:
        if sink["done"]:
            break
        await _tree().process_frame
    assert_true(sink["done"])
    assert_str_eq(sink["result"]["outcome"], "submitted")
    assert_false(PlayloopBugReportFormScript.is_open())


func test_cancel_dismisses_and_releases_guard() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void: _press(parent, "Cancel"))

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "dismissed")
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 0)
    assert_false(PlayloopBugReportFormScript.is_open())


# ─────────────────────────── concurrent-open guard ───────────────────────────

func test_concurrent_open_is_rejected() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var parent := _new_parent()

    var sink := {"done": false, "result": null}
    _run_open(client.bug_report_form, {"parent": parent}, sink)

    await _frames(2)
    assert_true(PlayloopBugReportFormScript.is_open())

    var second = await client.bug_report_form.open({"parent": parent})
    assert_str_eq(second["outcome"], "failed")
    assert_contains(second["error"].message, "already open")

    _press(parent, "Cancel")
    for _i in 50:
        if sink["done"]:
            break
        await _tree().process_frame
    assert_true(sink["done"])
    assert_str_eq(sink["result"]["outcome"], "dismissed")
    assert_false(PlayloopBugReportFormScript.is_open())


# ─────────────────────────── failed submit ───────────────────────────

func test_server_error_surfaces_failed_outcome() -> void:
    var handler := MockHandlerScript.returns_json('{"error":"rate limited"}', 429)
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void:
        _fill_title(parent, "t")
        _fill_description(parent, "d")
        _press(parent, "Send report"))

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "failed")
    assert_is_error(result["error"])
    assert_error_status(result["error"], 429)
    assert_false(PlayloopBugReportFormScript.is_open())


# ─────────────────────────── branding badge ───────────────────────────

func test_branding_badge_shown_by_default() -> void:
    var client := _new_client(MockHandlerScript.returns_json(_OK_BODY, 201))
    var parent := _new_parent()

    var found := {"badge": null}
    _drive_once(func() -> void:
        found["badge"] = _find_named(parent, "PlayloopBrandingBadge")
        _press(parent, "Cancel"))

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "dismissed")
    assert_not_null(found["badge"])
    assert_str_eq((found["badge"] as Button).text, "Powered by Playloop")


func test_branding_badge_hidden_when_show_branding_false() -> void:
    var client := _new_client(MockHandlerScript.returns_json(_OK_BODY, 201))
    var parent := _new_parent()
    client.bug_report_form.set_event_config(_StubEventConfig.new(false))

    var found := {"badge": "sentinel"}
    _drive_once(func() -> void:
        found["badge"] = _find_named(parent, "PlayloopBrandingBadge")
        _press(parent, "Cancel"))

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "dismissed")
    assert_null(found["badge"])


# ─────────────────────────── close / escape / sizing ───────────────────────────

func test_close_button_dismisses() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void:
        var close := _find_named(parent, "PlayloopBugReportClose")
        if close != null:
            (close as Button).pressed.emit())

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "dismissed")
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 0)
    assert_false(PlayloopBugReportFormScript.is_open())


func test_escape_dismisses() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var parent := _new_parent()

    _drive_once(func() -> void:
        var catcher := _find_escape_catcher(parent)
        if catcher != null:
            var ev := InputEventKey.new()
            ev.keycode = KEY_ESCAPE
            ev.physical_keycode = KEY_ESCAPE
            ev.pressed = true
            catcher._unhandled_key_input(ev))

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "dismissed")
    assert_eq(handler.calls_to("/api/telemetry/bug-report").size(), 0)
    assert_false(PlayloopBugReportFormScript.is_open())


func test_form_is_centered_with_capped_width() -> void:
    var handler := MockHandlerScript.returns_json(_OK_BODY, 201)
    var client := _new_client(handler)
    var parent := _new_parent()

    var found := {"panel": null}
    _drive_once(func() -> void:
        found["panel"] = _find_first_panel(parent)
        _press(parent, "Cancel"))

    var result = await client.bug_report_form.open({"parent": parent})

    assert_str_eq(result["outcome"], "dismissed")
    var panel := found["panel"] as PanelContainer
    assert_not_null(panel)
    assert_true(panel.custom_minimum_size.x <= 520.0)
    assert_true(panel.custom_minimum_size.x >= 280.0)
    assert_true(panel.get_parent() is CenterContainer)
