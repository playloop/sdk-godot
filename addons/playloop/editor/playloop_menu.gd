@tool
extends RefCounted

# Central menu factory for the Playloop editor surface. Builds the
# PopupMenu structure that `plugin.gd` registers via
# `add_tool_submenu_item("Playloop", popup)`.
#
# Godot 4.x has no stable API for a true top-level menu bar entry
# (Scene / Project / Debug peer); the only sanctioned hooks
# (`add_tool_menu_item`, `add_tool_submenu_item`) attach under
# `Project > Tools`. So we ship as `Project > Tools > Playloop > …`.
#
# Menu IDs (listed in rendered order; numeric values are stable and
# independent of position) ------------------------------------------
#   1   Settings…
#   3   Send Test Event
#   4   Create PlayloopSettings.tres
#   5   Reveal Settings Resource
#   7   Docs ▸ Open Docs
#   8   Docs ▸ Open Roadmap
#   6   Open Dashboard for This Game
#   9   Open GitHub Repo
#
# Submenu (Set Environment) IDs --------------------------------------
#  10   Production
#  11   Demo
#  12   Dev
#  13   Custom…

const PlayloopSettingsLoaderScript = preload("res://addons/playloop/editor/playloop_settings_loader.gd")
const PlayloopPathsScript = preload("res://addons/playloop/editor/playloop_paths.gd")
const StatusWindowScript = preload("res://addons/playloop/editor/status_window.gd")

const ENV_SUBMENU_NODE_NAME := "PlayloopEnvSubmenu"
const DOCS_SUBMENU_NODE_NAME := "PlayloopDocsSubmenu"

const ID_SETTINGS := 1
const ID_SEND_TEST_EVENT := 3
const ID_CREATE_SETTINGS := 4
const ID_REVEAL_SETTINGS := 5
const ID_OPEN_DASHBOARD := 6
const ID_OPEN_DOCS := 7
const ID_OPEN_ROADMAP := 8
const ID_OPEN_REPO := 9

const ID_ENV_PRODUCTION := 10
const ID_ENV_DEMO := 11
const ID_ENV_DEV := 12
const ID_ENV_CUSTOM := 13

const _ENV_LABELS := {
    ID_ENV_PRODUCTION: "production",
    ID_ENV_DEMO: "demo",
    ID_ENV_DEV: "dev",
    ID_ENV_CUSTOM: "custom",
}


# Build the popup tree. The owning `EditorPlugin` is responsible for
# connecting `id_pressed` to its handler and registering the popup
# with `add_tool_submenu_item("Playloop", popup)`.
#
# Returns a freshly-allocated PopupMenu. The env submenu is added as a
# child of the returned popup so caller doesn't have to wire it.
static func build_popup() -> PopupMenu:
    var popup := PopupMenu.new()
    popup.name = "PlayloopMenu"

    popup.add_item("Settings…", ID_SETTINGS)
    popup.add_item("Send Test Event", ID_SEND_TEST_EVENT)

    popup.add_separator()

    # Env submenu: built separately, attached as a child, then
    # referenced by name via `add_submenu_item`. Godot 4.4 wires the
    # popup by node name so the name MUST match.
    var env_submenu := PopupMenu.new()
    env_submenu.name = ENV_SUBMENU_NODE_NAME
    env_submenu.add_radio_check_item("Production", ID_ENV_PRODUCTION)
    env_submenu.add_radio_check_item("Demo", ID_ENV_DEMO)
    env_submenu.add_radio_check_item("Dev", ID_ENV_DEV)
    env_submenu.add_radio_check_item("Custom…", ID_ENV_CUSTOM)
    popup.add_child(env_submenu)
    popup.add_submenu_item("Set Environment", ENV_SUBMENU_NODE_NAME)

    popup.add_separator()

    popup.add_item("Create Default Settings Asset", ID_CREATE_SETTINGS)
    popup.add_item("Reveal Settings Asset", ID_REVEAL_SETTINGS)

    popup.add_separator()

    # Docs submenu: Open Docs + Open Roadmap, grouped above the
    # per-game dashboard link. Same child-attach + name-reference
    # pattern as the env submenu: submenu item presses surface through
    # the parent popup's `id_pressed`, so the existing dispatch in
    # `plugin.gd` keeps working unchanged.
    var docs_submenu := PopupMenu.new()
    docs_submenu.name = DOCS_SUBMENU_NODE_NAME
    docs_submenu.add_item("Open Docs", ID_OPEN_DOCS)
    docs_submenu.add_item("Open Roadmap", ID_OPEN_ROADMAP)
    popup.add_child(docs_submenu)
    popup.add_submenu_item("Docs", DOCS_SUBMENU_NODE_NAME)

    popup.add_item("Open Dashboard for This Game", ID_OPEN_DASHBOARD)
    popup.add_item("Open GitHub Repo", ID_OPEN_REPO)

    return popup


# Refresh dynamic state (disabled flags, env radio checks) on the
# popup based on the current PlayloopSettings.tres state. Called by
# `plugin.gd` from `popup.about_to_popup`.
static func refresh_popup(popup: PopupMenu) -> void:
    var settings: Resource = PlayloopSettingsLoaderScript.load_existing()
    var has_resource := settings != null
    var current_env := "dev"
    if has_resource:
        current_env = settings.environment

    _set_item_disabled_by_id(popup, ID_CREATE_SETTINGS, has_resource)
    _set_item_disabled_by_id(popup, ID_REVEAL_SETTINGS, not has_resource)
    # The dashboard deep-link slug resolves from the ingest key (we don't
    # store a slug), so gate on having a configured key rather than a slug.
    var has_key: bool = has_resource and settings.api_key.strip_edges() != ""
    _set_item_disabled_by_id(popup, ID_OPEN_DASHBOARD, not has_key)
    # Send Test Event needs both a playing scene AND a registered
    # Playloop client. We can cheaply check the scene state here; the
    # client-presence check fires inside the handler so the menu item
    # stays enabled (with a helpful dialog explaining what's missing)
    # while a scene is running but configure() hasn't fired yet.
    _set_item_disabled_by_id(popup, ID_SEND_TEST_EVENT, not EditorInterface.is_playing_scene())

    # Env submenu: radio check mirror.
    var env_submenu := popup.get_node_or_null(ENV_SUBMENU_NODE_NAME)
    if env_submenu is PopupMenu:
        for id in _ENV_LABELS.keys():
            var idx: int = env_submenu.get_item_index(id)
            if idx >= 0:
                env_submenu.set_item_checked(idx, _ENV_LABELS[id] == current_env)


# Resolve the human-readable env string for a given menu ID. Used by
# the handler when the user picks Production / Demo / Dev from
# the submenu. Custom returns "custom". The handler prompts for the
# override string separately.
static func env_for_id(id: int) -> String:
    return _ENV_LABELS.get(id, "")


# Helper: set item-disabled state by ID rather than index.
static func _set_item_disabled_by_id(popup: PopupMenu, id: int, disabled: bool) -> void:
    var idx: int = popup.get_item_index(id)
    if idx < 0:
        return
    popup.set_item_disabled(idx, disabled)
