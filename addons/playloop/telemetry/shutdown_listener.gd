class_name PlayloopShutdownListener
extends Node

# Internal Node that fires a callback on NOTIFICATION_WM_CLOSE_REQUEST
# so the SDK can auto-flush the session-summary accumulator before
# Godot tears down the window.
#
# Godot 4 sends NOTIFICATION_WM_CLOSE_REQUEST to every Node in the tree
# when the OS asks the window to close (red X, Cmd-Q, ALT-F4). The SDK's
# Playloop / SummaryApi instances are RefCounted (no _notification of
# their own), so this Node subclass owns the OS hook and calls back via
# the callable supplied at construction.
#
# Lifecycle is parallel to the focus listener:
#   • added as a child of the host Node by Playloop.configure()
#   • queue_free()'d by Playloop.close()
#
# IMPORTANT: For NOTIFICATION_WM_CLOSE_REQUEST to fire on the host node,
# the project's quit_mode needs to be `quit-on-go-back` or
# `disabled-but-quit-on-go-back`. The default `quit` mode does the
# close synchronously without dispatching the notification first.
# Consumers who want auto-flush guarantees should set
# `ProjectSettings.set_setting("application/config/quit_on_go_back", true)`
# or handle window-close on their main scene and call
# `client.close()` themselves.

var _on_close_request: Callable


func _init(on_close_request: Callable) -> void:
    _on_close_request = on_close_request


func _notification(what: int) -> void:
    if what == NOTIFICATION_WM_CLOSE_REQUEST:
        if _on_close_request.is_valid():
            _on_close_request.call()
