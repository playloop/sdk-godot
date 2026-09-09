class_name PlayloopHttpHandler
extends RefCounted

# Base class for HTTP transports. GDScript doesn't have interfaces so this is
# the conventional pattern: subclass and override `send`. Production code uses
# `GodotHttpHandler` (HTTPRequest-backed); tests inject `MockHttpHandler`.
#
# `send` is async (uses `await` internally): callers must `await` the result.

func send(_request):
    push_error("PlayloopHttpHandler.send() must be overridden by a subclass.")
    return null


# Subclasses with resources to release should override this.
func close() -> void:
    pass
