class_name PlayloopGameResolver
extends RefCounted

# Resolves the game identity from the ingest key: Godot SDK.
#
# The per-game ingest key already identifies the game server-side, so the
# SDK no longer asks the dev for a slug or id. Instead it lazily hits
# `GET /api/telemetry/resolve` (auth: `Bearer <ingestKey>`, added by the
# dispatcher) once and caches the result for the lifetime of this client.
#
# Contract (identical across all 5 SDKs):
#
#   - Lazy + cached. The fetch fires on the first resolve() call (or a
#     constructor warm-up). The in-flight request is shared so concurrent
#     callers issue exactly one request; the result is cached for the
#     client's lifetime.
#   - Non-blocking + never raises. Telemetry never awaits this. The key
#     attributes the session server-side already. Consumers that DO need
#     the game identity (event-config, tester-keys) await resolve(), which
#     resolves to null on any failure (offline, invalid key, bad shape)
#     rather than returning a PlayloopError. The failure is cached so we
#     don't retry on the hot path.
#
# resolve() returns a Variant: a Dictionary { "game_id", "slug", "name" }
# on success, or null on any failure / empty resolve.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")

var _http
# The resolved game, or null after a failed/empty resolve.
var _result = null
# True once the first resolve attempt has settled (success OR failure).
var _resolved: bool = false
# Single-flight guard. GDScript is single-threaded so a bool is enough;
# concurrent resolve() callers wait on `refresh_done` from the holder
# node until the first completes.
var _in_flight: bool = false
var _signal_node: Object = null


func _init(http) -> void:
    _http = http


# Resolve the game identity from the ingest key. Cached after the first
# attempt; never returns a PlayloopError (returns null on any failure).
func resolve() -> Variant:
    if _resolved:
        return _result
    if _in_flight:
        if _signal_node == null:
            _signal_node = _build_signal_node()
        await _signal_node.refresh_done
        return _result
    _in_flight = true
    if _signal_node == null:
        _signal_node = _build_signal_node()
    await _fetch_resolve()
    _in_flight = false
    _signal_node.emit_signal("refresh_done")
    return _result


# Convenience: await just the resolved game_id ("" on failure).
func resolve_game_id() -> String:
    var game = await resolve()
    if game is Dictionary:
        return String(game.get("game_id", ""))
    return ""


# Convenience: await just the resolved slug ("" on failure).
func resolve_slug() -> String:
    var game = await resolve()
    if game is Dictionary:
        return String(game.get("slug", ""))
    return ""


# Fire the resolve as a fire-and-forget warm-up from configure() so the
# round-trip overlaps host-app startup. Errors are swallowed: the next
# resolve() reads the cached (possibly null) result.
func prefetch() -> void:
    await resolve()


# Perform one fetch of the resolve endpoint. Marks the attempt as settled
# regardless of outcome. Swallows every error so the cached (possibly null)
# result stands and consumers never surface a PlayloopError.
func _fetch_resolve() -> void:
    var response = await _http.request_json("GET", "/api/telemetry/resolve", null)
    if response is PlayloopErrorScript:
        # Network / HTTP error (offline, invalid key). Cache the failure so
        # consumers no-op without retrying on the hot path.
        _result = null
    elif response is Dictionary \
            and response.get("gameId", "") is String \
            and String(response.get("gameId", "")) != "" \
            and response.get("slug", "") is String \
            and String(response.get("slug", "")) != "":
        _result = {
            "game_id": String(response["gameId"]),
            "slug": String(response["slug"]),
            "name": String(response["name"]) if (response.get("name", null) is String) else "",
        }
    else:
        # Well-formed but empty / malformed response: cache the null.
        _result = null
    _resolved = true


# Spin up a tiny RefCounted subclass that carries a `refresh_done` signal.
# GDScript Signals live on Objects; RefCounted is one, and being ref-counted
# it frees automatically with this resolver instead of leaking into ObjectDB.
func _build_signal_node() -> Object:
    return PlayloopResolveSignal.new()


# Internal helper class. Holds the signal we emit when a resolve()
# completes so concurrent callers can await it.
class PlayloopResolveSignal:
    extends RefCounted

    signal refresh_done
