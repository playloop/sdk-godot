class_name PlayloopError
extends RefCounted

# Carried out of `_dispatcher` whenever the API returns non-2xx OR a transport
# error occurs. Modeled on the TS/Python/C# SDKs' PlayloopError so cross-SDK
# code reviews map cleanly.

var message: String = ""
var status: int = 0          # HTTP status, or 0 for transport failures
var body: Variant = null     # parsed JSON body when available, otherwise raw text or null
var request_id: String = ""


func _init(p_message: String = "", p_status: int = 0, p_body: Variant = null, p_request_id: String = "") -> void:
    message = p_message
    status = p_status
    body = p_body
    request_id = p_request_id


func _to_string() -> String:
    var rid := " (request-id: %s)" % request_id if request_id != "" else ""
    return "PlayloopError[%d]: %s%s" % [status, message, rid]
