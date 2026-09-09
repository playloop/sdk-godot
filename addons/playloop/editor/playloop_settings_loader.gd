@tool
extends RefCounted

# Loader / bootstrapper for the editor-authored PlayloopSettings.tres
# resource. Centralizes the "does it exist? if not, create it" logic
# so every editor surface (menu, Settings window) can ask one place.
#
# The loader is deliberately scoped to the editor. The runtime
# `Playloop.configure(Dictionary)` API does not call this. Wiring the
# runtime to fall back on the resource is a separate, larger change
# (see editor UX plan).

const PlayloopSettingsScript = preload("res://addons/playloop/PlayloopSettings.gd")

const DEFAULT_PATH := "res://addons/playloop/PlayloopSettings.tres"


# Returns the PlayloopSettings at `path` if one exists, else null.
# Never creates a new resource: callers explicitly opt into
# `create_default()` when they want the asset bootstrapped.
static func load_existing(path: String = DEFAULT_PATH) -> Resource:
    if not exists(path):
        return null
    var res := ResourceLoader.load(path)
    if res is PlayloopSettings:
        return res
    return null


# Returns the resource at `path`, creating + saving a default
# instance if none exists. Used by editor surfaces that want a
# guaranteed-present resource handle (e.g. the Settings window's
# "Create Default Settings Asset" CTA).
static func load_or_create(path: String = DEFAULT_PATH) -> Resource:
    var existing := load_existing(path)
    if existing != null:
        return existing
    return create_default(path)


# Force-create a fresh default settings resource and save it to
# `path`. Overwrites any non-PlayloopSettings asset at that path.
# The caller is responsible for confirming first.
static func create_default(path: String = DEFAULT_PATH) -> Resource:
    var res: Resource = PlayloopSettingsScript.new()
    res.resource_path = path
    var err := ResourceSaver.save(res, path)
    if err != OK:
        push_error("PlayloopSettingsLoader.create_default(): ResourceSaver.save() returned %s for %s" % [err, path])
        return null
    # Refresh the FileSystem so the new asset shows up in the dock
    # without requiring a manual rescan.
    if Engine.is_editor_hint():
        var fs := EditorInterface.get_resource_filesystem()
        if fs != null:
            fs.scan()
    return res


# Persist edits made by the editor surfaces back to disk. Returns
# the ResourceSaver error code (`OK` on success).
static func save(res: Resource, path: String = DEFAULT_PATH) -> int:
    if res == null:
        return ERR_INVALID_PARAMETER
    if res.resource_path == "":
        res.resource_path = path
    return ResourceSaver.save(res, res.resource_path)


# True iff a file exists at `path`. Wrapper so callers don't have to
# remember the FileAccess incantation.
static func exists(path: String = DEFAULT_PATH) -> bool:
    return FileAccess.file_exists(path)
