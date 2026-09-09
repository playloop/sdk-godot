class_name PlayloopHttpResponse
extends RefCounted

# Transport-agnostic response. status_code is 0 for transport failures that
# didn't make it to the server (DNS, connection refused, etc.).

var status_code: int = 0
var body: String = ""
var headers: Dictionary = {}  # lower-cased keys

# Underlying HTTPRequest result code when status_code == 0 (transport failed).
# -1 means "unset" (e.g. handler didn't populate it, or a non-Godot transport).
# Used by PlayloopRetryPolicy.is_retryable_transport() to decide whether the
# transport failure is a transient (retry) or terminal (give up) condition.
var transport_result: int = -1


func _init(p_status: int = 0, p_body: String = "", p_headers: Dictionary = {}, p_transport_result: int = -1) -> void:
    status_code = p_status
    body = p_body
    headers = p_headers
    transport_result = p_transport_result
