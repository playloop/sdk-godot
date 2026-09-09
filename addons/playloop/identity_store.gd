class_name PlayloopIdentityStore
extends RefCounted

# Cross-game player identity storage for the Godot SDK.
#
# Two pieces of opt-in identity state persist across sessions:
#
#   * linked_id     : caller-supplied identity (email, account id, etc.).
#   * consent_level : player's tracking preference. One of
#                     "anonymous" | "studio-wide" | "cross-platform" | "opt-out".
#                     Defaults to "anonymous".
#
# Storage backs to "user://playloop_identity.cfg" via ConfigFile so the
# values survive process exits. A failed write (read-only sandbox) falls
# through to a static dictionary so the SDK never raises on persistence.

const _CONFIG_PATH := "user://playloop_identity.cfg"
const _SECTION := "identity"
const _LINKED_ID_KEY := "linked_id"
const _CONSENT_KEY := "consent_level"

const DEFAULT_CONSENT := "anonymous"

# Per-process fallback. Cleared by Godot when the project exits.
static var _memory: Dictionary = {}


static func _load_config() -> ConfigFile:
	var cfg := ConfigFile.new()
	if FileAccess.file_exists(_CONFIG_PATH):
		var err := cfg.load(_CONFIG_PATH)
		if err != OK:
			# Corrupt file. Start fresh, don't propagate.
			cfg = ConfigFile.new()
	return cfg


static func _save_config(cfg: ConfigFile) -> bool:
	var err := cfg.save(_CONFIG_PATH)
	return err == OK


static func get_linked_id() -> String:
	var cfg := _load_config()
	var value: String = cfg.get_value(_SECTION, _LINKED_ID_KEY, _memory.get(_LINKED_ID_KEY, ""))
	if typeof(value) != TYPE_STRING:
		return ""
	return value


static func set_linked_id(linked_id) -> void:
	var cfg := _load_config()
	if linked_id == null:
		cfg.erase_section_key(_SECTION, _LINKED_ID_KEY)
		_memory.erase(_LINKED_ID_KEY)
	else:
		var s := String(linked_id).strip_edges()
		if s.is_empty():
			cfg.erase_section_key(_SECTION, _LINKED_ID_KEY)
			_memory.erase(_LINKED_ID_KEY)
		else:
			cfg.set_value(_SECTION, _LINKED_ID_KEY, s)
			_memory[_LINKED_ID_KEY] = s
	if not _save_config(cfg):
		# Fallback already updated above.
		pass


static func get_consent() -> String:
	var cfg := _load_config()
	var raw: String = cfg.get_value(_SECTION, _CONSENT_KEY, _memory.get(_CONSENT_KEY, ""))
	if raw == "anonymous" or raw == "studio-wide" or raw == "cross-platform" or raw == "opt-out":
		return raw
	return DEFAULT_CONSENT


static func set_consent(level: String) -> void:
	var cfg := _load_config()
	var value: String = level if not level.is_empty() else DEFAULT_CONSENT
	cfg.set_value(_SECTION, _CONSENT_KEY, value)
	_memory[_CONSENT_KEY] = value
	if not _save_config(cfg):
		pass


# Test-only. Clear both backing stores.
static func _reset_for_tests() -> void:
	_memory.clear()
	if FileAccess.file_exists(_CONFIG_PATH):
		var dir := DirAccess.open("user://")
		if dir:
			dir.remove("playloop_identity.cfg")
