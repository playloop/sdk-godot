class_name PlayloopFocusListener
extends Node

# Internal Node that forwards application focus changes to the telemetry API.
#
# Godot 4 fires NOTIFICATION_APPLICATION_FOCUS_IN / NOTIFICATION_APPLICATION_FOCUS_OUT
# on every Node in the tree when the OS window gains/loses focus. The SDK's
# telemetry API is a RefCounted (no _notification of its own), so this Node
# subclass owns the OS hook and calls back into telemetry via the callbacks
# supplied at construction time.
#
# Lifecycle is parallel to the auto-batch Timer:
#   • added as a child of the host Node by PlayloopTelemetryApi._init()
#   • queue_free()'d by PlayloopTelemetryApi.stop_auto_batch() (and via
#     client.close(), which calls stop_auto_batch under the hood).
#
# We intentionally activate the listener immediately on construction. Focus
# tracking must work for every consumer of the SDK without forcing them to
# wire anything. Heartbeat / batching cadence is unchanged.

var _on_focus_lost: Callable
var _on_focus_gained: Callable


func _init(on_focus_lost: Callable, on_focus_gained: Callable) -> void:
    _on_focus_lost = on_focus_lost
    _on_focus_gained = on_focus_gained


func _notification(what: int) -> void:
    if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
        if _on_focus_lost.is_valid():
            _on_focus_lost.call()
    elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
        if _on_focus_gained.is_valid():
            _on_focus_gained.call()
