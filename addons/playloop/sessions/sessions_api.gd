class_name PlayloopSessionsApi
extends RefCounted

# Upload + inspect playtest sessions. Mirrors the surface of the TS/Python/C#
# SDKs. Each public method is async: await the result.
# Errors are returned as PlayloopError instances (check with `is PlayloopError`)
# rather than thrown. GDScript user code has no exception flow.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")

var _http


func _init(http) -> void:
    _http = http


# Ingest from raw bytes. `options` keys: title, tester_handle, source, file_name.
func ingest_bytes(bytes: PackedByteArray, game: String, options: Dictionary = {}) -> Variant:
    if game == "":
        return PlayloopErrorScript.new("game is required.", 0, null)
    var fields := { "game": game }
    if options.has("title"):         fields["title"] = options["title"]
    if options.has("tester_handle"): fields["testerHandle"] = options["tester_handle"]
    if options.has("source"):        fields["source"] = options["source"]
    var file_name: String = options.get("file_name", "session.bin")
    var files: Array = [{
        "field_name": "session",
        "file_name": file_name,
        "bytes": bytes,
        "mime": "application/octet-stream",
    }]
    return await _http.request_multipart("POST", "/api/sessions", fields, files)


# Ingest from a Godot resource path (`res://...`) or absolute filesystem path.
# Reads the file synchronously then forwards to ingest_bytes.
func ingest_file(path: String, game: String, options: Dictionary = {}) -> Variant:
    if path == "":
        return PlayloopErrorScript.new("path is required.", 0, null)
    var file := FileAccess.open(path, FileAccess.READ)
    if file == null:
        var err := FileAccess.get_open_error()
        return PlayloopErrorScript.new(
            "Failed to open %s (error %d)" % [path, err], 0, null)
    var bytes := file.get_buffer(file.get_length())
    file.close()
    if not options.has("file_name"):
        options["file_name"] = path.get_file()
    return await ingest_bytes(bytes, game, options)


func list(options: Dictionary = {}) -> Variant:
    var query := ""
    if options.has("limit"):  query = _append_query(query, "limit", str(options["limit"]))
    if options.has("offset"): query = _append_query(query, "offset", str(options["offset"]))
    if options.has("game"):   query = _append_query(query, "game", options["game"])
    var path := "/api/sessions"
    if query != "":
        path += "?" + query
    return await _http.request_json("GET", path)


func get_session(session_id: String) -> Variant:
    if session_id == "":
        return PlayloopErrorScript.new("session_id is required.", 0, null)
    return await _http.request_json(
        "GET", "/api/sessions/%s" % session_id.uri_encode())


func analyze(session_id: String) -> Variant:
    if session_id == "":
        return PlayloopErrorScript.new("session_id is required.", 0, null)
    return await _http.request_json(
        "POST", "/api/analyze/%s" % session_id.uri_encode())


static func _append_query(existing: String, key: String, value: String) -> String:
    var separator := "&" if existing != "" else ""
    return "%s%s%s=%s" % [existing, separator, key.uri_encode(), value.uri_encode()]
