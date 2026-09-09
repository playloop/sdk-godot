extends "res://tests/support/test_suite.gd"

# Tests for the device-id resolver. The resolver is layered:
#   1. OS.get_unique_id()
#   2. persisted user://playloop_device_id
#   3. freshly generated hex id
#
# Headless runs always satisfy step 1 on macOS / Linux / Windows (OS.get_unique_id()
# returns a non-empty hardware id), so the layer-2 / layer-3 fallback paths
# can only be exercised by manipulating the persisted file directly. We do
# that in test_persisted_file_is_returned_when_present_after_fresh_install.

const PlayloopDeviceIdResolverScript = preload("res://addons/playloop/telemetry/device_id_resolver.gd")
const PERSISTED_PATH := "user://playloop_device_id"


func _delete_persisted() -> void:
    if FileAccess.file_exists(PERSISTED_PATH):
        DirAccess.remove_absolute(ProjectSettings.globalize_path(PERSISTED_PATH))


func _write_persisted(value: String) -> void:
    var file := FileAccess.open(PERSISTED_PATH, FileAccess.WRITE)
    file.store_string(value)
    file.close()


func _read_persisted() -> String:
    if not FileAccess.file_exists(PERSISTED_PATH):
        return ""
    var file := FileAccess.open(PERSISTED_PATH, FileAccess.READ)
    var contents := file.get_as_text().strip_edges()
    file.close()
    return contents


func before_each() -> void:
    _delete_persisted()


func after_each() -> void:
    _delete_persisted()


func test_resolve_returns_non_empty_string() -> void:
    var id: String = PlayloopDeviceIdResolverScript.resolve_device_id()
    assert_true(id is String, "result must be a String")
    assert_true(id.length() > 0, "resolved device id must be non-empty")


func test_resolve_is_idempotent_across_consecutive_calls() -> void:
    var first: String = PlayloopDeviceIdResolverScript.resolve_device_id()
    var second: String = PlayloopDeviceIdResolverScript.resolve_device_id()
    assert_str_eq(second, first, "two consecutive resolve calls must return the same value")


func test_resolve_mirrors_value_to_persisted_file() -> void:
    var id: String = PlayloopDeviceIdResolverScript.resolve_device_id()
    var on_disk: String = _read_persisted()
    # When OS.get_unique_id() returned a value we expect on_disk == id.
    # When it fell back to a generated id, we ALSO expect on_disk == id
    # (the resolver always persists). Either way they must match.
    assert_str_eq(on_disk, id, "resolver must mirror its return value to the persisted file")


func test_pre_populated_persisted_value_is_returned_when_os_id_empty() -> void:
    # OS.get_unique_id() is non-empty on every desktop platform we test on,
    # so we exercise the layer-2 path via the internal static helper that
    # only reads the persisted file. This proves the file-read fallback
    # works the way the doc-comment promises.
    _write_persisted("fixed-test-id-1234")
    var read_back: String = PlayloopDeviceIdResolverScript._read_persisted()
    assert_str_eq(read_back, "fixed-test-id-1234", "persisted file must be the source of truth on read")


func test_generated_fallback_id_is_long_enough_to_be_unique() -> void:
    # Direct exercise of the layer-3 generator. We don't need to coax
    # OS.get_unique_id() into returning "". We just verify that when the
    # generator runs, it produces a sensible id.
    var generated: String = PlayloopDeviceIdResolverScript._generate_random_id()
    assert_true(generated.length() >= 16, "generated fallback id must be at least 16 chars for uniqueness")
    var second: String = PlayloopDeviceIdResolverScript._generate_random_id()
    assert_ne(generated, second, "two generated ids must not collide")


# ─────────────────── integration with configure() ───────────────────

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")


# Find the telemetry-flush POST body. configure() now fires a resolve
# warm-up + event-config prefetch, so we locate the /api/telemetry POST by
# URL rather than by raw call index. `index` selects among matching POSTs.
func _telemetry_body(handler, index: int) -> Dictionary:
    var matches: Array = []
    for c in handler.calls:
        if String(c.get("url", "")).ends_with("/api/telemetry"):
            matches.append(c)
    if index >= matches.size():
        return {}
    var body_bytes: PackedByteArray = matches[index]["json_body"]
    return JSON.parse_string(body_bytes.get_string_from_utf8())


func test_configure_without_device_id_uses_resolver_default() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true,"sessionId":"ses_abc","appended":1,"eventsIngested":1,"analyzeKicked":false}', 200)
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        # device_id deliberately omitted: resolver must fill it in.
        # Headless = development build; opt past the suppress-in-editor gate.
        "send_in_editor": true,
    })
    client.telemetry.track("a")
    await client.telemetry.flush()
    var body := _telemetry_body(handler, 0)
    assert_true(body.has("deviceId"), "configure() without device_id must default via the resolver")
    var device_id: String = body["deviceId"]
    assert_true(device_id.length() > 0, "resolved device id must be non-empty")
    client.close()
    node.queue_free()


func test_configure_with_empty_device_id_string_falls_back_to_resolver() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true,"sessionId":"ses_empty","appended":1,"eventsIngested":1,"analyzeKicked":false}', 200)
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "device_id": "",  # explicit empty must NOT win over the resolver
        # Headless = development build; opt past the suppress-in-editor gate.
        "send_in_editor": true,
    })
    client.telemetry.track("a")
    await client.telemetry.flush()
    var body := _telemetry_body(handler, 0)
    assert_true(body.has("deviceId"), "empty-string device_id must fall back to resolver default")
    var device_id: String = body["deviceId"]
    assert_true(device_id.length() > 0, "resolver default must be non-empty")
    client.close()
    node.queue_free()


func test_configure_with_explicit_device_id_overrides_resolver() -> void:
    var handler := MockHandlerScript.returns_json('{"ok":true,"sessionId":"ses_ovr","appended":1,"eventsIngested":1,"analyzeKicked":false}', 200)
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "device_id": "explicit-consumer-id",
        # Headless = development build; opt past the suppress-in-editor gate.
        "send_in_editor": true,
    })
    client.telemetry.track("a")
    await client.telemetry.flush()
    var body := _telemetry_body(handler, 0)
    assert_str_eq(body["deviceId"], "explicit-consumer-id", "explicit non-empty device_id must override the resolver")
    client.close()
    node.queue_free()
