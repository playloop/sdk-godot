extends "res://tests/support/test_suite.gd"

# Tests for the editor-authored PlayloopSettings resource → configure()
# Dictionary bridge, focused on the new auto-instrument + send_in_editor keys.

const SettingsScript = preload("res://addons/playloop/PlayloopSettings.gd")


func test_to_config_dict_includes_auto_instrument_defaults() -> void:
    var s = SettingsScript.new()
    var cfg: Dictionary = s.to_config_dict()
    assert_eq(cfg.get("send_in_editor"), false, "send_in_editor defaults to false")
    assert_eq(cfg.get("auto_instrument_scenes"), true)
    assert_eq(cfg.get("auto_instrument_idle"), true)
    assert_eq(cfg.get("auto_instrument_fps"), true)
    assert_eq(cfg.get("auto_instrument_memory"), false, "memory is opt-in")
    assert_eq(cfg.get("auto_instrument_idle_threshold_sec"), 0.0)
    assert_eq(cfg.get("auto_instrument_fps_drop_threshold"), 0.0)


func test_to_config_dict_reflects_overrides() -> void:
    var s = SettingsScript.new()
    s.send_in_editor = true
    s.auto_instrument_memory = true
    s.auto_instrument_fps = false
    s.auto_instrument_idle_threshold_sec = 45.0
    s.auto_instrument_fps_drop_threshold = 24.0
    var cfg: Dictionary = s.to_config_dict()
    assert_eq(cfg.get("send_in_editor"), true)
    assert_eq(cfg.get("auto_instrument_memory"), true)
    assert_eq(cfg.get("auto_instrument_fps"), false)
    assert_eq(cfg.get("auto_instrument_idle_threshold_sec"), 45.0)
    assert_eq(cfg.get("auto_instrument_fps_drop_threshold"), 24.0)


func test_environment_default_passes_sentinel_for_autoderive() -> void:
    # The resource defaults environment to "dev" (the sentinel) so
    # configure() auto-derives. A custom value flows through resolved.
    var s = SettingsScript.new()
    assert_str_eq(s.to_config_dict()["environment"], "dev")
    s.environment = "production"
    assert_str_eq(s.to_config_dict()["environment"], "production")
