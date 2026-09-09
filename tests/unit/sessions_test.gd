extends "res://tests/support/test_suite.gd"

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")

const SAMPLE_SESSION_JSON := '{"id":"ses_1","gameId":"game_1","userId":"user_1","title":"sample","testerHandle":null,"source":"manual","status":"analyzed","recordedAt":0,"createdAt":0,"durationSec":120,"insights":[]}'


func _new_client(handler) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    client.configure({
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
    })
    return client


func test_ingest_bytes_posts_multipart_with_all_fields() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)
    var bytes := PackedByteArray([1, 2, 3, 4])
    var result = await client.sessions.ingest_bytes(bytes, "necromancers-army", {
        "title": "Boss-fight playtest #4",
        "tester_handle": "tester_07",
    })
    assert_false(result is PlayloopError)
    assert_str_eq(result["id"], "ses_1")
    assert_eq(handler.feature_calls().size(), 1)
    assert_str_eq(handler.feature_calls()[0]["method"], "POST")
    assert_contains(handler.feature_calls()[0]["url"], "/api/sessions")

    var fields: Dictionary = handler.feature_calls()[0]["form_fields"]
    assert_str_eq(fields["game"], "necromancers-army")
    assert_str_eq(fields["title"], "Boss-fight playtest #4")
    assert_str_eq(fields["testerHandle"], "tester_07")

    var files: Array = handler.feature_calls()[0]["files"]
    assert_eq(files.size(), 1)
    assert_str_eq(files[0]["field_name"], "session")
    assert_str_eq(files[0]["file_name"], "session.bin")  # default when not provided


func test_ingest_bytes_requires_game() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)
    var result = await client.sessions.ingest_bytes(PackedByteArray([0]), "")
    assert_is_error(result)


func test_ingest_bytes_explicit_filename_wins() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)
    await client.sessions.ingest_bytes(
        PackedByteArray([0]), "g", { "file_name": "custom-name.mp4" })
    assert_str_eq(handler.feature_calls()[0]["files"][0]["file_name"], "custom-name.mp4")


func test_ingest_file_reads_from_disk_and_infers_filename() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)

    var path := "user://playloop_test_session.bin"
    var file := FileAccess.open(path, FileAccess.WRITE)
    file.store_buffer("hello-from-disk".to_utf8_buffer())
    file.close()

    await client.sessions.ingest_file(path, "g")
    var sent: PackedByteArray = handler.feature_calls()[0]["files"][0]["bytes"]
    assert_str_eq(sent.get_string_from_utf8(), "hello-from-disk")
    assert_str_eq(
        handler.feature_calls()[0]["files"][0]["file_name"],
        "playloop_test_session.bin")

    DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func test_ingest_file_missing_returns_error() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)
    var result = await client.sessions.ingest_file("user://does_not_exist.bin", "g")
    assert_is_error(result)


func test_list_with_query_params() -> void:
    var handler := MockHandlerScript.returns_json("[]")
    var client := _new_client(handler)
    await client.sessions.list({ "limit": 10, "offset": 20, "game": "g" })
    var url: String = handler.feature_calls()[0]["url"]
    assert_contains(url, "limit=10")
    assert_contains(url, "offset=20")
    assert_contains(url, "game=g")


func test_list_without_options_omits_query() -> void:
    var handler := MockHandlerScript.returns_json("[]")
    var client := _new_client(handler)
    await client.sessions.list()
    assert_str_eq(handler.feature_calls()[0]["url"], "https://api.test.playloop.gg/api/sessions")


func test_get_session_requires_id() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)
    var result = await client.sessions.get_session("")
    assert_is_error(result)


func test_get_session_url_encodes_id() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)
    await client.sessions.get_session("ses with space")
    assert_str_eq(
        handler.feature_calls()[0]["url"],
        "https://api.test.playloop.gg/api/sessions/ses%20with%20space")


func test_analyze_posts_to_correct_url() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)
    await client.sessions.analyze("ses_abc")
    assert_str_eq(handler.feature_calls()[0]["method"], "POST")
    assert_str_eq(
        handler.feature_calls()[0]["url"],
        "https://api.test.playloop.gg/api/analyze/ses_abc")


func test_analyze_requires_id() -> void:
    var handler := MockHandlerScript.returns_json(SAMPLE_SESSION_JSON)
    var client := _new_client(handler)
    var result = await client.sessions.analyze("")
    assert_is_error(result)
