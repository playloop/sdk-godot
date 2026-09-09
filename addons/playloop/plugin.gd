@tool
extends EditorPlugin

# Godot Editor plugin entry point. Registers
# `Project > Tools > Playloop > …`: a submenu housing every editor
# affordance: Settings, Send Test Event, environment switching,
# settings-resource bootstrap, and quick links to the dashboard /
# docs / repo.
#
# Godot 4.x doesn't expose a stable API for a true top-level menu
# (peer of Scene / Project / Debug). `add_tool_submenu_item` is the
# idiomatic hook and attaches under Project > Tools. See
# `editor/playloop_menu.gd` for the popup structure.
#
# Per-event config is managed from the web dashboard
# (playloop.gg/games/<slug>/settings/events), not from the editor.

const PlayloopMenuScript = preload("res://addons/playloop/editor/playloop_menu.gd")
const PlayloopSettingsLoaderScript = preload("res://addons/playloop/editor/playloop_settings_loader.gd")
const PlayloopPathsScript = preload("res://addons/playloop/editor/playloop_paths.gd")
const StatusWindowScript = preload("res://addons/playloop/editor/status_window.gd")

const _SUBMENU_NAME := "Playloop"

var _popup: PopupMenu = null
var _custom_env_dialog: AcceptDialog = null
var _custom_env_input: LineEdit = null


func _enter_tree() -> void:
    _popup = PlayloopMenuScript.build_popup()
    _popup.id_pressed.connect(_on_menu_item)
    _popup.about_to_popup.connect(_on_about_to_popup)
    add_tool_submenu_item(_SUBMENU_NAME, _popup)


func _exit_tree() -> void:
    remove_tool_menu_item(_SUBMENU_NAME)
    if _popup != null and is_instance_valid(_popup):
        _popup.queue_free()
    _popup = null
    if _custom_env_dialog != null and is_instance_valid(_custom_env_dialog):
        _custom_env_dialog.queue_free()
    _custom_env_dialog = null


func _on_about_to_popup() -> void:
    PlayloopMenuScript.refresh_popup(_popup)


# Central dispatch. IDs are declared in PlayloopMenuScript.
func _on_menu_item(id: int) -> void:
    match id:
        PlayloopMenuScript.ID_SETTINGS:
            _open_status_window()
        PlayloopMenuScript.ID_SEND_TEST_EVENT:
            _send_test_event()
        PlayloopMenuScript.ID_CREATE_SETTINGS:
            _create_settings_resource()
        PlayloopMenuScript.ID_REVEAL_SETTINGS:
            _reveal_settings_resource()
        PlayloopMenuScript.ID_OPEN_DASHBOARD:
            _open_dashboard()
        PlayloopMenuScript.ID_OPEN_DOCS:
            OS.shell_open(PlayloopPathsScript.DOCS_URL)
        PlayloopMenuScript.ID_OPEN_ROADMAP:
            OS.shell_open(PlayloopPathsScript.ROADMAP_URL)
        PlayloopMenuScript.ID_OPEN_REPO:
            OS.shell_open(PlayloopPathsScript.REPO_URL)
        PlayloopMenuScript.ID_ENV_PRODUCTION, \
        PlayloopMenuScript.ID_ENV_DEMO, \
        PlayloopMenuScript.ID_ENV_DEV:
            _set_environment(PlayloopMenuScript.env_for_id(id))
        PlayloopMenuScript.ID_ENV_CUSTOM:
            _prompt_custom_environment()


# --- Action handlers -------------------------------------------------

func _open_status_window() -> void:
    var win: Window = StatusWindowScript.new()
    EditorInterface.get_base_control().add_child(win)
    # Size in editor-scaled pixels so the window is large enough for the
    # HiDPI-scaled content (the window mirrors EDSCALE via
    # content_scale_factor in its _ready). Without this the popup opens at
    # an unscaled 620×720 and clips the scaled UI.
    var edscale: float = EditorInterface.get_editor_scale()
    win.popup_centered(Vector2i(int(620 * edscale), int(720 * edscale)))


# Send a single `test_event` to verify end-to-end wiring. Requires
# `EditorInterface.is_playing_scene()` AND a registered Playloop
# instance (set via `static var current` in playloop.gd when the
# game's scene calls Playloop.new()).
func _send_test_event() -> void:
    if not EditorInterface.is_playing_scene():
        _show_dialog(
            "Send Test Event",
            "Start the scene first. The Playloop client needs to be initialized at runtime (Playloop.new(self).configure(...)) before the editor can borrow it to send a test event.",
        )
        return

    # Resolve the active Playloop instance via the class registry.
    # `Playloop.current` is a static var declared in playloop.gd.
    # Set by `Playloop._init()` whenever a host scene constructs a
    # client. We read it reflectively off the GDScript so the editor
    # plugin doesn't pull the full runtime into the editor context
    # any earlier than necessary.
    var playloop_class: GDScript = load("res://addons/playloop/playloop.gd")
    if playloop_class == null:
        _show_dialog("Send Test Event", "Couldn't load the Playloop runtime class. Reinstall the SDK or check the addon path.")
        return
    var current = playloop_class.get("current")
    if current == null:
        _show_dialog(
            "Send Test Event",
            "No active Playloop client found. Make sure your game calls Playloop.new(self).configure({...}) early in startup.",
        )
        return

    if current.telemetry == null:
        _show_dialog("Send Test Event", "Playloop client is registered but `telemetry` is null. Did configure() finish?")
        return

    var payload := {
        "source": "editor-menu",
        "wall_clock_ms": int(Time.get_unix_time_from_system() * 1000),
    }
    current.telemetry.track("test_event", payload)
    var result: Variant = await current.telemetry.flush()
    if result == null:
        _show_dialog(
            "Send Test Event",
            "Sent! Look for a 'test_event' row at playloop.gg in the next minute.",
        )
        return

    # PlayloopError surfaces as a Resource with code/message; render
    # whatever it has.
    var msg := "Couldn't send the test event."
    var code := ""
    if result is Resource:
        var maybe_code: Variant = result.get("code")
        if maybe_code != null:
            code = String(maybe_code)
        var maybe_msg: Variant = result.get("message")
        if maybe_msg != null:
            msg = String(maybe_msg)
    var detail: String = "%s%s" % [msg, ("\n\nCode: %s" % code) if code != "" else ""]
    _show_dialog("Send Test Event", detail)


func _create_settings_resource() -> void:
    var res := PlayloopSettingsLoaderScript.create_default()
    if res == null:
        _show_dialog("Create Settings", "Failed to create PlayloopSettings.tres. Check the editor log for details.")
        return
    _show_dialog("Create Settings", "Created PlayloopSettings.tres in addons/playloop/. Open it in the inspector to paste your API key.")


func _reveal_settings_resource() -> void:
    var path := PlayloopSettingsLoaderScript.DEFAULT_PATH
    if not PlayloopSettingsLoaderScript.exists(path):
        _show_dialog("Reveal Settings", "No PlayloopSettings.tres found yet. Use Create Default Settings Asset first.")
        return
    EditorInterface.get_file_system_dock().navigate_to_path(path)
    EditorInterface.select_file(path)


func _open_dashboard() -> void:
    # The dashboard slug resolves from the ingest key, which we don't have
    # synchronously here, so open the bare dashboard host. The Settings
    # window's Open Dashboard button deep-links once Verify resolves it.
    var settings: Resource = PlayloopSettingsLoaderScript.load_existing()
    var env := "production"
    if settings != null:
        env = settings.resolved_environment()
    OS.shell_open(PlayloopPathsScript.dashboard_for("", env))


# --- Environment switching ------------------------------------------

func _set_environment(env: String) -> void:
    if env == "":
        return
    var settings: Resource = PlayloopSettingsLoaderScript.load_or_create()
    if settings == null:
        _show_dialog("Set Environment", "Couldn't load or create PlayloopSettings.tres.")
        return
    settings.environment = env
    PlayloopSettingsLoaderScript.save(settings)


func _prompt_custom_environment() -> void:
    if _custom_env_dialog == null:
        _custom_env_dialog = AcceptDialog.new()
        _custom_env_dialog.title = "Custom Environment"
        _custom_env_dialog.add_cancel_button("Cancel")
        var vb := VBoxContainer.new()
        vb.add_theme_constant_override("separation", 8)
        _custom_env_dialog.add_child(vb)
        var label := Label.new()
        label.text = "Type a custom environment label (e.g. 'qa-tunnel'). This is stamped on session_start and sent as X-Playloop-Environment."
        label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        label.custom_minimum_size = Vector2(360, 0)
        vb.add_child(label)
        _custom_env_input = LineEdit.new()
        _custom_env_input.placeholder_text = "qa-tunnel"
        _custom_env_input.custom_minimum_size = Vector2(360, 0)
        vb.add_child(_custom_env_input)
        _custom_env_dialog.confirmed.connect(_on_custom_env_confirmed)
        # Match the editor's HiDPI scale (see _open_status_window) so the
        # dialog isn't tiny on a Retina display.
        _custom_env_dialog.content_scale_factor = EditorInterface.get_editor_scale()
        EditorInterface.get_base_control().add_child(_custom_env_dialog)

    var settings: Resource = PlayloopSettingsLoaderScript.load_existing()
    if settings != null:
        _custom_env_input.text = settings.custom_environment_override
    _custom_env_dialog.popup_centered()


func _on_custom_env_confirmed() -> void:
    var override := _custom_env_input.text.strip_edges()
    if override == "":
        return
    var settings: Resource = PlayloopSettingsLoaderScript.load_or_create()
    if settings == null:
        return
    settings.environment = "custom"
    settings.custom_environment_override = override
    PlayloopSettingsLoaderScript.save(settings)


# --- UI utility -----------------------------------------------------

func _show_dialog(title: String, message: String) -> void:
    var dlg := AcceptDialog.new()
    dlg.title = title
    dlg.dialog_text = message
    # Match the editor's HiDPI scale (see _open_status_window).
    dlg.content_scale_factor = EditorInterface.get_editor_scale()
    EditorInterface.get_base_control().add_child(dlg)
    dlg.popup_centered()
    # Auto-free on close so we don't leak dialogs.
    dlg.confirmed.connect(func() -> void: dlg.queue_free())
    dlg.close_requested.connect(func() -> void: dlg.queue_free())
