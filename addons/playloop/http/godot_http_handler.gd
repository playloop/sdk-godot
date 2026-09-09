class_name GodotHttpHandler
extends "res://addons/playloop/http/http_handler.gd"

const PlayloopHttpResponseScript = preload("res://addons/playloop/http/http_response.gd")

# Production HTTP transport. Spawns an HTTPRequest as a child of the SceneTree
# root for every call (parallel-safe) and awaits its request_completed signal.
# Works on every Godot 4 export target including Web (via HTTPRequest's
# fallback to the platform's fetch).

const _DEFAULT_TIMEOUT_S: float = 30.0

var _parent: Node = null
var _timeout_s: float = _DEFAULT_TIMEOUT_S


func _init(parent: Node, timeout_s: float = _DEFAULT_TIMEOUT_S) -> void:
    _parent = parent
    _timeout_s = timeout_s


func send(request):
    if _parent == null or not is_instance_valid(_parent):
        # Terminal: don't retry. RESULT_REQUEST_FAILED is intentionally NOT in
        # PlayloopRetryPolicy.RETRYABLE_RESULTS so the dispatcher gives up.
        return PlayloopHttpResponseScript.new(0, "Playloop HTTP parent node is invalid.", {}, HTTPRequest.RESULT_REQUEST_FAILED)

    var http_request := HTTPRequest.new()
    http_request.timeout = _timeout_s
    _parent.add_child(http_request)

    var headers_list: PackedStringArray = PackedStringArray()
    for k in request.headers:
        headers_list.append("%s: %s" % [k, request.headers[k]])

    var method := _method_to_enum(request.method)
    var body: PackedByteArray = PackedByteArray()

    if request.has_json_body:
        headers_list.append("Content-Type: application/json")
        body = request.json_body
    elif not request.files.is_empty() or not request.form_fields.is_empty():
        var boundary := "----PlayloopFormBoundary%s" % str(Time.get_ticks_msec())
        headers_list.append("Content-Type: multipart/form-data; boundary=%s" % boundary)
        body = _encode_multipart(boundary, request.form_fields, request.files)

    var err := http_request.request_raw(request.url, headers_list, method, body)
    if err != OK:
        http_request.queue_free()
        # Local dispatch failure (e.g. malformed URL), not a network transient,
        # so flag it as RESULT_REQUEST_FAILED to opt out of retry.
        return PlayloopHttpResponseScript.new(0, "HTTPRequest.request_raw failed (%d)" % err, {}, HTTPRequest.RESULT_REQUEST_FAILED)

    # Await completion, but never hang if the request node is torn down
    # mid-flight (its parent freed, or the SceneTree exiting on app quit).
    # Godot does not resume a coroutine awaiting a signal on a freed object, so
    # a naive `await http_request.request_completed` would leave the caller's
    # coroutine suspended forever. The awaiter races completion against the
    # node's tree_exiting so the caller ALWAYS resumes: the result array on
    # success, or null on abort.
    var result: Variant = await _ResponseAwaiter.new().wait(http_request)
    if is_instance_valid(http_request):
        http_request.queue_free()
    if result == null:
        # Torn down before completion. Terminal, so flag it RESULT_REQUEST_FAILED
        # to opt out of retry, matching the invalid-parent path above.
        return PlayloopHttpResponseScript.new(0, "HTTP request aborted before completion.", {}, HTTPRequest.RESULT_REQUEST_FAILED)

    var result_code: int = result[0]
    var response_code: int = result[1]
    var response_headers: PackedStringArray = result[2]
    var response_body: PackedByteArray = result[3]

    if result_code != HTTPRequest.RESULT_SUCCESS:
        # Carry the HTTPRequest result code through so PlayloopRetryPolicy can
        # decide whether to retry (RESULT_CANT_CONNECT / RESULT_TIMEOUT / etc.).
        return PlayloopHttpResponseScript.new(0, _result_to_string(result_code), {}, result_code)

    var headers_dict: Dictionary = {}
    for line in response_headers:
        var idx := line.find(":")
        if idx > 0:
            var name := line.substr(0, idx).strip_edges().to_lower()
            var value := line.substr(idx + 1).strip_edges()
            headers_dict[name] = value

    return PlayloopHttpResponseScript.new(response_code, response_body.get_string_from_utf8(), headers_dict)


func _method_to_enum(method: String) -> int:
    match method:
        "GET":    return HTTPClient.METHOD_GET
        "POST":   return HTTPClient.METHOD_POST
        "PUT":    return HTTPClient.METHOD_PUT
        "DELETE": return HTTPClient.METHOD_DELETE
        "PATCH":  return HTTPClient.METHOD_PATCH
        _:        return HTTPClient.METHOD_GET


func _result_to_string(code: int) -> String:
    match code:
        HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH: return "Chunked body size mismatch"
        HTTPRequest.RESULT_CANT_CONNECT:               return "Could not connect to host"
        HTTPRequest.RESULT_CANT_RESOLVE:               return "Could not resolve host"
        HTTPRequest.RESULT_CONNECTION_ERROR:           return "Connection error"
        HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:        return "TLS handshake failed"
        HTTPRequest.RESULT_NO_RESPONSE:                return "No response"
        HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:   return "Body size limit exceeded"
        HTTPRequest.RESULT_BODY_DECOMPRESS_FAILED:     return "Body decompression failed"
        HTTPRequest.RESULT_REQUEST_FAILED:             return "Request failed"
        HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN:    return "Cannot open download file"
        HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR:  return "Cannot write download file"
        HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:     return "Too many redirects"
        HTTPRequest.RESULT_TIMEOUT:                    return "Request timed out"
        _:                                             return "HTTPRequest failed (%d)" % code


func _encode_multipart(boundary: String, fields: Dictionary, files: Array) -> PackedByteArray:
    var buf := PackedByteArray()
    var crlf := "\r\n".to_utf8_buffer()

    for k in fields:
        buf.append_array(("--%s\r\n" % boundary).to_utf8_buffer())
        buf.append_array(('Content-Disposition: form-data; name="%s"\r\n\r\n' % k).to_utf8_buffer())
        buf.append_array(str(fields[k]).to_utf8_buffer())
        buf.append_array(crlf)

    for f in files:
        var field_name: String = f.get("field_name", "file")
        var file_name: String = f.get("file_name", "upload.bin")
        var mime: String = f.get("mime", "application/octet-stream")
        var bytes: PackedByteArray = f.get("bytes", PackedByteArray())
        buf.append_array(("--%s\r\n" % boundary).to_utf8_buffer())
        buf.append_array(('Content-Disposition: form-data; name="%s"; filename="%s"\r\n' % [field_name, file_name]).to_utf8_buffer())
        buf.append_array(("Content-Type: %s\r\n\r\n" % mime).to_utf8_buffer())
        buf.append_array(bytes)
        buf.append_array(crlf)

    buf.append_array(("--%s--\r\n" % boundary).to_utf8_buffer())
    return buf


# Resolves an HTTPRequest to its `request_completed` result array, but settles
# to null instead of hanging if the node exits the tree first (parent freed /
# app quitting). Whichever of the two signals fires first wins; the loser is a
# guarded no-op. RefCounted so it frees once the await returns.
class _ResponseAwaiter:
    extends RefCounted

    signal _settled(result: Variant)

    var _done: bool = false

    func wait(http_request: HTTPRequest) -> Variant:
        http_request.request_completed.connect(_on_completed, CONNECT_ONE_SHOT)
        http_request.tree_exiting.connect(_on_aborted, CONNECT_ONE_SHOT)
        var result: Variant = await _settled
        # Drop whichever one-shot didn't fire so no stale connection lingers on
        # the node (or dangles once this awaiter frees). On the abort path the
        # node is mid-teardown, so guard on validity.
        if is_instance_valid(http_request):
            if http_request.request_completed.is_connected(_on_completed):
                http_request.request_completed.disconnect(_on_completed)
            if http_request.tree_exiting.is_connected(_on_aborted):
                http_request.tree_exiting.disconnect(_on_aborted)
        return result

    func _on_completed(result_code: int, response_code: int, headers: PackedStringArray, body: PackedByteArray) -> void:
        if _done:
            return
        _done = true
        _settled.emit([result_code, response_code, headers, body])

    func _on_aborted() -> void:
        if _done:
            return
        _done = true
        _settled.emit(null)
