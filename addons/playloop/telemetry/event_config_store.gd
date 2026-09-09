class_name PlayloopEventConfigStore
extends RefCounted

# Per-event SDK-side config.
# Pulls per-event flags from `GET /api/v1/games/<slug>/event-config` and
# exposes a sync `lookup(event_name)` that the telemetry layer consults
# on every `track()` call.
#
# The slug is resolved from the ingest key (PlayloopGameResolver). When the
# key can't be resolved (offline / invalid key), the store is inert and
# every call short-circuits: no filtering is applied.

# In-memory cache. Map<event_name: String, entry: Dictionary>. Entry shape:
#   { "event_name": String, "sdk_ignore": bool, "link_to_summary": bool,
#     "hide_from_ai": bool, "category": String|"" }
# Empty until the first successful fetch. Replaced wholesale on each refresh().
var _entries: Dictionary = {}
# Per-game settings block returned alongside `events`.
# Shape: { "snapshot_event_name": String|"", "crashes_enabled": bool,
#         "show_branding": bool, "crash_recent_events_count": int,
#         "crash_sample_rate": float }
# Defaults applied when the GET response omits the block (older deploy).
var _game: Dictionary = {
    "snapshot_event_name": "",
    "crashes_enabled": true,
    "show_branding": true,
    "crash_recent_events_count": 5,
    "crash_sample_rate": 1.0,
}
var _fetched: bool = false
var _resolver = null
var _http = null
# Single-flight guard. GDScript is single-threaded so a bool is enough.
# When two callers issue refresh() back-to-back the second one waits on
# `_in_flight_signal` until the first completes.
var _refreshing: bool = false
var _in_flight_signal: Signal


# Helper signal-emitting node. Signals in GDScript live on Objects, so
# we hold a tiny shim Node to emit "done" from. Lazily created on first
# concurrent refresh.
var _signal_node: Object = null


func _init(http, resolver) -> void:
    _http = http
    _resolver = resolver


# Look up the per-event config row. Returns null when there's no row for
# this event (the default-do-nothing path) or when the store hasn't
# fetched yet. Callers treat null as "flow through normally".
func lookup(event_name: String) -> Variant:
    if event_name == "":
        return null
    return _entries.get(event_name, null)


# Per-game settings block. Returns defaults when the fetch hasn't
# completed or when the ingest key couldn't be resolved to a game.
# Callers (the crash handler, the import snapshot resolver) always get a
# usable shape.
func game_settings() -> Dictionary:
    return _game.duplicate()


# True once the first successful fetch has populated the cache.
func loaded() -> bool:
    return _fetched


# Fetch from server and replace the local cache. Concurrent callers
# share the in-flight request. Resolves the game slug from the ingest key
# first; no-op when the key can't be resolved to a game.
func refresh() -> Variant:
    if _resolver == null:
        return null
    if _refreshing:
        if _signal_node == null:
            _signal_node = _build_signal_node()
        await _signal_node.refresh_done
        return null
    _refreshing = true
    if _signal_node == null:
        _signal_node = _build_signal_node()
    # Resolve the game slug from the ingest key. Inert when the key can't
    # be resolved (offline / invalid key): no filtering applied.
    var slug: String = await _resolver.resolve_slug()
    if slug == "":
        _refreshing = false
        _signal_node.emit_signal("refresh_done")
        return null
    var path: String = "/api/v1/games/%s/event-config" % slug.uri_encode()
    var response = await _http.request_json("GET", path, null)
    if response is PlayloopErrorScript:
        _refreshing = false
        _signal_node.emit_signal("refresh_done")
        return response
    var next: Dictionary = {}
    if response is Dictionary and response.has("events") and response["events"] is Array:
        for row in response["events"]:
            if not (row is Dictionary):
                continue
            var name_v: Variant = row.get("eventName", null)
            if not (name_v is String) or String(name_v) == "":
                continue
            next[String(name_v)] = {
                "event_name": String(name_v),
                "sdk_ignore": row.get("sdkIgnore", false) == true,
                "link_to_summary": row.get("linkToSummary", false) == true,
                "hide_from_ai": row.get("hideFromAi", false) == true,
                "category": String(row.get("category", "")) if row.get("category", null) != null else "",
            }
    _entries = next
    # Parse the `game` block alongside `events`.
    if response is Dictionary and response.has("game") and response["game"] is Dictionary:
        var g_raw: Dictionary = response["game"]
        var snapshot_v: Variant = g_raw.get("snapshotEventName", null)
        var snapshot: String = String(snapshot_v) if (snapshot_v is String) else ""
        var enabled_v: Variant = g_raw.get("crashesEnabled", null)
        var enabled: bool = enabled_v if (enabled_v is bool) else true
        var branding_v: Variant = g_raw.get("showBranding", null)
        var show_branding: bool = branding_v if (branding_v is bool) else true
        var count_v: Variant = g_raw.get("crashRecentEventsCount", null)
        var count: int = 5
        if count_v is int or count_v is float:
            count = int(count_v)
            if count < 0:
                count = 0
            elif count > 50:
                count = 50
        var rate_v: Variant = g_raw.get("crashSampleRate", null)
        var rate: float = 1.0
        if rate_v is int or rate_v is float:
            rate = float(rate_v)
            if rate < 0.0:
                rate = 0.0
            elif rate > 1.0:
                rate = 1.0
        _game = {
            "snapshot_event_name": snapshot,
            "crashes_enabled": enabled,
            "show_branding": show_branding,
            "crash_recent_events_count": count,
            "crash_sample_rate": rate,
        }
    _fetched = true
    _refreshing = false
    _signal_node.emit_signal("refresh_done")
    return null


const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")


# Spin up a tiny RefCounted subclass that carries a `refresh_done` signal.
# GDScript Signals live on Objects; RefCounted is one, and being ref-counted
# it frees automatically with this store instead of leaking into ObjectDB.
func _build_signal_node() -> Object:
    var holder := PlayloopRefreshSignal.new()
    return holder


# Internal helper class. Holds the signal we emit when a refresh()
# completes so concurrent callers can `await` it.
class PlayloopRefreshSignal:
    extends RefCounted

    signal refresh_done
