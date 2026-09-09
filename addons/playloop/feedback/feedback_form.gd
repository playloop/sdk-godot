class_name PlayloopFeedbackForm
extends RefCounted

# Programmatic Control-node default form for Player Feedback.
#
# Builds a CanvasLayer + Panel + VBoxContainer at runtime, awaits the
# player's answers, and submits through PlayloopFeedbackApi. No .tscn
# scene to wire up so the addon ships as pure GDScript.
#
# Lifetime: the form parents itself to the Node you pass in (typically
# the caller's `self` or `get_tree().root`). It cleans up the
# CanvasLayer when the player resolves the form. A single-overlay guard
# (see is_open()) rejects a second concurrent open() so the backdrops
# can't stack and fight for input focus.
#
# Outcome shape (Dictionary):
#   { outcome: "submitted", result: <api response>, response_ids: [...] }
#   { outcome: "dismissed" }
#   { outcome: "failed", error: PlayloopError }

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const PlayloopFeedbackApiScript = preload("res://addons/playloop/feedback/feedback_api.gd")
const PlayloopBrandingLogoScript = preload("res://addons/playloop/feedback/branding_logo.gd")

# The "Powered by Playloop" badge opens this when tapped.
const BRANDING_URL := "https://playloop.gg"

# Single-overlay guard, shared across every PlayloopFeedbackForm
# instance: a live form owns a top CanvasLayer plus a backdrop that
# captures input, so two open forms would stack and fight for focus.
# Claimed in open() once the args validate; released when the overlay
# is freed. Read via is_open() to gate gameplay input (polled mouse /
# raycasts bypass the backdrop) while the player is answering.
static var _is_open: bool = false


# True while a default form is on screen. Game code that reads input by
# polling rather than through the UI can check this to pause gameplay
# input while the player answers.
static func is_open() -> bool:
    return _is_open

# Default theme. Pass `theme_overrides` to open() to override any key.
const DEFAULT_THEME := {
    "backdrop_color": Color(0, 0, 0, 0.65),
    "panel_color": Color(0.09, 0.10, 0.12, 1),
    "border_color": Color(0.20, 0.21, 0.24, 1),
    "heading_color": Color(1, 1, 1, 1),
    "label_color": Color(0.85, 0.85, 0.88, 1),
    "input_bg_color": Color(0.13, 0.14, 0.16, 1),
    "input_text_color": Color(1, 1, 1, 1),
    "accent_color": Color(0.40, 0.62, 1, 1),
    "button_primary_bg": Color(0.40, 0.62, 1, 1),
    "button_primary_text": Color(1, 1, 1, 1),
    "button_secondary_bg": Color(0.16, 0.17, 0.20, 1),
    "button_secondary_text": Color(0.85, 0.85, 0.88, 1),
    "error_color": Color(0.95, 0.42, 0.40, 1),
    "title": "Feedback",
}

var _api
# Event-config store (optional). Read at build time for the server-
# resolved show_branding flag. Null in logic-only / test setups, which
# default the badge to shown.
var _event_config = null


func _init(api, event_config = null) -> void:
    _api = api
    _event_config = event_config


# Wire the event-config store after construction (the client builds the
# form before the store in configure()). Lets the badge read the
# server-resolved show_branding flag.
func set_event_config(event_config) -> void:
    _event_config = event_config


# Open the default Control-node feedback form. Resolves when the player
# submits or cancels.
#
# options:
#   form_id (required):          String, e.g. "ff_xyz_from_dashboard"
#   session_id (optional*):      String. The launch's session id.
#   session_id_provider (opt*):  Callable returning the session id as a
#                                String. Resolved at SUBMIT time, not at
#                                open time, so you can prompt before the
#                                first telemetry flush has minted the id
#                                (current_session_id() is empty until
#                                then). Use this for an early prompt.
#   parent (required):           Node to attach the CanvasLayer to
#                                (typically `self` or `get_tree().root`)
#   fields (optional):           Array[Dictionary] of field definitions
#                                (see PlayloopFeedbackApi.default_fields()
#                                for the shape). Defaults to the SDK starter.
#   theme_overrides (optional):  Dictionary keyed by DEFAULT_THEME keys.
#
# *Provide exactly one of session_id / session_id_provider. A dismissed
#  form needs no session at all; the id is only required to submit.
#
# Returns a result Dictionary (see top-of-file shapes).
func open(options: Dictionary) -> Dictionary:
    var form_id: String = options.get("form_id", "")
    if form_id == "":
        return {"outcome": "failed", "error": PlayloopErrorScript.new("form_id is required.", 0, null)}

    var session_id: String = options.get("session_id", "")
    var session_id_provider: Variant = options.get("session_id_provider", null)
    if session_id == "" and not (session_id_provider is Callable):
        return {"outcome": "failed", "error": PlayloopErrorScript.new(
            "session_id or session_id_provider is required.", 0, null)}

    var parent: Variant = options.get("parent", null)
    if not (parent is Node):
        return {"outcome": "failed", "error": PlayloopErrorScript.new("parent must be a Node.", 0, null)}

    var fields_raw: Variant = options.get("fields", null)
    var fields: Array = fields_raw if fields_raw is Array else PlayloopFeedbackApiScript.default_fields()
    if fields.is_empty():
        return {"outcome": "failed", "error": PlayloopErrorScript.new("fields must contain at least one entry.", 0, null)}

    # Claim the single-overlay guard now that the args are valid. A
    # concurrent open() fails fast instead of stacking a second backdrop.
    if _is_open:
        return {"outcome": "failed", "error": PlayloopErrorScript.new(
            "A feedback form is already open.", 0, null)}
    _is_open = true

    var theme: Dictionary = DEFAULT_THEME.duplicate()
    if options.get("theme_overrides", null) is Dictionary:
        theme.merge(options["theme_overrides"], true)

    var build_result := _build_form(fields, theme, parent)
    var canvas_layer: CanvasLayer = build_result["canvas_layer"]
    var submit_button: Button = build_result["submit_button"]
    var widgets: Array = build_result["widgets"]

    var asked_at_sec: int = int(Time.get_unix_time_from_system())

    # Any of these dismiss the form (resolve as cancel): the Cancel
    # button, the top-right close (x), and the Escape key.
    var cancel_signals: Array = [
        build_result["cancel_button"].pressed,
        build_result["close_button"].pressed,
        build_result["escape_catcher"].escaped,
    ]
    var outcome_dict: Dictionary = await _await_player_choice(
        submit_button, cancel_signals, fields, widgets, theme)

    canvas_layer.queue_free()
    # The overlay is gone. Release the single-overlay guard so the next
    # open() can proceed while this submission's HTTP call is in flight.
    _is_open = false

    if outcome_dict["outcome"] == "dismissed":
        return {"outcome": "dismissed"}

    # Resolve the session id now, after the player answered. The provider
    # form lets the prompt open before the first telemetry flush has
    # minted a session id; we read it at submit time instead of open
    # time. Fail soft if there is still no session rather than
    # attributing the submission to a blank id.
    var resolved_session_id: String = session_id
    if session_id_provider is Callable:
        var provided: Variant = (session_id_provider as Callable).call()
        resolved_session_id = String(provided) if provided != null else ""
    if resolved_session_id == "":
        return {"outcome": "failed", "error": PlayloopErrorScript.new(
            "No active session yet. Feedback can't be attributed until the "
            + "telemetry session has started (its id is minted on the first flush).",
            0, null)}

    # Submit phase. Failures here are server-side rejects (rate limit,
    # auth, unknown form, etc.); the form already validated required
    # fields before letting submit resolve.
    var api_result: Variant = await _api.submit({
        "form_id": form_id,
        "session_id": resolved_session_id,
        "responses": outcome_dict["responses"],
        "asked_at_sec": asked_at_sec,
        "answered_at_sec": int(Time.get_unix_time_from_system()),
    })

    if api_result is PlayloopErrorScript:
        return {"outcome": "failed", "error": api_result}

    return {
        "outcome": "submitted",
        "result": api_result,
        "response_ids": (api_result as Dictionary).get("responseIds", []),
    }


# Wait for Send or any dismiss source (Cancel / close / Escape). Send
# re-validates required fields and rejects (keeps the form open) when any
# required field is empty.
func _await_player_choice(
    submit_button: Button,
    cancel_signals: Array,
    fields: Array,
    widgets: Array,
    theme: Dictionary) -> Dictionary:
    while true:
        var which: int = await _race_buttons(submit_button, cancel_signals)
        if which == 1:
            return {"outcome": "dismissed"}

        # which == 0 → Send. Read each widget, mark missing requireds.
        var responses: Array[Dictionary] = []
        var has_missing := false
        for i in widgets.size():
            var field: Dictionary = fields[i]
            var widget: Dictionary = widgets[i]
            var value: String = String(widget["read"].call())
            var is_required: bool = bool(field.get("required", false))
            if is_required and value == "":
                widget["set_error"].call(true)
                has_missing = true
            else:
                widget["set_error"].call(false)
                if value != "":
                    responses.append({"field_id": field["id"], "value": value})
        if has_missing:
            # Keep the form open; let the player fill in the gap.
            continue
        if responses.is_empty():
            # Every field empty: treat like a cancel so we don't 400
            # the server with no_responses.
            return {"outcome": "dismissed"}
        return {"outcome": "submitted", "responses": responses}
    # Unreachable; satisfy GDScript's flow analyser.
    return {"outcome": "dismissed"}


# Race the submit signal against any number of dismiss signals. Returns
# the index (0 = submit, 1 = dismiss). GDScript's `await` only handles
# one signal, so we rebroadcast them all through a shared awaiter.
func _race_buttons(submit_button: Button, cancel_signals: Array) -> int:
    var awaiter := _ButtonAwaiter.new()
    submit_button.pressed.connect(awaiter.on_submit)
    for sig in cancel_signals:
        (sig as Signal).connect(awaiter.on_cancel)
    var index: int = await awaiter.resolved
    if submit_button.pressed.is_connected(awaiter.on_submit):
        submit_button.pressed.disconnect(awaiter.on_submit)
    for sig in cancel_signals:
        if (sig as Signal).is_connected(awaiter.on_cancel):
            (sig as Signal).disconnect(awaiter.on_cancel)
    return index


# ---- form construction ------------------------------------------------

func _build_form(fields: Array, theme: Dictionary, parent: Node) -> Dictionary:
    var canvas_layer := CanvasLayer.new()
    canvas_layer.name = "PlayloopFeedbackForm"
    # Top-most so the form sits above the game's own UI without the
    # caller having to fiddle with their CanvasLayer order.
    canvas_layer.layer = 128
    parent.add_child(canvas_layer)

    var backdrop := ColorRect.new()
    backdrop.color = theme["backdrop_color"]
    backdrop.anchor_right = 1.0
    backdrop.anchor_bottom = 1.0
    backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
    canvas_layer.add_child(backdrop)

    # Escape dismisses the form. A full-rect, mouse-transparent Control
    # catches the `ui_cancel` action so it works regardless of the
    # project's input-map customizations and input backend.
    var escape_catcher := _EscapeCatcher.new()
    canvas_layer.add_child(escape_catcher)

    # Center the card at any viewport size instead of hard-positioning it,
    # and cap its width so it stays a modest card on large displays while
    # shrinking to fit narrow ones. Reads the viewport in GUI space, so it
    # honors the project's content-scale.
    var center := CenterContainer.new()
    center.set_anchors_preset(Control.PRESET_FULL_RECT)
    center.mouse_filter = Control.MOUSE_FILTER_PASS
    canvas_layer.add_child(center)

    var viewport_width := 1280.0
    var vp := canvas_layer.get_viewport()
    if vp != null:
        viewport_width = vp.get_visible_rect().size.x
    var card_width := minf(520.0, maxf(280.0, viewport_width - 48.0))

    var panel := PanelContainer.new()
    panel.custom_minimum_size = Vector2(card_width, 0)
    var panel_style := StyleBoxFlat.new()
    panel_style.bg_color = theme["panel_color"]
    panel_style.border_width_left = 1
    panel_style.border_width_top = 1
    panel_style.border_width_right = 1
    panel_style.border_width_bottom = 1
    panel_style.border_color = theme["border_color"]
    panel_style.corner_radius_top_left = 6
    panel_style.corner_radius_top_right = 6
    panel_style.corner_radius_bottom_left = 6
    panel_style.corner_radius_bottom_right = 6
    panel_style.content_margin_left = 24
    panel_style.content_margin_right = 24
    panel_style.content_margin_top = 20
    panel_style.content_margin_bottom = 20
    panel.add_theme_stylebox_override("panel", panel_style)
    center.add_child(panel)

    var vbox := VBoxContainer.new()
    vbox.add_theme_constant_override("separation", 14)
    panel.add_child(vbox)

    # Close (x) row, top-right of the card. Dismisses identically to Cancel.
    var close_row := HBoxContainer.new()
    close_row.alignment = BoxContainer.ALIGNMENT_END
    vbox.add_child(close_row)
    var close_button := _make_close_button(theme)
    close_row.add_child(close_button)

    var title: String = String(theme.get("title", ""))
    if title != "":
        var heading := Label.new()
        heading.text = title
        heading.add_theme_color_override("font_color", theme["heading_color"])
        heading.add_theme_font_size_override("font_size", 20)
        vbox.add_child(heading)

    var widgets: Array = []
    for field in fields:
        if not (field is Dictionary):
            continue
        var field_dict: Dictionary = field
        var label_node := Label.new()
        label_node.text = String(field_dict.get("label", ""))
        label_node.add_theme_color_override("font_color", theme["label_color"])
        label_node.add_theme_font_size_override("font_size", 14)
        label_node.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        vbox.add_child(label_node)

        var help_text := String(field_dict.get("help_text", field_dict.get("helpText", "")))
        if help_text != "":
            var help_node := Label.new()
            help_node.text = help_text
            var help_color: Color = theme["label_color"]
            help_color.a = 0.7
            help_node.add_theme_color_override("font_color", help_color)
            help_node.add_theme_font_size_override("font_size", 12)
            help_node.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
            vbox.add_child(help_node)

        var widget := _build_widget(vbox, field_dict, theme)
        widgets.append(widget)

    # Button row: Cancel + Send.
    var button_row := HBoxContainer.new()
    button_row.alignment = BoxContainer.ALIGNMENT_END
    button_row.add_theme_constant_override("separation", 10)
    vbox.add_child(button_row)

    var cancel_button := _make_button("Cancel",
        theme["button_secondary_bg"], theme["button_secondary_text"])
    button_row.add_child(cancel_button)

    var submit_button := _make_button("Send",
        theme["button_primary_bg"], theme["button_primary_text"])
    button_row.add_child(submit_button)

    # "Powered by Playloop" footer mark, last so it sits at the bottom.
    # Shown unless the studio (on a paid plan) turned it off server-side;
    # defaults to shown when the event-config hasn't loaded or isn't wired.
    if _show_branding():
        _add_branding_badge(vbox, theme)

    return {
        "canvas_layer": canvas_layer,
        "submit_button": submit_button,
        "cancel_button": cancel_button,
        "close_button": close_button,
        "escape_catcher": escape_catcher,
        "widgets": widgets,
    }


# Resolve the server-side branding flag. Defaults to shown (true) when no
# event-config store is wired or it hasn't fetched yet.
func _show_branding() -> bool:
    if _event_config == null:
        return true
    var settings: Dictionary = _event_config.game_settings()
    return bool(settings.get("show_branding", true))


# Render a muted, clickable "[logo] Powered by Playloop" footer that opens
# playloop.gg. The logo + text share one hit area (a flat Button with both
# an icon and text), mirroring the other engine SDKs.
func _add_branding_badge(parent: VBoxContainer, theme: Dictionary) -> void:
    var badge := Button.new()
    badge.name = "PlayloopBrandingBadge"
    badge.flat = true
    badge.focus_mode = Control.FOCUS_NONE
    badge.text = "Powered by Playloop"
    badge.tooltip_text = BRANDING_URL
    badge.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
    badge.size_flags_horizontal = Control.SIZE_SHRINK_CENTER

    var logo := PlayloopBrandingLogoScript.texture()
    if logo != null:
        badge.icon = logo
        badge.add_theme_constant_override("icon_max_width", 14)
        badge.add_theme_constant_override("h_separation", 6)

    badge.add_theme_font_size_override("font_size", 12)
    var muted: Color = theme["label_color"]
    muted.a = 0.6
    badge.add_theme_color_override("font_color", muted)
    badge.add_theme_color_override("font_hover_color", theme["label_color"])
    badge.add_theme_color_override("font_pressed_color", theme["label_color"])

    # Flat, background-free in every state so it reads as a footer, not a button.
    var empty := StyleBoxEmpty.new()
    badge.add_theme_stylebox_override("normal", empty)
    badge.add_theme_stylebox_override("hover", empty)
    badge.add_theme_stylebox_override("pressed", empty)
    badge.add_theme_stylebox_override("focus", empty)

    badge.pressed.connect(func() -> void: OS.shell_open(BRANDING_URL))
    parent.add_child(badge)


func _build_widget(parent: VBoxContainer, field: Dictionary, theme: Dictionary) -> Dictionary:
    var kind: String = String(field.get("kind", PlayloopFeedbackApiScript.FIELD_KIND_SHORT_TEXT))
    match kind:
        PlayloopFeedbackApiScript.FIELD_KIND_RATING_1_5:
            return _build_rating(parent, theme)
        PlayloopFeedbackApiScript.FIELD_KIND_YES_NO:
            return _build_yes_no(parent, theme)
        PlayloopFeedbackApiScript.FIELD_KIND_LONG_TEXT:
            return _build_text(parent, field, theme, true)
        _:
            return _build_text(parent, field, theme, false)


func _build_rating(parent: VBoxContainer, theme: Dictionary) -> Dictionary:
    var row := HBoxContainer.new()
    row.add_theme_constant_override("separation", 8)
    parent.add_child(row)

    var state := {"value": 0, "buttons": []}
    for i in 5:
        var n := i + 1
        var btn := Button.new()
        btn.text = str(n)
        btn.custom_minimum_size = Vector2(0, 36)
        btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _set_button_colors(btn, theme["input_bg_color"], theme["input_text_color"])
        btn.pressed.connect(func() -> void:
            state["value"] = n
            for j in state["buttons"].size():
                var b: Button = state["buttons"][j]
                var bg: Color = theme["accent_color"] if j < n else theme["input_bg_color"]
                _set_button_colors(b, bg, theme["input_text_color"])
        )
        row.add_child(btn)
        (state["buttons"] as Array).append(btn)

    return {
        "read": func() -> String:
            return str(state["value"]) if state["value"] > 0 else "",
        "set_error": func(show: bool) -> void:
            # Mirror the rating row with an error tint on the first
            # cell when required + empty.
            if (state["buttons"] as Array).is_empty():
                return
            var first: Button = state["buttons"][0]
            var bg: Color = theme["error_color"] if show and state["value"] == 0 else theme["input_bg_color"]
            _set_button_colors(first, bg, theme["input_text_color"]),
    }


func _build_yes_no(parent: VBoxContainer, theme: Dictionary) -> Dictionary:
    var row := HBoxContainer.new()
    row.add_theme_constant_override("separation", 8)
    parent.add_child(row)

    var state := {"value": "", "yes": null, "no": null}
    var yes_btn := Button.new()
    yes_btn.text = "Yes"
    yes_btn.custom_minimum_size = Vector2(0, 36)
    yes_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _set_button_colors(yes_btn, theme["input_bg_color"], theme["input_text_color"])
    row.add_child(yes_btn)

    var no_btn := Button.new()
    no_btn.text = "No"
    no_btn.custom_minimum_size = Vector2(0, 36)
    no_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _set_button_colors(no_btn, theme["input_bg_color"], theme["input_text_color"])
    row.add_child(no_btn)

    state["yes"] = yes_btn
    state["no"] = no_btn

    yes_btn.pressed.connect(func() -> void:
        state["value"] = "yes"
        _set_button_colors(yes_btn, theme["accent_color"], theme["input_text_color"])
        _set_button_colors(no_btn, theme["input_bg_color"], theme["input_text_color"])
    )
    no_btn.pressed.connect(func() -> void:
        state["value"] = "no"
        _set_button_colors(no_btn, theme["accent_color"], theme["input_text_color"])
        _set_button_colors(yes_btn, theme["input_bg_color"], theme["input_text_color"])
    )

    return {
        "read": func() -> String:
            return String(state["value"]),
        "set_error": func(show: bool) -> void:
            if state["value"] != "":
                return
            var bg: Color = theme["error_color"] if show else theme["input_bg_color"]
            _set_button_colors(yes_btn, bg, theme["input_text_color"])
            _set_button_colors(no_btn, bg, theme["input_text_color"]),
    }


func _build_text(parent: VBoxContainer, field: Dictionary, theme: Dictionary, multiline: bool) -> Dictionary:
    var placeholder: String = String(field.get("placeholder", ""))
    var input: Node = null

    if multiline:
        var area := TextEdit.new()
        area.custom_minimum_size = Vector2(0, 88)
        area.placeholder_text = placeholder
        area.add_theme_color_override("font_color", theme["input_text_color"])
        var sb := StyleBoxFlat.new()
        sb.bg_color = theme["input_bg_color"]
        sb.content_margin_left = 8
        sb.content_margin_right = 8
        sb.content_margin_top = 6
        sb.content_margin_bottom = 6
        area.add_theme_stylebox_override("normal", sb)
        parent.add_child(area)
        input = area
    else:
        var line := LineEdit.new()
        line.placeholder_text = placeholder
        line.custom_minimum_size = Vector2(0, 36)
        line.add_theme_color_override("font_color", theme["input_text_color"])
        var sb_line := StyleBoxFlat.new()
        sb_line.bg_color = theme["input_bg_color"]
        sb_line.content_margin_left = 10
        sb_line.content_margin_right = 10
        sb_line.content_margin_top = 6
        sb_line.content_margin_bottom = 6
        line.add_theme_stylebox_override("normal", sb_line)
        parent.add_child(line)
        input = line

    return {
        "read": func() -> String:
            if input is LineEdit:
                return (input as LineEdit).text
            if input is TextEdit:
                return (input as TextEdit).text
            return "",
        "set_error": func(show: bool) -> void:
            var sb_target := StyleBoxFlat.new()
            sb_target.bg_color = theme["error_color"] if show else theme["input_bg_color"]
            sb_target.content_margin_left = 8 if multiline else 10
            sb_target.content_margin_right = 8 if multiline else 10
            sb_target.content_margin_top = 6
            sb_target.content_margin_bottom = 6
            sb_target.bg_color.a = 0.25 if show else 1.0
            if input is LineEdit or input is TextEdit:
                (input as Control).add_theme_stylebox_override("normal", sb_target),
    }


func _make_button(text: String, bg: Color, fg: Color) -> Button:
    var btn := Button.new()
    btn.text = text
    btn.custom_minimum_size = Vector2(100, 36)
    _set_button_colors(btn, bg, fg)
    return btn


# The top-right close (x): a flat, background-free button that dismisses
# the form, identical to Cancel.
func _make_close_button(theme: Dictionary) -> Button:
    var btn := Button.new()
    btn.name = "PlayloopFeedbackClose"
    btn.text = "×"
    btn.flat = true
    btn.focus_mode = Control.FOCUS_NONE
    btn.custom_minimum_size = Vector2(28, 28)
    btn.tooltip_text = "Close"
    btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
    btn.add_theme_font_size_override("font_size", 20)
    var muted: Color = theme["label_color"]
    muted.a = 0.7
    btn.add_theme_color_override("font_color", muted)
    btn.add_theme_color_override("font_hover_color", theme["label_color"])
    btn.add_theme_color_override("font_pressed_color", theme["label_color"])
    var empty := StyleBoxEmpty.new()
    btn.add_theme_stylebox_override("normal", empty)
    btn.add_theme_stylebox_override("hover", empty)
    btn.add_theme_stylebox_override("pressed", empty)
    btn.add_theme_stylebox_override("focus", empty)
    return btn


func _set_button_colors(btn: Button, bg: Color, fg: Color) -> void:
    var sb_normal := StyleBoxFlat.new()
    sb_normal.bg_color = bg
    sb_normal.corner_radius_top_left = 4
    sb_normal.corner_radius_top_right = 4
    sb_normal.corner_radius_bottom_left = 4
    sb_normal.corner_radius_bottom_right = 4
    sb_normal.content_margin_left = 12
    sb_normal.content_margin_right = 12
    btn.add_theme_stylebox_override("normal", sb_normal)
    btn.add_theme_stylebox_override("hover", sb_normal)
    btn.add_theme_stylebox_override("pressed", sb_normal)
    btn.add_theme_color_override("font_color", fg)
    btn.add_theme_color_override("font_hover_color", fg)
    btn.add_theme_color_override("font_pressed_color", fg)


# Inner helper class. GDScript doesn't have built-in await-race, so we
# multiplex the submit signal and the dismiss signals through one shared
# signal.
class _ButtonAwaiter:
    extends RefCounted
    signal resolved(index: int)

    func on_submit() -> void:
        resolved.emit(0)

    func on_cancel() -> void:
        resolved.emit(1)


# Full-rect, mouse-transparent Control that turns the `ui_cancel` action
# (Escape by default) into an `escaped` signal. Lives on the form's
# CanvasLayer so it only listens while the form is open. Using
# _unhandled_key_input keeps it out of the way of text fields that are
# actively consuming key input.
class _EscapeCatcher:
    extends Control
    signal escaped

    func _ready() -> void:
        set_anchors_preset(Control.PRESET_FULL_RECT)
        mouse_filter = Control.MOUSE_FILTER_IGNORE

    func _unhandled_key_input(event: InputEvent) -> void:
        if event.is_action_pressed("ui_cancel"):
            escaped.emit()
            accept_event()
