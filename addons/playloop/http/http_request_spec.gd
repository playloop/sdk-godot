class_name PlayloopHttpRequest
extends RefCounted

# Transport-agnostic request descriptor, analogous to HttpRequestSpec in the
# Unity SDK. Built by the dispatcher, consumed by an IHttpHandler-like impl.

var method: String = "GET"
var url: String = ""
var headers: Dictionary = {}

# Set when the body is JSON. Bytes are pre-encoded UTF-8.
var json_body: PackedByteArray = PackedByteArray()
var has_json_body: bool = false

# Multipart form fields (string -> string).
var form_fields: Dictionary = {}

# Multipart file uploads. Each entry is { field_name, file_name, bytes (PackedByteArray), mime }.
var files: Array[Dictionary] = []


static func make_json(p_method: String, p_url: String, p_headers: Dictionary, p_body_bytes: PackedByteArray) -> PlayloopHttpRequest:
    var req := PlayloopHttpRequest.new()
    req.method = p_method
    req.url = p_url
    req.headers = p_headers
    req.json_body = p_body_bytes
    req.has_json_body = true
    return req


static func make_multipart(p_method: String, p_url: String, p_headers: Dictionary, p_fields: Dictionary, p_files: Array) -> PlayloopHttpRequest:
    var req := PlayloopHttpRequest.new()
    req.method = p_method
    req.url = p_url
    req.headers = p_headers
    req.form_fields = p_fields
    req.files.assign(p_files)
    return req


static func make_simple(p_method: String, p_url: String, p_headers: Dictionary) -> PlayloopHttpRequest:
    var req := PlayloopHttpRequest.new()
    req.method = p_method
    req.url = p_url
    req.headers = p_headers
    return req
