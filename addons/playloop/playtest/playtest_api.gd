class_name PlayloopPlaytestApi
extends RefCounted

# Tester Keys correlation: Godot SDK.
#
# Mirrors the TS / Python / Unity contract. The tester pastes their
# `pl_tt_...` claim token into your game once; the SDK calls
# `link_tester()` to bind their device to the handle they picked at
# redemption. From that point on, every track() event from this device
# auto-tags with the tester's handle server-side.
#
# game_id resolution: the ingest key identifies the game, so the SDK
# resolves the game_id from the key (PlayloopGameResolver). There is no
# per-call game_id override. The key is the single source of truth. When
# the key can't be resolved, the methods return a PlayloopError.
#
# All three methods return `Variant`:
#   - On success: a Dictionary (parsed JSON response).
#   - On failure: a PlayloopError instance. Callers check
#       `if result is PlayloopError: …`
#
# Errors of note (check `result.body.get("reason")`):
#   - "unknown" (404): uniform rejection covering bad token, wrong
#     game, wrong device, and token-bound-elsewhere. The server
#     deliberately collapses these so response codes can't be used to
#     probe the token namespace.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const PlayloopDeviceIdResolverScript = preload("res://addons/playloop/telemetry/device_id_resolver.gd")

var _http
var _resolver = null
var _default_device_id: String = ""


func _init(http, resolver, default_device_id: String) -> void:
    _http = http
    _resolver = resolver
    _default_device_id = default_device_id


# Bind this device to the tester who redeemed `claim_token`.
#
# options:
#   claim_token (required):        pl_tt_... string
#   device_id (optional):          overrides the resolved device id
#
# Returns Dictionary on success: { ok, alreadyLinked, handle, claimedAt }.
# Returns PlayloopError on failure.
func link_tester(options: Dictionary) -> Variant:
    var claim_token: String = options.get("claim_token", "")
    if claim_token == "":
        return PlayloopErrorScript.new("claim_token is required.", 0, null)

    var game_id = await _resolve_game_id()
    if game_id is PlayloopErrorScript:
        return game_id

    var device_id := _resolve_device_id(options)

    var body: Dictionary = {
        "claimToken": claim_token,
        "gameId": game_id,
        "deviceId": device_id,
    }
    return await _http.request_json("POST", "/api/telemetry/claim", body)


# Query whether this device is currently linked to a Playloop tester.
#
# options:
#   device_id (optional):          overrides the resolved device id
#
# Returns Dictionary on success: { linked: bool, handle?: String, claimedAt?: int }.
# Returns PlayloopError on failure.
func get_current_tester(options: Dictionary = {}) -> Variant:
    var game_id = await _resolve_game_id()
    if game_id is PlayloopErrorScript:
        return game_id

    var device_id := _resolve_device_id(options)

    var path := "/api/telemetry/tester?gameId=%s&deviceId=%s" % [
        game_id.uri_encode(),
        device_id.uri_encode(),
    ]
    return await _http.request_json("GET", path, null)


# Clear the (game_id, device_id) → handle binding for this device.
#
# options:
#   claim_token (required):        pl_tt_... string; SAME token used in link_tester
#   device_id (optional):          overrides the resolved device id
#
# Returns Dictionary on success: { ok: bool, unlinked: bool }.
# Returns PlayloopError on failure.
#
# The unlink endpoint requires the original claim_token (the SDK had it
# from link_tester time). Without it, knowing (game_id, device_id) from
# an exported CSV / audit row would have let a griefer break attribution.
func unlink_tester(options: Dictionary = {}) -> Variant:
    var claim_token: String = options.get("claim_token", "")
    if claim_token == "":
        return PlayloopErrorScript.new("claim_token is required.", 0, null)

    var game_id = await _resolve_game_id()
    if game_id is PlayloopErrorScript:
        return game_id

    var device_id := _resolve_device_id(options)

    var body: Dictionary = {
        "claimToken": claim_token,
        "gameId": game_id,
        "deviceId": device_id,
    }
    return await _http.request_json("DELETE", "/api/telemetry/claim", body)


# ──────────────────────────── internals ────────────────────────────


# Resolve the game_id from the ingest key (via the resolver). Returns the
# resolved id String, or a PlayloopError when the key can't be resolved to
# a game (offline / invalid key).
func _resolve_game_id() -> Variant:
    if _resolver == null:
        return PlayloopErrorScript.new("game_id could not be resolved from the ingest key.", 0, null)
    var resolved: String = await _resolver.resolve_game_id()
    if resolved == "":
        push_error("Playloop: could not resolve the game from the ingest key. Check the key is valid and you're online.")
        return PlayloopErrorScript.new("game_id could not be resolved from the ingest key.", 0, null)
    return resolved


func _resolve_device_id(options: Dictionary) -> String:
    var per_call: String = options.get("device_id", "")
    if per_call != "":
        return per_call
    if _default_device_id != "":
        return _default_device_id
    return PlayloopDeviceIdResolverScript.resolve_device_id()
