@tool
extends Window

# Settings + connection-status window opened via
# `Project > Tools > Playloop > Settings…`. Mirrors the Unity SDK's
# Settings/Status panel:
#
#   - status pill (Not configured / Verifying / Connected / Invalid /
#     Scope mismatch / Game not found),
#   - "Verify Connection" button (authenticated GET /api/telemetry/resolve),
#   - editable PlayloopSettings.tres values (api_key, base_url, env,
#     heartbeat, telemetry buffers, retry policy),
#   - asset bootstrap CTA when no resource exists,
#   - quick links to dashboard, docs, repo.
#
# The window EDITS the active PlayloopSettings resource directly and
# persists via `playloop_settings_loader.gd` → ResourceSaver. There is
# no Save button; edits autosave on focus_exit / toggle change. We
# also push `last_verified_at` into EditorSettings (keyed by api_key
# prefix + slug) so the relative-time label survives editor restarts.

const PlayloopSettingsScript = preload("res://addons/playloop/PlayloopSettings.gd")
const PlayloopSettingsLoaderScript = preload("res://addons/playloop/editor/playloop_settings_loader.gd")
const PlayloopPathsScript = preload("res://addons/playloop/editor/playloop_paths.gd")
const PlayloopBrandingWordmarkScript = preload("res://addons/playloop/editor/branding_wordmark.gd")

# Status pill states. The string is the user-visible label; the color
# is applied via theme override on the pill label.
const STATUS_NOT_CONFIGURED := "not_configured"
const STATUS_VERIFYING := "verifying"
const STATUS_CONNECTED := "connected"
const STATUS_INVALID_KEY := "invalid_key"
const STATUS_SCOPE_MISMATCH := "scope_mismatch"
const STATUS_NOT_FOUND := "not_found"
const STATUS_NETWORK_ERROR := "network_error"

const _SETTING_LAST_VERIFIED_PREFIX := "playloop/editor/last_verified/"

# --- Visual theme (matches the Playloop feedback form palette) -------
const _WINDOW_BG := Color(0.071, 0.078, 0.094)
const _CARD_BG := Color(0.094, 0.102, 0.122)
const _INPUT_BG := Color(0.129, 0.137, 0.161)
const _BORDER := Color(0.20, 0.21, 0.24)
const _ACCENT := Color(0.40, 0.62, 1.0)
const _ACCENT_HOVER := Color(0.48, 0.69, 1.0)
const _TEXT := Color(0.85, 0.85, 0.88)
const _MUTED := Color(0.55, 0.57, 0.62)
const _SECONDARY_BG := Color(0.16, 0.17, 0.20)
const _SECONDARY_HOVER := Color(0.21, 0.22, 0.26)
const _LABEL_W := 150

static func _rounded(bg: Color, radius: int = 6, border_col: Color = Color(0, 0, 0, 0), border_w: int = 0, pad: int = 9) -> StyleBoxFlat:
    var sb := StyleBoxFlat.new()
    sb.bg_color = bg
    sb.set_corner_radius_all(radius)
    sb.content_margin_left = pad + 2
    sb.content_margin_right = pad + 2
    sb.content_margin_top = pad
    sb.content_margin_bottom = pad
    if border_w > 0:
        sb.set_border_width_all(border_w)
        sb.border_color = border_col
    return sb

func _style_line_edit(le: LineEdit) -> void:
    le.add_theme_stylebox_override("normal", _rounded(_INPUT_BG, 6, _BORDER, 1, 8))
    le.add_theme_stylebox_override("focus", _rounded(_INPUT_BG, 6, _ACCENT, 1, 8))
    le.add_theme_color_override("font_color", _TEXT)
    le.add_theme_color_override("font_placeholder_color", _MUTED)
    le.add_theme_font_size_override("font_size", 13)
    le.custom_minimum_size = Vector2(0, 30)

func _style_field_label(l: Label) -> void:
    l.add_theme_color_override("font_color", _TEXT)
    l.add_theme_font_size_override("font_size", 13)
    l.custom_minimum_size = Vector2(_LABEL_W, 0)
    l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER

func _style_button(btn: Button, primary: bool) -> void:
    var bg := _ACCENT if primary else _SECONDARY_BG
    var hover := _ACCENT_HOVER if primary else _SECONDARY_HOVER
    btn.add_theme_stylebox_override("normal", _rounded(bg, 6, _BORDER if not primary else Color(0, 0, 0, 0), 1 if not primary else 0, 8))
    btn.add_theme_stylebox_override("hover", _rounded(hover, 6, _BORDER if not primary else Color(0, 0, 0, 0), 1 if not primary else 0, 8))
    btn.add_theme_stylebox_override("pressed", _rounded(bg, 6, Color(0, 0, 0, 0), 0, 8))
    btn.add_theme_stylebox_override("disabled", _rounded(_SECONDARY_BG.darkened(0.3), 6, Color(0, 0, 0, 0), 0, 8))
    btn.add_theme_color_override("font_color", Color.WHITE if primary else _TEXT)
    btn.add_theme_color_override("font_hover_color", Color.WHITE if primary else _TEXT)
    btn.add_theme_color_override("font_color_disabled", _MUTED)
    btn.add_theme_font_size_override("font_size", 13)

# Cached references to UI controls. Built lazily in _build_ui().
var _settings_resource: Resource = null
var _has_resource: bool = false

var _pill_label: Label = null
var _pill_panel: PanelContainer = null
var _detail_label: Label = null
var _verify_button: Button = null
var _open_dashboard_button: Button = null
var _settings_block: Control = null
var _bootstrap_block: Control = null

var _api_key_edit: LineEdit = null
var _base_url_edit: LineEdit = null
var _env_option: OptionButton = null
var _custom_env_edit: LineEdit = null
var _heartbeat_slider: HSlider = null
var _heartbeat_value_label: Label = null
var _flush_interval_edit: SpinBox = null
var _max_buffer_edit: SpinBox = null
var _retry_attempts_edit: SpinBox = null
var _retry_base_edit: SpinBox = null
var _retry_max_edit: SpinBox = null
var _timeout_edit: SpinBox = null
var _auto_scenes_check: CheckBox = null
var _auto_idle_check: CheckBox = null
var _auto_fps_check: CheckBox = null
var _auto_memory_check: CheckBox = null

var _http: HTTPRequest = null
var _status: String = STATUS_NOT_CONFIGURED
# The resolved game name + slug from the last successful Verify
# Connection. The name shows in the pill as "Connected to <name>"; the
# slug deep-links the Open Dashboard button. Both empty until a verify
# succeeds (the ingest key resolves the game, so we don't ask for them).
var _resolved_name: String = ""
var _resolved_slug: String = ""
var _last_verified_unix: int = 0
var _verify_seq: int = 0
var _refresh_accum: float = 0.0
var _suppress_change_handlers: bool = false


func _init() -> void:
    title = "Playloop"
    transient = true
    exclusive = false


func _ready() -> void:
    # A bare Window opened from an editor plugin is its own top-level
    # viewport, so it does NOT inherit the editor's HiDPI/Retina UI scale.
    # Its contents render at 1x and look tiny on a scaled display.
    # Mirror the editor scale onto the window's content and size so the
    # panel matches the rest of the editor. EDSCALE is 1.0 at 100%.
    var edscale: float = EditorInterface.get_editor_scale()
    content_scale_factor = edscale
    min_size = Vector2i(int(540 * edscale), int(620 * edscale))

    # A bare Window does NOT self-close: the titlebar X (and Esc) only
    # emit close_requested, so without this the window can't be dismissed.
    # Free it on close so it doesn't linger or stack on the next open.
    close_requested.connect(_on_close_requested)
    _build_ui()
    _http = HTTPRequest.new()
    add_child(_http)
    _load_settings_resource()
    _refresh_all()
    set_process(true)


func _on_close_requested() -> void:
    hide()
    queue_free()


# Esc also dismisses the window (parity with the titlebar X). Window
# input arrives via _shortcut_input when the window is focused.
func _shortcut_input(event: InputEvent) -> void:
    if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
        _on_close_requested()
        get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
    # Refresh the relative-time label roughly once per second so
    # "Last verified 3s ago" stays accurate. Gated by visibility so
    # we don't burn cycles when the window is closed.
    if not visible:
        return
    _refresh_accum += delta
    if _refresh_accum < 1.0:
        return
    _refresh_accum = 0.0
    _refresh_detail_label()


# --- UI construction ------------------------------------------------

func _build_ui() -> void:
    # Solid dark backdrop so the window reads as a designed surface, not
    # the default editor grey.
    var bg := ColorRect.new()
    bg.color = _WINDOW_BG
    bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
    bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
    add_child(bg)

    var root := VBoxContainer.new()
    root.add_theme_constant_override("separation", 12)
    root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
    root.offset_left = 18
    root.offset_top = 16
    root.offset_right = -18
    root.offset_bottom = -14
    add_child(root)

    # Title row: brand wordmark lockup + the status pill on the right.
    var title_row := HBoxContainer.new()
    title_row.add_theme_constant_override("separation", 10)
    root.add_child(title_row)

    # Brand wordmark lockup: the same integrated mark the marketing site
    # header uses (infinity-as-"oo" playloop.gg), as ONE image rather than a
    # standalone glyph next to a mismatched text label. Falls back to a text
    # label if the embedded PNG can't decode.
    var wordmark_tex := PlayloopBrandingWordmarkScript.texture()
    if wordmark_tex != null:
        var wordmark := TextureRect.new()
        wordmark.texture = wordmark_tex
        # 441x96 source: keep aspect at 24px tall (~110px wide).
        wordmark.custom_minimum_size = Vector2(110, 24)
        wordmark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        wordmark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
        wordmark.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
        wordmark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
        title_row.add_child(wordmark)
    else:
        var wordmark := Label.new()
        wordmark.text = "Playloop"
        wordmark.add_theme_font_size_override("font_size", 18)
        wordmark.add_theme_color_override("font_color", Color.WHITE)
        wordmark.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
        title_row.add_child(wordmark)

    # Spacer pushes the status pill to the right edge.
    var title_spacer := Control.new()
    title_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    title_row.add_child(title_spacer)

    # Header: status pill + detail line.
    var header := VBoxContainer.new()
    header.add_theme_constant_override("separation", 4)
    title_row.add_child(header)

    _pill_panel = PanelContainer.new()
    var pill_style := StyleBoxFlat.new()
    pill_style.bg_color = Color(0.25, 0.25, 0.27, 1)
    pill_style.corner_radius_top_left = 12
    pill_style.corner_radius_top_right = 12
    pill_style.corner_radius_bottom_left = 12
    pill_style.corner_radius_bottom_right = 12
    pill_style.content_margin_left = 12
    pill_style.content_margin_right = 12
    pill_style.content_margin_top = 6
    pill_style.content_margin_bottom = 6
    _pill_panel.add_theme_stylebox_override("panel", pill_style)
    _pill_panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
    header.add_child(_pill_panel)

    _pill_label = Label.new()
    _pill_label.text = "Not configured"
    _pill_label.add_theme_font_size_override("font_size", 13)
    _pill_panel.add_child(_pill_label)

    _detail_label = Label.new()
    _detail_label.text = ""
    _detail_label.add_theme_color_override("font_color", Color(0.65, 0.65, 0.65))
    _detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    header.add_child(_detail_label)

    # Action row: Verify + dashboard link.
    var action_row := HBoxContainer.new()
    action_row.add_theme_constant_override("separation", 8)
    root.add_child(action_row)

    _verify_button = Button.new()
    _verify_button.text = "Verify Connection"
    _verify_button.pressed.connect(_on_verify_pressed)
    _style_button(_verify_button, true)
    action_row.add_child(_verify_button)

    _open_dashboard_button = Button.new()
    _open_dashboard_button.text = "Open Dashboard ↗"
    _open_dashboard_button.pressed.connect(_on_open_dashboard_pressed)
    _style_button(_open_dashboard_button, false)
    action_row.add_child(_open_dashboard_button)

    var spacer := Control.new()
    spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    action_row.add_child(spacer)

    # Bootstrap block: shown when no settings resource exists.
    _bootstrap_block = _build_bootstrap_block()
    root.add_child(_bootstrap_block)

    # Settings block: shown when a resource exists.
    _settings_block = _build_settings_block()
    root.add_child(_settings_block)

    # Footer: quick links.
    var footer := HBoxContainer.new()
    footer.add_theme_constant_override("separation", 12)
    root.add_child(footer)
    _add_link_button(footer, "Docs", PlayloopPathsScript.DOCS_URL)
    _add_link_button(footer, "GitHub", PlayloopPathsScript.REPO_URL)
    _add_link_button(footer, "Account settings", PlayloopPathsScript.SETTINGS_URL)


func _build_bootstrap_block() -> Control:
    var v := VBoxContainer.new()
    v.add_theme_constant_override("separation", 8)

    var msg := Label.new()
    msg.text = "No PlayloopSettings resource found. Create one to start configuring the SDK from the inspector."
    msg.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    msg.add_theme_color_override("font_color", _TEXT)
    msg.add_theme_font_size_override("font_size", 13)
    v.add_child(msg)

    var btn := Button.new()
    btn.text = "Create Default Settings Asset"
    btn.pressed.connect(_on_create_settings_pressed)
    btn.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
    _style_button(btn, true)
    v.add_child(btn)

    return v


func _build_settings_block() -> Control:
    var scroll := ScrollContainer.new()
    scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
    scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL

    var v := VBoxContainer.new()
    v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    v.add_theme_constant_override("separation", 6)
    scroll.add_child(v)

    _add_section_heading(v, "Connection")
    _api_key_edit = _add_line_input(v, "Ingest key", "pl_ik_...", true, _on_api_key_changed)
    _base_url_edit = _add_line_input(v, "Base URL", "https://playloop.gg", false, _on_base_url_changed)

    _add_section_heading(v, "Environment")
    var env_row := HBoxContainer.new()
    env_row.add_theme_constant_override("separation", 8)
    v.add_child(env_row)
    var env_label := Label.new()
    env_label.text = "Environment"
    _style_field_label(env_label)
    env_row.add_child(env_label)
    _env_option = OptionButton.new()
    _env_option.add_item("production")
    _env_option.add_item("demo")
    _env_option.add_item("dev")
    _env_option.add_item("custom")
    _env_option.item_selected.connect(_on_env_selected)
    _style_button(_env_option, false)
    _env_option.custom_minimum_size = Vector2(0, 30)
    _env_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    env_row.add_child(_env_option)
    _custom_env_edit = _add_line_input(v, "Custom env label", "(used when 'custom' is selected)", false, _on_custom_env_changed)

    _add_section_heading(v, "Telemetry")
    var hb_row := HBoxContainer.new()
    hb_row.add_theme_constant_override("separation", 8)
    v.add_child(hb_row)
    var hb_label := Label.new()
    hb_label.text = "Heartbeat (s)"
    _style_field_label(hb_label)
    hb_row.add_child(hb_label)
    _heartbeat_slider = HSlider.new()
    _heartbeat_slider.min_value = 0
    _heartbeat_slider.max_value = 300
    _heartbeat_slider.step = 1
    _heartbeat_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _heartbeat_slider.value_changed.connect(_on_heartbeat_changed)
    hb_row.add_child(_heartbeat_slider)
    _heartbeat_value_label = Label.new()
    _heartbeat_value_label.text = "60"
    _heartbeat_value_label.custom_minimum_size = Vector2(40, 0)
    _heartbeat_value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
    _heartbeat_value_label.add_theme_color_override("font_color", _ACCENT)
    _heartbeat_value_label.add_theme_font_size_override("font_size", 13)
    hb_row.add_child(_heartbeat_value_label)

    _flush_interval_edit = _add_spin_input(v, "Flush interval (ms)", 0, 600000, 5000, _on_flush_changed)
    _max_buffer_edit = _add_spin_input(v, "Max buffer size", 1, 5000, 200, _on_buffer_changed)

    _add_section_heading(v, "Auto-instrument")
    var ai_flow := HFlowContainer.new()
    ai_flow.add_theme_constant_override("h_separation", 18)
    ai_flow.add_theme_constant_override("v_separation", 4)
    v.add_child(ai_flow)
    _auto_scenes_check = _add_auto_toggle(ai_flow, "Scene changes", _on_auto_scenes_changed)
    _auto_idle_check = _add_auto_toggle(ai_flow, "Idle", _on_auto_idle_changed)
    _auto_fps_check = _add_auto_toggle(ai_flow, "FPS", _on_auto_fps_changed)
    _auto_memory_check = _add_auto_toggle(ai_flow, "Memory", _on_auto_memory_changed)
    var ai_note := Label.new()
    ai_note.text = "Each event has an independent kill-switch. Memory pressure is off by default. It polls allocation every frame, so it's noisy on low-memory devices."
    ai_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    ai_note.add_theme_color_override("font_color", _MUTED)
    ai_note.add_theme_font_size_override("font_size", 12)
    v.add_child(ai_note)

    _add_section_heading(v, "Networking")
    _retry_attempts_edit = _add_spin_input(v, "Retry attempts", 1, 10, 3, _on_retry_attempts_changed)
    _retry_base_edit = _add_spin_input(v, "Retry base (ms)", 0, 60000, 250, _on_retry_base_changed)
    _retry_max_edit = _add_spin_input(v, "Retry max (ms)", 0, 120000, 5000, _on_retry_max_changed)
    _timeout_edit = _add_spin_input(v, "Timeout (s)", 1, 600, 30, _on_timeout_changed)

    var spacer := Control.new()
    spacer.custom_minimum_size = Vector2(0, 6)
    v.add_child(spacer)
    var hint := Label.new()
    hint.text = "Edits autosave on change. Use Verify Connection to confirm the API key is valid."
    hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    hint.add_theme_color_override("font_color", _MUTED)
    hint.add_theme_font_size_override("font_size", 12)
    v.add_child(hint)

    return scroll


func _add_section_heading(parent: Node, text: String) -> void:
    var spacer := Control.new()
    spacer.custom_minimum_size = Vector2(0, 8)
    parent.add_child(spacer)
    var heading := Label.new()
    heading.text = text.to_upper()
    heading.add_theme_font_size_override("font_size", 11)
    heading.add_theme_color_override("font_color", _MUTED)
    parent.add_child(heading)
    var line := HSeparator.new()
    var line_style := StyleBoxLine.new()
    line_style.color = _BORDER
    line_style.thickness = 1
    line.add_theme_stylebox_override("separator", line_style)
    parent.add_child(line)


func _add_line_input(parent: Node, label_text: String, placeholder: String, secret: bool, on_changed: Callable) -> LineEdit:
    var row := HBoxContainer.new()
    row.add_theme_constant_override("separation", 8)
    parent.add_child(row)
    var l := Label.new()
    l.text = label_text
    _style_field_label(l)
    row.add_child(l)
    var edit := LineEdit.new()
    edit.placeholder_text = placeholder
    edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    edit.secret = secret
    edit.text_changed.connect(on_changed)
    _style_line_edit(edit)
    row.add_child(edit)
    return edit


func _add_spin_input(parent: Node, label_text: String, lo: float, hi: float, default_val: float, on_changed: Callable) -> SpinBox:
    var row := HBoxContainer.new()
    row.add_theme_constant_override("separation", 8)
    parent.add_child(row)
    var l := Label.new()
    l.text = label_text
    _style_field_label(l)
    row.add_child(l)
    var sp := SpinBox.new()
    sp.min_value = lo
    sp.max_value = hi
    sp.step = 1
    sp.value = default_val
    sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    sp.value_changed.connect(on_changed)
    sp.custom_minimum_size = Vector2(0, 30)
    sp.add_theme_font_size_override("font_size", 13)
    var le := sp.get_line_edit()
    if le:
        _style_line_edit(le)
    sp.add_theme_color_override("font_color", _TEXT)
    row.add_child(sp)
    return sp


func _add_link_button(parent: Node, label: String, url: String) -> void:
    var btn := LinkButton.new()
    btn.text = label
    btn.add_theme_color_override("font_color", _MUTED)
    btn.add_theme_color_override("font_hover_color", _ACCENT)
    btn.add_theme_font_size_override("font_size", 12)
    btn.pressed.connect(func() -> void: OS.shell_open(url))
    parent.add_child(btn)


# --- Resource I/O ---------------------------------------------------

func _load_settings_resource() -> void:
    _settings_resource = PlayloopSettingsLoaderScript.load_existing()
    _has_resource = _settings_resource != null
    if _has_resource:
        _push_resource_to_ui()
        _load_last_verified()


func _push_resource_to_ui() -> void:
    if not _has_resource:
        return
    _suppress_change_handlers = true
    _api_key_edit.text = _settings_resource.api_key
    _base_url_edit.text = _settings_resource.base_url
    var env_idx: int = ["production", "demo", "dev", "custom"].find(_settings_resource.environment)
    _env_option.select(env_idx if env_idx >= 0 else 0)
    _custom_env_edit.text = _settings_resource.custom_environment_override
    _custom_env_edit.editable = _settings_resource.environment == "custom"
    _heartbeat_slider.value = _settings_resource.heartbeat_sec
    _heartbeat_value_label.text = str(_settings_resource.heartbeat_sec)
    _flush_interval_edit.value = _settings_resource.telemetry_flush_interval_ms
    _max_buffer_edit.value = _settings_resource.telemetry_max_buffer_size
    _retry_attempts_edit.value = _settings_resource.retry_attempts
    _retry_base_edit.value = _settings_resource.retry_base_ms
    _retry_max_edit.value = _settings_resource.retry_max_ms
    _timeout_edit.value = _settings_resource.timeout_s
    _auto_scenes_check.button_pressed = _settings_resource.auto_instrument_scenes
    _auto_idle_check.button_pressed = _settings_resource.auto_instrument_idle
    _auto_fps_check.button_pressed = _settings_resource.auto_instrument_fps
    _auto_memory_check.button_pressed = _settings_resource.auto_instrument_memory
    _suppress_change_handlers = false


func _save_resource() -> void:
    if not _has_resource:
        return
    PlayloopSettingsLoaderScript.save(_settings_resource)


# --- Change handlers (autosave on change) ---------------------------

func _on_api_key_changed(new_text: String) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.api_key = new_text
    _save_resource()
    _refresh_status_pill()

func _on_base_url_changed(new_text: String) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.base_url = new_text
    _save_resource()

func _on_env_selected(idx: int) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    var env: String = ["production", "demo", "dev", "custom"][idx]
    _settings_resource.environment = env
    _custom_env_edit.editable = env == "custom"
    _save_resource()

func _on_custom_env_changed(new_text: String) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.custom_environment_override = new_text
    _save_resource()

func _on_heartbeat_changed(val: float) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.heartbeat_sec = int(val)
    _heartbeat_value_label.text = str(int(val))
    _save_resource()

func _on_flush_changed(val: float) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.telemetry_flush_interval_ms = int(val)
    _save_resource()

func _on_buffer_changed(val: float) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.telemetry_max_buffer_size = int(val)
    _save_resource()

func _on_retry_attempts_changed(val: float) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.retry_attempts = int(val)
    _save_resource()

func _on_retry_base_changed(val: float) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.retry_base_ms = int(val)
    _save_resource()

func _on_retry_max_changed(val: float) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.retry_max_ms = int(val)
    _save_resource()

func _on_timeout_changed(val: float) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.timeout_s = float(val)
    _save_resource()

func _on_auto_scenes_changed(pressed: bool) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.auto_instrument_scenes = pressed
    _save_resource()

func _on_auto_idle_changed(pressed: bool) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.auto_instrument_idle = pressed
    _save_resource()

func _on_auto_fps_changed(pressed: bool) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.auto_instrument_fps = pressed
    _save_resource()

func _on_auto_memory_changed(pressed: bool) -> void:
    if _suppress_change_handlers or not _has_resource:
        return
    _settings_resource.auto_instrument_memory = pressed
    _save_resource()


# Auto-instrument toggle: a CheckBox (box + label, tight) styled to match the
# panel. Returns it so the caller can push the resource value into it.
func _add_auto_toggle(parent: Node, label_text: String, on_changed: Callable) -> CheckBox:
    var cb := CheckBox.new()
    cb.text = label_text
    cb.add_theme_color_override("font_color", _TEXT)
    cb.add_theme_font_size_override("font_size", 13)
    cb.toggled.connect(on_changed)
    parent.add_child(cb)
    return cb


# --- Status pill / verify ------------------------------------------

func _refresh_all() -> void:
    if _has_resource:
        _bootstrap_block.visible = false
        _settings_block.visible = true
    else:
        _bootstrap_block.visible = true
        _settings_block.visible = false
    _refresh_status_pill()
    _refresh_detail_label()


func _refresh_status_pill() -> void:
    var label := ""
    var color := Color(0.6, 0.6, 0.6)
    var bg := Color(0.25, 0.25, 0.27)
    if not _has_resource or _settings_resource.api_key.strip_edges() == "":
        _status = STATUS_NOT_CONFIGURED
        label = "⏳ Not configured"
        color = Color(0.8, 0.8, 0.8)
        bg = Color(0.25, 0.25, 0.27)
    else:
        match _status:
            STATUS_VERIFYING:
                label = "🌀 Verifying…"
                color = Color(0.8, 0.8, 0.8)
                bg = Color(0.25, 0.30, 0.40)
            STATUS_CONNECTED:
                label = "✅ Connected to %s" % _resolved_name if _resolved_name != "" else "✅ Connected"
                color = Color(0.4, 1.0, 0.5)
                bg = Color(0.10, 0.25, 0.15)
            STATUS_INVALID_KEY:
                label = "❌ Invalid key"
                color = Color(1.0, 0.55, 0.55)
                bg = Color(0.30, 0.10, 0.10)
            STATUS_SCOPE_MISMATCH:
                label = "⚠ Scope mismatch"
                color = Color(1.0, 0.85, 0.40)
                bg = Color(0.30, 0.22, 0.05)
            STATUS_NOT_FOUND:
                label = "⚠ Game not found"
                color = Color(1.0, 0.85, 0.40)
                bg = Color(0.30, 0.22, 0.05)
            STATUS_NETWORK_ERROR:
                label = "⚠ Network error"
                color = Color(1.0, 0.85, 0.40)
                bg = Color(0.30, 0.22, 0.05)
            _:
                label = "⏳ Not verified"
                color = Color(0.8, 0.8, 0.8)
                bg = Color(0.25, 0.25, 0.27)
    _pill_label.text = label
    _pill_label.add_theme_color_override("font_color", color)
    var sb := _pill_panel.get_theme_stylebox("panel")
    if sb is StyleBoxFlat:
        sb.bg_color = bg

    var can_verify: bool = _has_resource \
        and _settings_resource.api_key.strip_edges() != ""
    _verify_button.disabled = (not can_verify) or _status == STATUS_VERIFYING
    # The dashboard deep-link needs the slug, which we only have after a
    # successful verify (it resolves from the key). Until then, open the
    # bare dashboard host.
    _open_dashboard_button.disabled = not _has_resource


func _refresh_detail_label() -> void:
    if not _has_resource:
        _detail_label.text = ""
        return
    var detail := ""
    match _status:
        STATUS_INVALID_KEY:
            detail = "Key is invalid or expired. Get this game's ingest key from its Connections > Godot page on playloop.gg."
        STATUS_SCOPE_MISMATCH:
            detail = "Key is valid but lacks scope for this game."
        STATUS_NOT_FOUND:
            detail = "This key doesn't resolve to a game. Get this game's ingest key from its Connections > Godot page on playloop.gg."
        STATUS_NETWORK_ERROR:
            detail = "Couldn't reach %s. Check your network." % _settings_resource.base_url
        STATUS_CONNECTED:
            if _last_verified_unix > 0:
                detail = "Last verified %s." % _format_relative(_last_verified_unix)
            else:
                detail = "Connected."
        _:
            if _last_verified_unix > 0:
                detail = "Last verified %s." % _format_relative(_last_verified_unix)
            else:
                detail = ""
    _detail_label.text = detail


func _format_relative(unix_seconds: int) -> String:
    var now := int(Time.get_unix_time_from_system())
    var delta: int = now - unix_seconds
    if delta < 0:
        delta = 0
    if delta < 5:
        return "just now"
    if delta < 60:
        return "%ds ago" % delta
    if delta < 3600:
        return "%dm ago" % (delta / 60)
    if delta < 86400:
        return "%dh ago" % (delta / 3600)
    return "%dd ago" % (delta / 86400)


func _verify_settings_key() -> String:
    if not _has_resource:
        return ""
    var key_prefix: String = _settings_resource.api_key.substr(0, 12)
    return _SETTING_LAST_VERIFIED_PREFIX + key_prefix


func _load_last_verified() -> void:
    if not _has_resource:
        _last_verified_unix = 0
        return
    var settings := EditorInterface.get_editor_settings()
    var key := _verify_settings_key()
    if key == "" or not settings.has_setting(key):
        _last_verified_unix = 0
        return
    _last_verified_unix = int(settings.get_setting(key))


func _persist_last_verified() -> void:
    if not _has_resource:
        return
    var settings := EditorInterface.get_editor_settings()
    var key := _verify_settings_key()
    if key == "":
        return
    settings.set_setting(key, _last_verified_unix)


# --- Actions --------------------------------------------------------

func _on_create_settings_pressed() -> void:
    _settings_resource = PlayloopSettingsLoaderScript.create_default()
    _has_resource = _settings_resource != null
    if _has_resource:
        _push_resource_to_ui()
        _load_last_verified()
    _refresh_all()


func _on_verify_pressed() -> void:
    if not _has_resource:
        return
    _status = STATUS_VERIFYING
    _refresh_status_pill()
    _refresh_detail_label()

    var mySeq := _verify_seq + 1
    _verify_seq = mySeq

    # Resolve the game from the ingest key: GET /api/telemetry/resolve
    # returns { gameId, slug, name }. The key alone identifies the game,
    # so no slug is needed. Same endpoint the runtime SDK resolves from.
    var url := "%s/api/telemetry/resolve" % _settings_resource.base_url.rstrip("/")
    var headers := PackedStringArray([
        "Authorization: Bearer %s" % _settings_resource.api_key,
        "Accept: application/json",
        "X-Playloop-Environment: %s" % _settings_resource.resolved_environment(),
    ])
    _http.request(url, headers, HTTPClient.METHOD_GET)
    var result: Array = await _http.request_completed

    # Drop stale responses if the user clicked Verify again.
    if mySeq != _verify_seq:
        return

    var http_result_code: int = int(result[0])
    var code: int = int(result[1])

    if http_result_code != HTTPRequest.RESULT_SUCCESS:
        _status = STATUS_NETWORK_ERROR
    elif code >= 200 and code < 300:
        _status = STATUS_CONNECTED
        _resolved_name = ""
        _resolved_slug = ""
        # Body is result[3] (PackedByteArray). Pull the resolved game
        # name + slug so the pill can say "Connected to <name>" and the
        # dashboard link can deep-link.
        if result.size() > 3 and result[3] is PackedByteArray:
            var parsed = JSON.parse_string((result[3] as PackedByteArray).get_string_from_utf8())
            if parsed is Dictionary:
                if parsed.get("name", null) is String:
                    _resolved_name = String(parsed["name"])
                if parsed.get("slug", null) is String:
                    _resolved_slug = String(parsed["slug"])
        _last_verified_unix = int(Time.get_unix_time_from_system())
        _persist_last_verified()
    elif code == 401:
        _status = STATUS_INVALID_KEY
    elif code == 403:
        _status = STATUS_SCOPE_MISMATCH
    elif code == 404:
        _status = STATUS_NOT_FOUND
    else:
        _status = STATUS_NETWORK_ERROR

    _refresh_status_pill()
    _refresh_detail_label()


func _on_open_dashboard_pressed() -> void:
    if not _has_resource:
        return
    # The slug only exists after a successful Verify (it resolves from the
    # key). Use it when we have it; otherwise dashboard_for() falls back to
    # the bare dashboard host.
    var url := PlayloopPathsScript.dashboard_for(
        _resolved_slug,
        _settings_resource.resolved_environment(),
    )
    OS.shell_open(url)
