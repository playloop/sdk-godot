class_name PlayloopExperimentsApi
extends RefCounted

# A/B experiments: Godot SDK.
#
# Variant evaluation is server-side: the SDK fetches the player's
# pre-resolved { experiment_id: variant_key } map from
# GET /api/telemetry/experiments and caches it for the lifetime of this
# client (one game session). variant(id) reads from that cache.
#
# Four behaviors:
#
#   - Lazy fetch. The map is fetched on the FIRST variant() call, not at
#     configure() time. Games that never run experiments never pay the
#     network cost. Opt into eager startup fetch with
#     configure({ "prefetch_experiments": true }).
#   - Session-scoped cache. The cache holds for the client's lifetime.
#     Variant stability across a playthrough beats freshness. Call
#     refresh() for manual control in long-running sessions.
#   - Refetch-once on unknown id. variant("exp_new") for an id not in the
#     cache triggers exactly ONE refetch per unknown id per session. If
#     it's still unknown after the refetch, the answer is null and that
#     negative is cached: no retry loops.
#   - Last-good on network error. A failed fetch never returns an error
#     and never blocks: if a cached map exists, its answers stand; if the
#     very first fetch failed, variant() returns null.
#
# variant() is on the game's hot path. It is async (await it),
# side-effect-free for the caller, and never raises / returns a
# PlayloopError. Unknown / not-running / first-fetch-failed all map to null.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")
const PlayloopDeviceIdResolverScript = preload("res://addons/playloop/telemetry/device_id_resolver.gd")

var _http
# Resolved per-device id stamped on every fetch so the server returns the
# same assignment across calls.
var _device_id: String = ""

# Server-resolved assignment map. null until the first SUCCESSFUL fetch;
# an empty Dictionary after a successful fetch that returned no running
# experiments. Replaced wholesale on each successful fetch. The server
# map is authoritative for the session, so a stopped experiment drops out.
var _cache = null

# Parallel map of each assigned variant's optional config payload, keyed by
# experiment id. Filled from the same fetch as `_cache`. An experiment whose
# variant has no config simply has no entry here, so get_config() returns null
# for it. null until the first SUCCESSFUL fetch.
var _config_cache = null

# True once the lazy first fetch has been ATTEMPTED (success or fail).
var _attempted_initial_fetch: bool = false

# Ids we've already spent the one allowed refetch on (negative cache).
# Used as a set: only keys matter.
var _refetched_unknown: Dictionary = {}

# Single-flight guard. GDScript is single-threaded so a bool is enough;
# concurrent refresh() callers wait on `_in_flight_signal` from the
# holder node until the first completes.
var _refreshing: bool = false
var _signal_node: Object = null


func _init(http, device_id: String) -> void:
    _http = http
    # configure() always resolves a non-empty device id, but fall back here
    # too so a directly-constructed instance still tags a stable device.
    _device_id = device_id if device_id != "" else PlayloopDeviceIdResolverScript.resolve_device_id()


# Resolve the player's variant for `experiment_id`. Async, never returns a
# PlayloopError, returns null when the experiment is unknown / not running /
# the first fetch failed. See the class docstring for the full contract.
func variant(experiment_id: String) -> Variant:
    if experiment_id == "":
        return null

    # Lazy first fetch. Only the FIRST variant() call triggers it.
    if not _attempted_initial_fetch:
        await refresh()

    if _cache != null and _cache.has(experiment_id):
        var hit = _cache[experiment_id]
        return hit if hit is String else null

    # Unknown id. Refetch ONCE per id per session, then cache the negative
    # answer so we never loop.
    if not _refetched_unknown.has(experiment_id):
        _refetched_unknown[experiment_id] = true
        await refresh()
        if _cache != null and _cache.has(experiment_id):
            var after = _cache[experiment_id]
            return after if after is String else null

    return null


# Resolve the assigned variant's config payload for `experiment_id`: a flat
# Dictionary of primitive values (String / int / float / bool) set from the
# dashboard. Returns null when the experiment is unknown / not running, or when
# the assigned variant carries no config. Async, never returns a PlayloopError,
# and shares the same lazy fetch + session cache as variant().
#
# Example:
#     var cfg = await client.experiments.get_config("exp_tutorial_v2")
#     var damage = cfg["enemy_damage"] if cfg != null and cfg.has("enemy_damage") else 10
func get_config(experiment_id: String) -> Variant:
    if experiment_id == "":
        return null

    # Lazy first fetch mirrors variant(): only the first call pays for it.
    if not _attempted_initial_fetch:
        await refresh()

    if _config_cache != null and _config_cache.has(experiment_id):
        return _config_cache[experiment_id]

    # Unknown id. Spend the one allowed refetch (shared with variant()'s
    # negative cache), then read whatever config arrived.
    if not _refetched_unknown.has(experiment_id):
        _refetched_unknown[experiment_id] = true
        await refresh()
        if _config_cache != null and _config_cache.has(experiment_id):
            return _config_cache[experiment_id]

    return null


# Force a re-fetch of the assignment map from the server. Useful in
# long-running sessions when an experiment is created or its allocations
# change mid-play. Never returns an error. A failed refresh leaves the
# last-good cache in place. Concurrent callers share one request.
func refresh() -> void:
    if _refreshing:
        if _signal_node == null:
            _signal_node = _build_signal_node()
        await _signal_node.refresh_done
        return
    _refreshing = true
    if _signal_node == null:
        _signal_node = _build_signal_node()
    await _fetch_map()
    _refreshing = false
    _signal_node.emit_signal("refresh_done")


# Snapshot of the current assignment map (a copy). Empty Dictionary when
# nothing has been fetched yet. The telemetry layer reads this to tag the
# first flush's `experimentTags`. The server then re-validates
# and persists only the matches.
func snapshot() -> Dictionary:
    return _cache.duplicate() if _cache != null else {}


# Perform one fetch of the assignment map. Marks the initial-fetch attempt
# as done regardless of outcome. Swallows every error so the last-good
# cache stands and variant() never surfaces a PlayloopError.
func _fetch_map() -> void:
    _attempted_initial_fetch = true

    # The ingest key identifies the game server-side, so experiments no
    # longer need a game_id. The server scopes the lookup to the key's
    # game. We send only the device id.
    var path: String = "/api/telemetry/experiments?deviceId=%s" % _device_id.uri_encode()
    var response = await _http.request_json("GET", path, null)
    if response is PlayloopErrorScript:
        # Network / HTTP error. Last-good wins: keep whatever cache we have
        # (possibly null on a first-fetch failure). Never surface the error.
        return

    if response is Dictionary and response.has("experiments") and response["experiments"] is Dictionary:
        # Replace (not merge). The server map is authoritative for the
        # session; a stopped experiment should drop out of the cache.
        var next: Dictionary = {}
        var raw: Dictionary = response["experiments"]
        for id in raw:
            var key = raw[id]
            if key is String:
                next[String(id)] = key
        _cache = next
        # The parallel `config` map is optional and only present for
        # experiments whose assigned variant carries a non-empty payload. An
        # older server that omits it leaves an empty config cache, so
        # get_config() simply returns null (backward-compatible).
        _config_cache = _sanitize_config_map(response.get("config"))
    else:
        # Well-formed empty / shapeless response: record an empty
        # successful fetch so we don't keep treating the session as
        # "never fetched".
        if _cache == null:
            _cache = {}
        if _config_cache == null:
            _config_cache = {}


# Coerce the server's raw `config` map into { experiment_id: { key: value } },
# keeping only primitive values (String / int / float / bool). Anything else
# (an Array, a nested Dictionary, null) is dropped defensively: the contract is
# primitives only, so a malformed payload can never reach game code.
func _sanitize_config_map(raw) -> Dictionary:
    var out: Dictionary = {}
    if not (raw is Dictionary):
        return out
    for exp_id in raw:
        var entry = raw[exp_id]
        if not (entry is Dictionary):
            continue
        var values: Dictionary = {}
        for key in entry:
            var value = entry[key]
            if value is String or value is int or value is float or value is bool:
                values[String(key)] = value
        if not values.is_empty():
            out[String(exp_id)] = values
    return out


# Spin up a tiny RefCounted subclass that carries a `refresh_done` signal.
# GDScript Signals live on Objects; RefCounted is one, and being ref-counted
# it frees automatically with this API instead of leaking into ObjectDB.
func _build_signal_node() -> Object:
    return PlayloopExperimentsRefreshSignal.new()


# Internal helper class. Holds the signal we emit when a refresh()
# completes so concurrent callers can `await` it.
class PlayloopExperimentsRefreshSignal:
    extends RefCounted

    signal refresh_done
