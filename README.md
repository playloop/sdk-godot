# Playloop™ SDK for Godot

Drop-in telemetry + AI playtest-insights SDK for Godot 4 games. Stream events, get back structured insights, summaries by tester, and summaries by build, without a custom backend.

- **Language**: GDScript (no .NET / Mono required)
- **Min Godot**: **4.4** (uses 4.x `await` / Signal semantics)
- **Targets**: every Godot 4 export target including Web (HTTPRequest)

## Install

From your Godot project directory, download the pinned source and copy the addon:

```bash
git clone --branch v0.5.0 https://github.com/playloop/sdk-godot.git ../playloop-sdk-source
mkdir -p addons
cp -R ../playloop-sdk-source/addons/playloop addons/playloop
```

Then **Project → Project Settings → Plugins** → enable **Playloop**.

Each game has its own **Ingest key**. Open your game on [playloop.gg](https://playloop.gg), go to **Connections → Godot**, and copy that game's Ingest key. The SDK has **no dotenv loader**, so a bare `.env` file won't feed it. Set the key one of two ways: paste it into the inspector-authored **PlayloopSettings** resource (**Project → Tools → Playloop → Settings…**, saved to `res://addons/playloop/PlayloopSettings.tres`), or read a real OS environment variable with `OS.get_environment(...)`. Keep the key out of source control (gitignore the `.tres`). It is write-only and may ship inside the exported build, but don't commit it.

> **Use the game's Ingest key, not the Management key.** The Management key is account-wide and server-side only. Never ship it in an exported Godot build. See [API keys](#api-keys).

## First event

```gdscript
extends Node

func _ready() -> void:
    var client := Playloop.new(self)
    client.configure({
        "api_key":     OS.get_environment("PLAYLOOP_INGEST_KEY"),
        "environment": "demo",       # optional · default "dev"
    })

    # device_id auto-resolves via OS.get_unique_id().
    client.telemetry.start_session({
        "gameVersion": ProjectSettings.get_setting("application/config/version"),
        "platform":    OS.get_name(),
    })
    client.telemetry.auto_batch()    # flushes every 5s

    # Anywhere in your game:
    client.telemetry.track("unit_purchased", {
        "unit_id": "skeleton",
        "cost":    50,
    })
```

That's the entire happy-path integration. Batching, focus tracking, heartbeat, and shutdown are handled automatically.

## Heatmaps

Playloop aggregates per-room heatmaps from any event named exactly `player_pos` with a payload of `{ x, y, room }`. Stream them from `_physics_process(delta)` or a `Timer` at 10–20Hz. That's enough cadence for clean maps without inflating event counts.

```gdscript
client.telemetry.track("player_pos", {
    "x":    global_position.x,
    "y":    global_position.y,
    "room": current_room.name,
})
```

`x` and `y` must be finite numbers (world-space, any unit). `room` must be a non-empty string and stable across sessions for the same logical area. Events missing any field are silently dropped server-side.

## What you get for free

- **AutoBatch**: events queue in memory and flush every 5s. Configurable via the `telemetry_flush_interval_ms` option.
- **Heartbeat**: a `session_heartbeat` event fires every 60s (configurable via `heartbeat_sec`; 30s floor, `0` disables) carrying `{ tickNumber, playTimeSec }` plus your latest state snapshot merged in. The server's stale-session sweeper uses this to recover force-quit sessions.
- **Focus tracking**: `focus_lost` / `focus_gained` events fire on `NOTIFICATION_APPLICATION_FOCUS_OUT` / `_FOCUS_IN`. The server subtracts these idle gaps from wall duration to compute "active play time."
- **Auto-instrumented events**: `scene_changed` `{from, to}`, `fps_drop` `{medianFps, lowFps, windowSec}`, `idle_start` `{idleAfterSec}` / `idle_end` `{idleDurationSec}`, and (opt-in) `memory_pressure` `{totalMb, allocatedMb}` fire automatically with no game code. Each is a per-event toggle (`auto_instrument_scenes` / `_idle` / `_fps` / `_memory`); idle + FPS thresholds are configurable.
- **Suppress-in-editor**: by default telemetry is not sent from the editor or debug builds, so local playtesting never pollutes your real data (a one-time warning explains it). Flip `send_in_editor: true` to send anyway.
- **Environment auto-derive**: left at the default, `environment` derives from the build. Editor / debug becomes `dev`, a release export becomes `production`. An explicit slug always wins.
- **Shutdown**: `client.close()` flushes the final batch + sends `sessionEnded:true` so Playloop begins analysis for the session you just played.
- **Stable device identity**: `OS.get_unique_id()` is hardware-derived (machine GUID on Windows, hardware UUID on macOS, `/etc/machine-id` on Linux, ANDROID_ID on Android, `identifierForVendor` on iOS). Same device collapses to one tester across reinstalls.

## Session state

Anything you put on `client.state` is summarized as your end-of-session state. Use it for resolution state (final score, did-they-finish, last room reached), not per-action events.

```gdscript
client.state.set_state({ "final_souls": player_souls })
client.state.set_state({ "void_pact": true })
client.state.set_state({ "act2_reached": true, "components": [50, 50, 50, 48, 24] })
client.state.increment_state({ "kills_total": 1 })
```

The accumulator rides every heartbeat AND fires once as a `session_summary` event when the session ends. `NOTIFICATION_WM_CLOSE_REQUEST` triggers the flush automatically (controlled by `install_shutdown_hooks`, default true); `client.close()` also flushes.

**Your snapshots are read as a progression.** Because the accumulator rides every heartbeat, Playloop reads how your state *changed* over the session (e.g. `souls` 0 → 120k → 998k), not only where it ended. Keep calling `set_state` as the player progresses, not just at the end, and the analysis sees the whole arc rather than a single final number. If your game already fires its own recurring snapshot or end-of-session event under a different name, point Playloop at it in your game's Settings → Events (it auto-detects the common names).

**Reliability is best-effort, not guaranteed.** Clean shutdowns flush reliably; force-quits do not. Heartbeats carry the current snapshot so the server can fall back to the latest snapshot when no `session_summary` arrived, but anything set between the last heartbeat and the crash is lost. If a field MUST survive a crash, fire it as a normal `telemetry.track()` event in addition.

| Method | What it does |
|---|---|
| `state.set_state(partial)` | Merge `partial` into the accumulator. Last-writer-wins per key. `null` value deletes the key. |
| `state.increment_state(partial)` | Numeric-add into the accumulator. Falls back to `set_state` semantics for non-numeric keys. |
| `state.snapshot()` | Defensive copy of the current accumulator. Used by the heartbeat emitter. |
| `state.flush_session_end()` | Force-flush the `session_summary` row now. Idempotent: already-flushed accumulators no-op until `clear_state()` resets. |
| `state.clear_state()` | Drop the buffer and reset the once-only flush guard. Useful for "new game" mid-session. |

## Discord ingest

Relay a Discord channel (optionally a thread) into a playtest session so the conversation folds into Playloop alongside your telemetry. The same surface exists in every Playloop SDK; in Godot it lives on `client.discord`:

```gdscript
var client := Playloop.new(self)
client.configure({
    "api_key":      OS.get_environment("PLAYLOOP_MGMT_KEY"),
    "relay_secret": OS.get_environment("PLAYLOOP_DISCORD_RELAY_SECRET"),
})

var result = await client.discord.ingest({
    "channel_id": "123456789012345678",  # Discord channel id
    "game":       "my-game",             # game slug or id
    # "thread_id": "...",                # optional thread to scope ingestion to
    # "relay_secret": "...",             # optional: overrides the client-level value for this call
})
```

The server opens one session per channel/thread window and appends to it while it stays open. `ingest` returns a `PlayloopError` (never throws) on bad input or a failed request.

**This endpoint requires a management key, not the ingest key.** It's built for a trusted relay (a bot or server bridge), not a packaged player build. Set `api_key` to a `pl_mgmt_...` key in the process that calls `ingest`, and keep that key off end-user machines (see [API keys](#api-keys)).

**It also requires your Discord relay secret**, sent as the `x-playloop-secret` header on Discord ingest calls; calls without it are rejected. Copy it from **Connections > Discord** on [playloop.gg](https://playloop.gg) (it's shown once when generated; rotate it there any time). Set it client-wide via `configure({ "relay_secret": ... })` or per call via the `relay_secret` option on `ingest()`. Like the management key, keep it server-side on the trusted relay, never in a shipped player build.

## Event config (per-event SDK behavior)

Configure per-event SDK behavior from the Playloop dashboard at `playloop.gg/games/<slug>/settings/events`, and the SDK applies it at runtime. Three knobs per event:

- **`sdk_ignore`**: drop the event entirely. It never reaches the network, saving wire + ingest cost.
- **`link_to_summary`**: every fire merges the event's payload into `client.state`. The event still ships to the server normally; the state accumulator just gets a snapshot of its fields on top.
- **`hide_from_ai`**: server-side AI digest exclusion. The event stays in the transcript but is omitted from AI findings.

Nothing to configure on the client beyond your ingest key:

```gdscript
client.configure({
    "api_key": OS.get_environment("PLAYLOOP_INGEST_KEY"),
})
```

The key identifies your game, so the SDK fetches the per-event config on `configure()` (fire-and-forget; events fired before the fetch settles flow through unchanged) and applies it to every subsequent `telemetry.track()` call. Edit flags on the dashboard; production picks up changes on next game session.

To pull config changes mid-session in dev (e.g. after saving an edit on the dashboard):

```gdscript
await client.refresh_event_config()
```

## A/B experiments

Run experiments from the Playloop dashboard and read the player's variant in your game. Variant assignment is decided server-side and is deterministic per device, so every Playloop SDK agrees on which bucket a player lands in.

```gdscript
client.configure({
    "api_key": OS.get_environment("PLAYLOOP_INGEST_KEY"),
})

var variant = await client.experiments.variant("exp_tutorial_v2")
if variant == "treatment":
    show_new_tutorial()
else:
    show_classic_tutorial()  # "control", or null if the experiment isn't running
```

`variant()` is async (`await` it) and **never returns a `PlayloopError`**, so it's safe to call straight from gameplay code:

- **Lazy fetch.** Assignments are fetched on the first `variant()` call, not at `configure()`. Games that never run an experiment pay zero network cost.
- **Session-scoped cache.** The assignment map is cached for the lifetime of the client, so a player sees a stable variant for the whole playthrough.
- **Unknown experiment.** Calling `variant()` for an id the SDK hasn't seen triggers exactly one re-fetch (in case you just created the experiment), then caches the answer. A brand-new experiment created mid-session is picked up on that re-fetch.
- **Offline-safe.** If the network is down, a previously-cached variant still answers. If the very first fetch fails, `variant()` returns `null`.

The variant the player saw is tagged onto the session automatically. The first telemetry flush carries the assignments, and the dashboard's experiment detail page counts each session under its variant. The server re-checks every tag against its own answer before recording it, so the dashboard numbers always reflect the real assignment.

**Eager prefetch.** If you gate the very first thing a player sees on a variant, warm the assignments at startup:

```gdscript
client.configure({
    "api_key": OS.get_environment("PLAYLOOP_INGEST_KEY"),
    "prefetch_experiments": true,
})
```

**Manual refresh.** For long-running sessions, re-pull assignments on demand:

```gdscript
await client.experiments.refresh()
```

**Variant config values.** A variant can carry an optional config payload: a flat dictionary of primitive values (`String`, `int`, `float`, or `bool`) you set from the dashboard. Use it to tweak a tuning number, a feature flag, or a label per variant without shipping a new build.

```gdscript
var cfg = await client.experiments.get_config("exp_tutorial_v2")
var enemy_damage = cfg["enemy_damage"] if cfg != null and cfg.has("enemy_damage") else 10
var show_hints = cfg != null and cfg.get("show_hints", false)
```

`get_config()` is async and never returns an error. It shares the same lazy fetch and session cache as `variant()`, and returns `null` when the experiment isn't running or the assigned variant has no config. Values are primitives only, by design: no arrays and no nested dictionaries.

## Crash reports

GDScript doesn't expose a global uncaught-exception trap, so the Godot SDK takes a hybrid approach: call `client.report_crash(stack, message)` from your own error handlers (script-level try-catches, custom `push_error` wrappers, your engine-error callback). The SDK persists the report to `user://playloop-pending-crashes.json` and flushes it on the next session start.

**Scope.** Because capture is explicit, you only get reports for the error paths you wire up. Engine-native faults (a crash in the engine itself, a GDExtension/native module, or an out-of-memory kill) happen below GDScript and won't be reported, and delivery is on the next launch rather than live. For native crash coverage, pair a dedicated native reporter and turn `Crashes enabled` off if you want to avoid double-reporting.

The Crashes tab on each game (`/games/<slug>/crashes`) groups crashes by stack signature so a single bug shows once with a count.

```gdscript
func _on_my_function_failed(err: Error) -> void:
    client.report_crash(get_stack(), str(err))
```

**Per-game settings** (Settings → Events on the dashboard):

- `Crashes enabled` (master switch, default on)
- `Recent events count` (last N events captured with each crash, default 5, range 0–50)
- `Sample rate` (fraction of crashes persisted, default 1.0)

GDScript stacks already include file + line, so nothing else is required to read them on the dashboard.

**Slack / Discord pings on new crashes**: paste an incoming webhook URL under `Settings > Crash notifications` on the game. The first occurrence of any new stack signature pings the channel; deduped over 24 hours so a crash storm against the same bug pings once a day.

## Retry policy

Every HTTP call retries transient failures automatically. Defaults match the Unity, Python, and TypeScript SDKs verbatim.

- **Retry on:** HTTP `429`, `500`, `502`, `503`, `504`, and network errors (`RESULT_CANT_CONNECT`, `RESULT_CANT_RESOLVE`, `RESULT_CONNECTION_ERROR`, `RESULT_TIMEOUT`, `RESULT_TLS_HANDSHAKE_ERROR`).
- **Never retry:** any other 4xx (auth, validation, not-found), `501`, `505`, or client-side errors raised before the request leaves the SDK.
- **Backoff:** exponential, `retry_base_ms * 2^n` capped at `retry_max_ms`, with ±25% multiplicative jitter so concurrent clients don't thunder.
- **Retry-After header:** when the server sends `Retry-After` on a `429` or `503` (integer seconds OR HTTP-date), the SDK obeys it instead of the exponential formula. Capped at `retry_max_ms * 2`.
- **Disable retries:** set `retry_attempts = 1`. Total attempts include the first call, so 1 means "no retries."

```gdscript
client.configure({
    "api_key":        OS.get_environment("PLAYLOOP_INGEST_KEY"),
    "retry_attempts": 3,     # total attempts (default 3 → up to 2 retries)
    "retry_base_ms":  500,   # exponential base (default 500)
    "retry_max_ms":   5000,  # exponential cap  (default 5000)
})
```

Errors that exhaust retries propagate the final response. The caller sees the last status / body / `request_id` and the `PlayloopError` instance.

## Configuration

`client.configure({...})` keys:

| Key | Type | Default | Notes |
| --- | --- | --- | --- |
| `api_key` | `String` | - | Your Ingest key. A blank/missing key never raises; it builds a **disabled** client (every call no-ops). Check `is_configured()`. See [The client is always safe to call](#the-client-is-always-safe-to-call). |
| `environment` | `String` | auto-derived | Environment slug (e.g. `production`, `demo`, `dev`). Left at the default (`dev`), derives from the build (editor / debug -> `dev`, release -> `production`); an explicit slug wins. Auto-created on first use. |
| `device_id` | `String` | auto-resolved | Pass to override the hardware ID. |
| `telemetry_flush_interval_ms` | `int` | `5000` | AutoBatch cadence. |
| `telemetry_max_buffer_size` | `int` | `200` | Force-flush threshold for the in-memory queue. |
| `retry_attempts` | `int` | `3` | Total attempts including the first call. `1` disables retries. See [Retry policy](#retry-policy). |
| `retry_base_ms` | `int` | `500` | Exponential-backoff base. |
| `retry_max_ms` | `int` | `5000` | Exponential-backoff cap. |
| `prefetch_experiments` | `bool` | `false` | Eagerly fetch A/B variant assignments on `configure()` instead of on the first `variant()` call. |
| `relay_secret` | `String` | - | Discord relay secret, sent as the `x-playloop-secret` header on Discord ingest calls. Copy it from **Connections > Discord** on [playloop.gg](https://playloop.gg) (it's shown once; rotate it there any time). Only needed by a trusted relay calling `discord.ingest`; overridable per call. See [Discord ingest](#discord-ingest). |
| `send_in_editor` | `bool` | `false` | When `false`, telemetry is suppressed in the editor / debug builds so local playtesting doesn't pollute real data. Set `true` to send anyway (pair with `environment: "dev"`). No effect in a release export. |
| `auto_instrument_scenes` | `bool` | `true` | Auto-emit `scene_changed` `{from, to}`. |
| `auto_instrument_idle` | `bool` | `true` | Auto-emit `idle_start` `{idleAfterSec}` / `idle_end` `{idleDurationSec}`. |
| `auto_instrument_fps` | `bool` | `true` | Auto-emit `fps_drop` `{medianFps, lowFps, windowSec}`. Paused while the window is unfocused. |
| `auto_instrument_memory` | `bool` | `false` | Opt-in. Auto-emit `memory_pressure` `{totalMb, allocatedMb}`. |
| `auto_instrument_idle_threshold_sec` | `float` | `0.0` | Seconds of no input before `idle_start`. `0` = platform default (30s desktop / 60s mobile). |
| `auto_instrument_fps_drop_threshold` | `float` | `0.0` | Median FPS below which `fps_drop` fires. `0` = default (30). |

## Per-game environments

The `environment` option becomes the `X-Playloop-Environment` header on every request. Use it to keep dev / demo / production data separate without juggling accounts:

```gdscript
client.configure({ "environment": "demo" })       # playtest builds
client.configure({ "environment": "production" }) # Steam release
```

Environments auto-create the first time you send to them. Filter by env on every dashboard view.

## API keys

Two scopes, two rotation counters. Use the right one for the right surface.

- **Ingest key** (per game) write-only. Authenticates `POST /api/telemetry` only. **This is the one to put in your game.** Each game has its own ingest key, so telemetry sent with it is attributed to that game automatically (no separate `game_id` needed for telemetry). A misplaced ingest key can spam telemetry but can't read sessions or delete data. Rate-limited per key and per IP. Copy or rotate it from your game's **Connections → Godot** page on [playloop.gg](https://playloop.gg).
- **Management key** (account-wide) full scope. Reads sessions, deletes data, manages webhooks. Lives under **Settings → API keys**. **Never ship in an exported Godot build**, `pck` files are inspectable. Server-side use only.

## Error handling

GDScript has no `try/catch`, so all SDK calls **return** `PlayloopError` instances on failure instead of throwing. Always check:

```gdscript
var event = PlayloopWebhooks.verify(body, signature, secret)
if event is PlayloopError:
    push_error("%s (status %d)" % [event.message, event.status])
    return
```

### The client is always safe to call

The SDK never raises, and that holds before and even without a successful `configure()`. If `configure()` can't run (a blank `api_key`, or the parent Node passed to `Playloop.new()` is already freed), it logs one error and returns, and every namespace stays callable in a disabled mode: `telemetry.track(...)` drops silently, `await experiments.variant(...)` returns `null` (control), `state.set_state(...)` no-ops, `await feedback_form.open(...)` resolves as `{ "outcome": "failed" }`, the heartbeat never starts, and the request-shaped calls (`sessions.*`, `discord.ingest`, `feedback.submit`) return a `PlayloopError`. So a build that ships without a key degrades to no telemetry rather than throwing "null instance" and breaking your game logic. Call `client.is_configured()` if you want to branch on it. A successful `configure()` swaps in the live behavior; `client.close()` returns the client to the same disabled state.

## Webhooks

> **Free on every account/tier.** Webhook delivery (configuring the URL + secret on the dashboard and receiving outbound `session.analyzed` / `session.failed` events) is available on every account/tier. The `PlayloopWebhooks.verify(...)` helper below is just an HMAC verifier. It ships in every install but has nothing to validate until you configure a webhook URL + secret on the dashboard.

Verify HMAC signatures on incoming `session.analyzed` / `session.failed` events without rolling your own crypto. **Synchronous**: pure HMAC + JSON parse, no I/O.

```gdscript
const PlayloopWebhooks = preload("res://addons/playloop/webhooks/playloop_webhooks.gd")

var event = PlayloopWebhooks.verify(body, signature, secret)
if event is PlayloopError:
    push_error(str(event))
    return
if event["event"] == "session.analyzed":
    print("%d insights ready for %s" % [event["insights"].size(), event["session_id"]])
```

Set up the webhook URL + secret from [Settings → Webhooks](https://playloop.gg/settings/webhooks).

## Linking a tester (Tester Keys correlation)

If your studio uses [Playloop Tester Keys](https://playloop.gg/docs/tester-keys/sdk-correlation) to distribute beta keys, the SDK can correlate each redeemed key back to in-game sessions. The tester pastes their `pl_tt_...` claim token into your game once, and from then on their sessions auto-tag with the handle they picked at redemption.

Minimum integration, 4 lines in your main menu:

```gdscript
var token: String = $TesterTokenInput.text
if token != "":
    await playloop.link_tester({ "claim_token": token })
```

Full UX: show who they're playing as + offer a "Switch tester" affordance. Persist the `claim_token` locally at link-time so you can pass it back on unlink (the server requires it, see the security note below):

```gdscript
var tester = await playloop.get_current_tester()
if not (tester is PlayloopError) and tester["linked"]:
    $PlayingAsLabel.text = "Playing as %s" % tester["handle"]
    $SwitchTesterButton.pressed.connect(func ():
        await playloop.unlink_tester({ "claim_token": stored_claim_token })
        _reload_menu()
    )
else:
    var token: String = $TesterTokenInput.text
    if token != "":
        await playloop.link_tester({ "claim_token": token })
        # ↑ remember `token` locally; you'll need it for unlink_tester later.
```

Nothing extra to configure: your ingest key identifies the game, so `link_tester`, `get_current_tester`, and `unlink_tester` all resolve the game from the key automatically.

All three methods return either a `Dictionary` on success or a `PlayloopError` on failure. Check `if result is PlayloopError: ...`. On the error case, read `result.body["reason"]`:

- `"unknown"` (404): uniform rejection: bad token / wrong game / wrong device / token bound to a different device. The audit log distinguishes them server-side; the wire response is collapsed to deny cross-studio inventory enumeration. If a tester reports a rejected key that worked before, the usual cause is a device switch; they can unlink from the original device or ask the studio for a fresh invite.

All three methods are idempotent: re-running `link_tester` from the same device with the same token returns `alreadyLinked: true`; `get_current_tester` is safe to call on every menu render; `unlink_tester` returns `unlinked: false` when there was nothing to unlink (after the claim-token authorization passes).

**Security note:** `unlink_tester` requires the original `claim_token`. Without it, knowing `(game_id, device_id)` from an exported CSV or audit row would let a griefer break attribution.

## Player Feedback

Player Feedback is free for every studio. Both authoring forms on the dashboard AND the runtime calls below: no plan-based throttling at the SDK layer.

Define a form in the studio dashboard at `/games/[slug]/feedback`. One form can have multiple fields. Supported field kinds:

- `rating-1-5`: a 1 to 5 scale.
- `short-text`: single-line string.
- `long-text`: multi-line string.
- `yes-no`: binary choice.

Each field gets a stable id (`q1`, `q2`, ...). Your submission matches answers to fields by that id.

### Default Control-node form (drop-in)

The fastest path: open the SDK's built-in form. It builds a CanvasLayer + Panel + VBoxContainer at runtime, awaits the player, then submits for you. No `.tscn` scene to wire, no node hierarchy to author.

```gdscript
var result: Dictionary = await playloop.feedback_form.open({
    "form_id": "ff_xyz_from_dashboard",
    "session_id": current_session_id,
    "parent": self,  # the Node the CanvasLayer attaches to
})

match result["outcome"]:
    "submitted":
        print("Saved as ", result["result"]["submissionId"])
    "dismissed":
        print("Player dismissed the form")
    "failed":
        push_warning("feedback failed: %s" % result["error"])
```

Pass a `theme_overrides` Dictionary to override colors, or your own `fields` Array to render a custom field set. The form sits on its own top-most `CanvasLayer` (`layer = 128`) so it never fights your game UI.

Only one default form can be on screen at a time: a second `open()` while one is already up resolves immediately as `failed` ("A feedback form is already open.") instead of stacking a second overlay. Check `PlayloopFeedbackForm.is_open()` to gate gameplay input that you read by polling (the backdrop only blocks UI-routed input).

The form shows a small "Powered by Playloop" badge at the bottom that opens [playloop.gg](https://playloop.gg) when tapped. It is on by default and on every free-tier game; studios on a paid plan can turn it off, which the SDK picks up automatically from the server. It never appears on a consent prompt.

The player can dismiss the form three ways, all equivalent to Cancel: the **Cancel** button, the **close (x)** in the top-right, or the **Escape** key. The card is centered and capped at a modest width, so it stays a dialog on large displays and shrinks to fit narrow ones rather than filling the screen (it honors your project's content-scale).

#### Resolving the session id

`open()` attributes the submission to the launch's session id. Pass it one of two ways:

- `session_id`: the resolved id, read from `playloop.telemetry.current_session_id()`.
- `session_id_provider`: a `Callable` returning the id as a `String`, resolved at **submit time** rather than open time.

`current_session_id()` is empty until the first telemetry flush mints the id, so if you prompt early in a launch (before any flush), pass a provider. It is read when the player submits, by which point the id usually exists. A dismissed form needs no session at all; the id is only required to submit, and a provider that still yields an empty id resolves the call as `failed` rather than attributing to a blank session.

```gdscript
var result: Dictionary = await playloop.feedback_form.open({
    "form_id": "ff_xyz_from_dashboard",
    "session_id_provider": func() -> String: return playloop.telemetry.current_session_id(),
    "parent": self,
})
```

### Custom UI (logic only)

If you already have a pause menu, skip the default form and call the submit API directly:

```gdscript
var asked_at: int = int(Time.get_unix_time_from_system())
# Your UI renders the form (rating + two text fields below)
# and resolves with the player's answers.
var result = await playloop.submit_feedback({
    "form_id": "ff_xyz_from_dashboard",
    "session_id": current_session_id,
    "responses": [
        { "field_id": "q1", "value": rating },        # rating-1-5
        { "field_id": "q2", "value": what_worked },   # short-text
        { "field_id": "q3", "value": what_didnt },    # long-text
    ],
    "asked_at_sec": asked_at,
    "answered_at_sec": int(Time.get_unix_time_from_system()),
})

if result is PlayloopError:
    push_warning("feedback failed: %s" % result.message)
else:
    print("Saved as ", result["submissionId"])
```

Every call lands as ONE submission (shared `submissionId`) with N answer rows. The dashboard reassembles them into a single card per submission on the tester detail page.

### Spam caps (anti-flood)

Standard feedback forms have two server-side limits per playtest session. These are the default; repeat voluntary forms opt out when created:

1. **By default, one submission per `(session, form)`**. Returns HTTP 409 with `reason: "already_submitted"`.
2. **At most 3 submissions per session across standard forms**. Returns HTTP 429 with `reason: "session_submission_limit"`.

Both come back as `PlayloopError`. Check `result.body.get("reason")` to branch:

```gdscript
var result = await playloop.submit_feedback({...})
if result is PlayloopError:
    var reason = result.body.get("reason", "") if result.body else ""
    if reason == "already_submitted":
        # Player already answered this form this session.
        pass
```

### When to show the form

Player Feedback is dev-triggered. The SDK never auto-opens the form. Common patterns:

- **Pause menu**: surface a "Send feedback" button.
- **Level complete / boss down**: render at the natural breath moment.
- **Back-to-menu handler**: capture answers, then call `end_session()` so the submission flushes with the session boundary.

⚠️ Do not call `submit_feedback` from `NOTIFICATION_WM_CLOSE_REQUEST` or other quit paths. The HTTP request may not flush before the process dies. Capture answers BEFORE you call `end_session()`.

## Bug Reports

Bug Reports let a player report a problem from inside your game, at a moment you choose. Each report is stored in Playloop, shows up on the game's dashboard, and routes to your studio's connected issue tracker automatically. The player writes the report; the SDK carries it and stamps on what it already knows about the launch (session, environment, platform, build version) so you don't have to thread that context through your UI.

Bug Reports is free for every studio. No plan-based throttling at the SDK layer.

### Default Control-node form (drop-in)

The fastest path: open the SDK's built-in form. It builds a CanvasLayer + Panel + VBoxContainer at runtime, collects a title, a description, and a severity, awaits the player, then submits for you. No `.tscn` scene to wire, no node hierarchy to author.

```gdscript
var result: Dictionary = await playloop.bug_report_form.open({
    "parent": self,  # the Node the CanvasLayer attaches to
})

match result["outcome"]:
    "submitted":
        print("Filed as ", result["result"]["bug_report_id"])
    "dismissed":
        print("Player dismissed the form")
    "failed":
        push_warning("bug report failed: %s" % result["error"].message)
```

Pass a `theme_overrides` Dictionary to override colors (same keys as the feedback form, plus `title`, `title_label`, `description_label`, `severity_label`, `submit_label`). The form sits on its own top-most `CanvasLayer` (`layer = 128`) so it never fights your game UI.

Only one default form can be on screen at a time: a second `open()` while one is already up resolves immediately as `failed` ("A bug report form is already open.") instead of stacking a second overlay. Check `PlayloopBugReportForm.is_open()` to gate gameplay input that you read by polling (the backdrop only blocks UI-routed input).

The form shows the same "Powered by Playloop" badge as the feedback form (on by default, off automatically for paid studios), and the player can dismiss it three equivalent ways: the **Cancel** button, the **close (x)**, or the **Escape** key. The card is centered and capped at a modest width.

### Custom UI (logic only)

If you already have a pause menu or debug overlay, skip the default form and call the submit API directly. Your UI collects the report; the SDK carries it.

```gdscript
var result = await playloop.submit_bug_report({
    "title": "Fell through the floor",
    "description": "Walked into the boss gate and dropped out of the world.",
    "severity": "high",   # "low" | "medium" | "high" | "critical" (default "medium")
})

if result["ok"]:
    print("Filed as ", result["bug_report_id"], " (", result["routing_status"], ")")
else:
    push_warning("bug report failed: %s" % result["error"].message)
```

`submit()` returns a Dictionary rather than raising (GDScript has no exceptions):

- On success: `{ ok = true, bug_report_id, routing_status, idempotent }`. `routing_status` is where the report is in the pipeline (`pending` | `stored_only` | `routed` | `partial` | `failed`).
- On failure: `{ ok = false, error }` where `error` is a `PlayloopError`.

Optional fields:

- `session_id`: pin the report to a session. Omitted, the SDK resolves the current session from `playloop.telemetry.current_session_id()` **at submit time** (empty until the first flush; a report filed before then is submitted with no session id and still lands).
- `player_id`: your own account id, if you correlate reports to your accounts.
- `idempotency_key`: the SDK auto-generates one per `submit()` call so a network retry can't create a duplicate; pass your own to control the dedupe window across calls.
- `context`: extra detail. `environment`, `platform`, and `build_version` are auto-filled from what the SDK already knows; any field you pass wins. `device` is a flat Dictionary of primitives (GPU, screen size, OS build, …) you supply.

```gdscript
await playloop.submit_bug_report({
    "title": "Shader flicker",
    "description": "Water surface strobes on the second island.",
    "context": {
        "build_version": "1.4.2",
        "device": { "gpu": "RTX 4090", "resolution": "2560x1440" },
    },
})
```

### When to show the form

Bug Reports is dev-triggered. The SDK never auto-opens it. Common patterns:

- **Pause menu**: a "Report a bug" button.
- **A debug / dev overlay**: bind it to a key.
- **Right after a weird moment**: surface it when the player rage-quits a level or hits a soft-lock recovery.

⚠️ Do not call `submit_bug_report` from `NOTIFICATION_WM_CLOSE_REQUEST` or other quit paths. The HTTP request may not flush before the process dies. Capture the report BEFORE you call `end_session()`.

## Tests

The SDK ships with a headless test runner, no GUT, no extra dependencies:

```bash
# One-time: populate the global script class cache
godot --headless --path . --import

# Run all tests
godot --headless --path . --script res://tests/runner.gd
```

Discovers every `tests/unit/**/*_test.gd`, calls every `test_*` method, supports `await`, exits non-zero on failure.

## Where to go next

- **Full docs**: <https://playloop.gg/docs>
- **All SDKs**: <https://playloop.gg/docs/sdks>
- **Dashboard**: <https://playloop.gg/dashboard>
- **Live example** (no signup): <https://playloop.gg/demo>
- **Roadmap**: <https://playloop.gg/roadmap>
- **SDK troubleshooting**: <https://playloop.gg/docs/sdk/troubleshooting>

The Godot Editor menu also includes a **Project > Tools > Playloop > Docs** submenu (**Open Docs** and **Open Roadmap**) for quick access.

Sibling packages: `gg.playloop.sdk` (Unity UPM), `PlayloopSDK` (Unreal plugin), `playloop` (Python), `@playloop/sdk` (TypeScript).

## License

MIT

### Repeat voluntary feedback and safe retries

Forms default to one submission per form/session and three standard-form submissions per session. Enable **Allow repeat voluntary feedback** when creating a form for a player-opened feedback button. That form accepts new notes in the same session without consuming the standard-form allowance. It never schedules prompts.

Pass `"request_id": saved_request_id` to reuse a request ID across calls. The SDK generates a fresh ID when omitted and keeps it unchanged during transport retries. Persist the ID with the original session ID, form ID, answers and timestamps until delivery is acknowledged. Cancellation or a lost response does not prove the server rejected the note. Retry the unchanged request to receive its original receipt. Changed answers or timestamps under the same ID return `idempotency_conflict` (409). A new note needs a new ID. Retain the draft on error; only an acknowledged receipt means delivered. Existing rate limits still apply.
