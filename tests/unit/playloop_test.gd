extends "res://tests/support/test_suite.gd"

# Construction + namespace tests for the Playloop class.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")


func _make_test_node() -> Node:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    return node


func test_configure_exposes_namespaces() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({ "api_key": "pl_ik_test", "http": MockHandlerScript.new() })
    assert_not_null(client.sessions, "sessions namespace must be set")
    assert_not_null(client.telemetry, "telemetry namespace must be set")
    assert_not_null(client.discord, "discord namespace must be set")
    assert_true(client.is_configured(), "is_configured() must return true")
    client.close()
    node.queue_free()


func test_configure_without_api_key_does_not_configure() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({ "http": MockHandlerScript.new() })
    assert_false(client.is_configured(), "missing api_key must leave client unconfigured")
    node.queue_free()


func test_close_is_idempotent() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    client.configure({ "api_key": "pl_ik_test", "http": MockHandlerScript.new() })
    client.close()
    client.close()  # must not crash
    node.queue_free()


func test_configure_with_invalid_parent_does_not_crash() -> void:
    var node := _make_test_node()
    var client := PlayloopScript.new(node)
    node.queue_free()  # invalidate the parent
    # Wait a frame so the node is actually freed before we configure
    await Engine.get_main_loop().process_frame
    client.configure({ "api_key": "pl_ik_test", "http": MockHandlerScript.new() })
    assert_false(client.is_configured(), "invalid parent should leave client unconfigured")
