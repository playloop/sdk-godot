class_name PlayloopDiscordApi
extends RefCounted

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")

var _http

# Discord relay secret, sent as the x-playloop-secret header on Discord
# ingest calls. Copy it from Connections > Discord on playloop.gg (it's
# shown once; rotate it there any time). Set client-wide via
# configure({ "relay_secret": ... }) or per call on ingest()'s options.
var _relay_secret: String = ""


func _init(http, relay_secret: String = "") -> void:
    _http = http
    _relay_secret = relay_secret


# `options` keys: channel_id (required), game (required), thread_id (optional),
# relay_secret (optional; overrides the client-level value for this call).
func ingest(options: Dictionary) -> Variant:
    var channel_id: String = options.get("channel_id", "")
    var game: String = options.get("game", "")
    if channel_id == "":
        return PlayloopErrorScript.new("channel_id is required.", 0, null)
    if game == "":
        return PlayloopErrorScript.new("game is required.", 0, null)

    var body: Dictionary = {
        "channel_id": channel_id,
        "game": game,
    }
    if options.has("thread_id"):
        body["thread_id"] = options["thread_id"]

    # The relay secret rides ONLY this request, and only when one is
    # available (per-call wins over client-level). Missing secret sends
    # no header; the server decides whether to accept the call.
    var relay_secret: String = options.get("relay_secret", _relay_secret)
    var extra_headers: Dictionary = {}
    if relay_secret != "":
        extra_headers["x-playloop-secret"] = relay_secret
    return await _http.request_json("POST", "/api/webhooks/discord", body, extra_headers)
