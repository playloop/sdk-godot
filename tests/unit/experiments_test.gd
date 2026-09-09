extends "res://tests/support/test_suite.gd"

# A/B experiments: Godot SDK. Mirrors the TypeScript /
# Python experiment test fixtures. Covers the four experiment behaviors
# (lazy fetch, session-scoped cache, refetch-once on unknown id,
# last-good on network error) plus the prefetch_experiments flag,
# the refresh() surface, and first-flush experimentTags tagging.

const PlayloopScript = preload("res://addons/playloop/playloop.gd")
const MockHandlerScript = preload("res://tests/support/mock_http_handler.gd")
const PlayloopHttpResponseScript = preload("res://addons/playloop/http/http_response.gd")


func _new_client(handler, opts: Dictionary = {}) -> Playloop:
    var node := Node.new()
    Engine.get_main_loop().root.add_child(node)
    var client := PlayloopScript.new(node)
    var cfg: Dictionary = {
        "api_key": "pl_ik_test_key",
        "base_url": "https://api.test.playloop.gg",
        "http": handler,
        "install_shutdown_hooks": false,
        # No periodic heartbeat in tests so the timer doesn't fire spurious
        # events while assertions run.
        "heartbeat_sec": 0.0,
        # Single attempt keeps the network-error path fast + deterministic
        # (no backoff timers between retries).
        "retry_attempts": 1,
        # Headless test runs are a development build; opt past the
        # suppress-in-editor gate so telemetry flushes still hit the mock.
        "send_in_editor": true,
    }
    for k in opts:
        cfg[k] = opts[k]
    client.configure(cfg)
    # Drop the constructor-fired session_start anchor so assertions on
    # pending_count() / first-flush body don't have to account for it.
    client.telemetry.clear_buffer()
    return client


# Responder that serves the experiments endpoint from a mutable state
# Dictionary so a single test can vary the response across calls.
#   state.experiments  : Dictionary returned under { "experiments": ... }
#   state.fail_times   : int; the first N experiment fetches return 500
#   state.calls        : int; incremented per experiment fetch (out param)
func _experiments_responder(state: Dictionary) -> Callable:
    var fn := func(request):
        var url := String(request.url)
        if url.find("/api/telemetry/experiments") != -1:
            state["calls"] = int(state.get("calls", 0)) + 1
            if int(state.get("fail_times", 0)) >= int(state["calls"]):
                return PlayloopHttpResponseScript.new(500, '{"error":"boom"}', { "content-type": "application/json" })
            var payload: Dictionary = { "experiments": state.get("experiments", {}) }
            # Optional parallel config map, only included when the test sets it.
            if state.has("config"):
                payload["config"] = state["config"]
            var body := JSON.stringify(payload)
            return PlayloopHttpResponseScript.new(200, body, { "content-type": "application/json" })
        # Generic telemetry-OK payload for everything else (flush, etc.).
        return PlayloopHttpResponseScript.new(
            200,
            '{"ok":true,"sessionId":"sess_test"}',
            { "content-type": "application/json" },
        )
    return fn


func _experiment_fetch_count(handler) -> int:
    var n := 0
    for c in handler.calls:
        if String(c.get("url", "")).find("/api/telemetry/experiments") != -1:
            n += 1
    return n


func _telemetry_body(handler) -> Dictionary:
    for call in handler.calls:
        if String(call.get("url", "")).ends_with("/api/telemetry"):
            var bytes: PackedByteArray = call["json_body"]
            return JSON.parse_string(bytes.get_string_from_utf8())
    return {}


# ─────────────────── 1. Lazy fetch ───────────────────

func test_lazy_no_fetch_until_first_variant() -> void:
    var state := { "experiments": { "exp_tut": "treatment" } }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    # Nothing should have fetched experiments just from configure().
    await Engine.get_main_loop().process_frame
    assert_eq(_experiment_fetch_count(handler), 0, "configure() must not fetch experiments")

    var v = await client.experiments.variant("exp_tut")
    assert_str_eq(String(v), "treatment")
    assert_eq(_experiment_fetch_count(handler), 1, "first variant() should fetch exactly once")


# ─────────────────── 2. Session-scoped cache ───────────────────

func test_cache_is_session_scoped_across_calls() -> void:
    var state := { "experiments": { "exp_a": "control", "exp_b": "treatment" } }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    var a = await client.experiments.variant("exp_a")
    var b = await client.experiments.variant("exp_b")
    var a_again = await client.experiments.variant("exp_a")

    assert_str_eq(String(a), "control")
    assert_str_eq(String(b), "treatment")
    assert_str_eq(String(a_again), "control")
    # Three known-id reads, ONE network fetch. Cache served the rest.
    assert_eq(_experiment_fetch_count(handler), 1, "known ids must be served from cache")


# ─────────────────── 3. Refetch-once on unknown id ───────────────────

func test_unknown_id_refetches_once_then_caches_negative() -> void:
    var state := { "experiments": { "exp_known": "v1" } }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    # Prime the cache with the initial fetch.
    var known = await client.experiments.variant("exp_known")
    assert_str_eq(String(known), "v1")
    assert_eq(_experiment_fetch_count(handler), 1)

    # First call for an unknown id → one refetch (still unknown) → null.
    var miss1 = await client.experiments.variant("exp_missing")
    assert_null(miss1)
    assert_eq(_experiment_fetch_count(handler), 2, "unknown id should trigger exactly one refetch")

    # Second call for the SAME unknown id → negative cache, no more fetches.
    var miss2 = await client.experiments.variant("exp_missing")
    assert_null(miss2)
    assert_eq(_experiment_fetch_count(handler), 2, "negative answer must be cached: no retry loop")


func test_unknown_id_visible_after_refetch() -> void:
    var state := { "experiments": { "exp_known": "v1" } }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    await client.experiments.variant("exp_known")
    # The experiment gets created server-side mid-session.
    state["experiments"] = { "exp_known": "v1", "exp_new": "treatment" }

    var got = await client.experiments.variant("exp_new")
    assert_str_eq(String(got), "treatment", "the one allowed refetch should pick up a new experiment")


# ─────────────────── 4. Last-good on network error ───────────────────

func test_first_fetch_failure_returns_null() -> void:
    var state := { "experiments": { "exp_a": "treatment" }, "fail_times": 99 }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    var v = await client.experiments.variant("exp_a")
    assert_null(v, "a failed first fetch with no cache resolves null, never an error")


func test_last_good_wins_on_later_failure() -> void:
    # First fetch succeeds (primes cache), a later refresh() fails. The
    # cached assignment must still stand.
    var state := { "experiments": { "exp_a": "treatment" } }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    var first = await client.experiments.variant("exp_a")
    assert_str_eq(String(first), "treatment")

    # Make every subsequent fetch fail, then force a refresh.
    state["fail_times"] = 99
    await client.experiments.refresh()

    var after = await client.experiments.variant("exp_a")
    assert_str_eq(String(after), "treatment", "last-good cache survives a failed refresh")


# ─────────────────── prefetch_experiments flag ───────────────────

func test_prefetch_experiments_fetches_on_configure() -> void:
    var state := { "experiments": { "exp_a": "control" } }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler, {
        "prefetch_experiments": true,
    })

    # Let the fire-and-forget prefetch coroutine settle.
    for i in range(50):
        if _experiment_fetch_count(handler) > 0:
            break
        await Engine.get_main_loop().process_frame

    assert_eq(_experiment_fetch_count(handler), 1, "prefetch_experiments should fetch on configure()")

    # variant() now reads from the warm cache: no extra fetch.
    var v = await client.experiments.variant("exp_a")
    assert_str_eq(String(v), "control")
    assert_eq(_experiment_fetch_count(handler), 1, "warm cache should not refetch")


# ─────────────────── refresh() surface + URL shape ───────────────────

func test_refresh_targets_experiments_endpoint_with_device_only() -> void:
    # The ingest key identifies the game server-side, so the SDK sends
    # only deviceId: no gameId in the query.
    var state := { "experiments": {} }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler, { "device_id": "dev_xyz" })

    await client.experiments.refresh()

    var found := false
    for c in handler.calls:
        var url := String(c.get("url", ""))
        if url.find("/api/telemetry/experiments") != -1:
            assert_str_eq(String(c.get("method", "")), "GET")
            assert_contains(url, "deviceId=dev_xyz")
            assert_eq(url.find("gameId="), -1, "no gameId should be sent: the key scopes the lookup")
            found = true
            break
    assert_true(found, "refresh() should GET /api/telemetry/experiments")


# ─────────────────── experimentTags on first flush ───────────────────

func test_snapshot_tags_ride_first_flush() -> void:
    var state := { "experiments": { "exp_a": "treatment", "exp_b": "control" } }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    # Resolve a variant so the cache is populated before the flush.
    await client.experiments.variant("exp_a")

    client.telemetry.start_session({ "build": "0.5.0" })
    client.telemetry.track("level_complete", { "time": 42 })
    await client.telemetry.flush()

    var body := _telemetry_body(handler)
    assert_true(body.has("experimentTags"), "first flush should carry experimentTags")
    var tags: Dictionary = body["experimentTags"]
    assert_str_eq(String(tags.get("exp_a", "")), "treatment")
    assert_str_eq(String(tags.get("exp_b", "")), "control")


func test_no_experiment_tags_when_none_fetched() -> void:
    var state := { "experiments": {} }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    # Never call variant(). Nothing fetched, so no tags.
    client.telemetry.start_session({ "build": "0.5.0" })
    client.telemetry.track("level_complete", { "time": 42 })
    await client.telemetry.flush()

    var body := _telemetry_body(handler)
    assert_false(body.has("experimentTags"), "no experiments → payload unchanged")


# ─────────────────── Variant config payloads ───────────────────

func test_get_config_exposes_assigned_variant_primitives() -> void:
    var state := {
        "experiments": { "exp_a": "treatment" },
        "config": { "exp_a": { "enemy_damage": 15, "show_hints": true, "label": "Bravo" } },
    }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    var cfg = await client.experiments.get_config("exp_a")
    assert_true(cfg is Dictionary, "config should be a Dictionary")
    assert_eq(int(cfg["enemy_damage"]), 15)
    assert_true(bool(cfg["show_hints"]))
    assert_str_eq(String(cfg["label"]), "Bravo")


func test_get_config_null_when_variant_has_no_config() -> void:
    var state := {
        "experiments": { "exp_a": "control" },
        "config": { "exp_b": { "x": 1 } },
    }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    var cfg = await client.experiments.get_config("exp_a")
    assert_null(cfg, "a variant with no config returns null")


func test_get_config_null_when_config_omitted() -> void:
    # Older server: no `config` field at all. Backward-compatible.
    var state := { "experiments": { "exp_a": "control" } }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    assert_str_eq(String(await client.experiments.variant("exp_a")), "control")
    assert_null(await client.experiments.get_config("exp_a"))


func test_get_config_drops_non_primitive_values() -> void:
    var state := {
        "experiments": { "exp_a": "treatment" },
        "config": { "exp_a": { "ok": "yes", "nested": { "a": 1 }, "list": [1, 2], "keep": 3 } },
    }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    var cfg = await client.experiments.get_config("exp_a")
    assert_true(cfg is Dictionary)
    # Only the two primitive keys survive.
    assert_eq(cfg.size(), 2)
    assert_str_eq(String(cfg["ok"]), "yes")
    assert_eq(int(cfg["keep"]), 3)
    assert_false(cfg.has("nested"))
    assert_false(cfg.has("list"))


func test_get_config_shares_fetch_with_variant() -> void:
    var state := {
        "experiments": { "exp_a": "treatment" },
        "config": { "exp_a": { "speed": 2 } },
    }
    var handler := MockHandlerScript.new()
    handler.responder = _experiments_responder(state)
    var client := _new_client(handler)

    assert_str_eq(String(await client.experiments.variant("exp_a")), "treatment")
    var cfg = await client.experiments.get_config("exp_a")
    assert_eq(int(cfg["speed"]), 2)
    # One fetch total: get_config reused the cache variant() warmed.
    assert_eq(_experiment_fetch_count(handler), 1, "get_config reuses the variant() fetch")
