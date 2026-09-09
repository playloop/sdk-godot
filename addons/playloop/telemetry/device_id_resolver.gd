class_name PlayloopDeviceIdResolver
extends RefCounted

# Resolves a stable per-device identifier for telemetry session attribution.
#
# Stamping a *consistent* device id is what lets the dashboard collapse "same
# machine, multiple launches" into one device row. Before this helper existed,
# every consumer had to wire their own id resolution, and several shipped
# games that randomly minted a fresh UUID per launch, which fragmented the
# dashboard view of their own players. This module centralizes the right
# behaviour so the default is sane.
#
# Resolution order:
#   1. `OS.get_unique_id()`: a Godot 4 primitive that returns a stable,
#      OS-derived machine id on most desktop + mobile platforms (Windows
#      MachineGuid, macOS hardware UUID, Android Settings.Secure.ANDROID_ID,
#      iOS identifierForVendor). Returns "" on Web exports and a handful of
#      platforms where the engine has no stable hook.
#   2. A persisted GUID at `user://playloop_device_id`. Survives across
#      launches on the same user-data directory.
#   3. Generate a random 32-char hex id, persist it, return it.
#
# When `OS.get_unique_id()` returns a value, we *also* mirror it to the
# persisted file so a developer can inspect or delete the id without poking
# into platform-specific storage. The persisted file is always the source of
# truth on re-reads. If step 1 returns the same value next launch, the file
# is just overwritten with the identical bytes.
#
# Consumers who want their own id can keep passing `device_id` explicitly to
# `Playloop.configure({...})`. That path remains untouched.

const PERSISTED_PATH := "user://playloop_device_id"


# Resolve a device id using the layered fallback described above. Always
# returns a non-empty string.
static func resolve_device_id() -> String:
    var hw_id: String = OS.get_unique_id()
    if hw_id != "":
        # Mirror the OS-derived id to disk so it's inspectable by the dev.
        # Write failures are non-fatal. The OS id alone is enough.
        _write_persisted(hw_id)
        return hw_id

    var persisted: String = _read_persisted()
    if persisted != "":
        return persisted

    var generated: String = _generate_random_id()
    _write_persisted(generated)
    return generated


# Returns the contents of `user://playloop_device_id`, or "" if the file
# doesn't exist, is empty, or can't be read.
static func _read_persisted() -> String:
    if not FileAccess.file_exists(PERSISTED_PATH):
        return ""
    var file := FileAccess.open(PERSISTED_PATH, FileAccess.READ)
    if file == null:
        return ""
    var contents := file.get_as_text().strip_edges()
    file.close()
    return contents


# Writes `value` to `user://playloop_device_id`. Silent on failure. Callers
# fall back to in-memory use of the id either way.
static func _write_persisted(value: String) -> void:
    var file := FileAccess.open(PERSISTED_PATH, FileAccess.WRITE)
    if file == null:
        return
    file.store_string(value)
    file.close()


# Generates a 32-char hex id from 16 random bytes via `Crypto.generate_random_bytes`.
# Crypto is preferred over `randi()` here because the resolver runs once at
# startup and we want a strong-enough id to not collide across the install
# base even on platforms with weak `randi()` seeding.
static func _generate_random_id() -> String:
    var crypto := Crypto.new()
    var bytes: PackedByteArray = crypto.generate_random_bytes(16)
    return bytes.hex_encode()
