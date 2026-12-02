# AGENTS.md: Playloop SDK for Godot

A guide for **AI coding agents** (Claude Code, Cursor, Copilot, Aider,
Continue, etc.) wiring the Playloop Godot SDK into a game. It mirrors the
README in agent-friendly form: the real client options, the methods the SDK
exposes, and the conventions that keep an integration correct. For prose
walkthroughs and dashboard screenshots, see <https://playloop.gg/docs>.

## What this SDK is

The official **Godot 4** SDK for Playloop: drop-in telemetry plus AI
playtest insights for indie games. Stream gameplay events and Playloop
returns structured insights, per-tester summaries, and per-build summaries,
with no custom backend to run. Pure **GDScript** (no .NET/Mono required),
async via Godot's native `await`. Min Godot **4.4**; works on every Godot 4
export target including Web.

## Install

```bash
git clone --branch v0.5.0 https://github.com/playloop/sdk-godot.git ../playloop-sdk-source
mkdir -p addons
cp -R ../playloop-sdk-source/addons/playloop addons/playloop
```

Then **Project → Project Settings → Plugins** → enable **Playloop**.

Each game has its own **Ingest key**. Open your game on
[playloop.gg](https://playloop.gg), go to **Connections → Godot**, and copy
the Ingest key. The SDK has **no dotenv loader**: a `.env` file won't
configure it. Supply the key via the inspector-authored `PlayloopSettings`
resource (`res://addons/playloop/PlayloopSettings.tres`) or a **real** OS
environment variable read with `OS.get_environment(...)`. Never commit it
(gitignore the `.tres`), and never ship the account-wide Management key in an
exported build (`.pck` files are inspectable).

**No ingest key yet?** With the Playloop MCP server available, an agent can
create the game programmatically: call the `create_game` tool (backed by
`POST /api/v1/games`, ADMIN/OWNER role) with `name` + `genre`; it returns
`{ game, ingestKey }` where `ingestKey` is the show-once `pl_ik_...` key.
Otherwise ask the dev to create the game and paste the Connections → Godot key.

## Initialize & configure

```gdscript
extends Node

func _ready() -> void:
    var client := Playloop.new(self)   # `self` is the host Node; HTTPRequest + Timer children attach here
    client.configure({
        "api_key":     OS.get_environment("PLAYLOOP_INGEST_KEY"),
        "environment": "demo",         # optional: keeps dev/demo/prod data separate
    })

    client.telemetry.track("unit_purchased", { "unit_id": "skeleton", "cost": 50 })
```

That is the entire happy-path integration: a `session_start` anchor fires on
`configure()`, batching/heartbeat/focus/shutdown are handled automatically,
and `device_id` auto-resolves to a stable per-device id.

### `configure({...})` options

| Key | Type | Default | Notes |
| --- | --- | --- | --- |
| `api_key` | `String` | - | **Required.** Your per-game Ingest key (`pl_ik_...`). |
| `base_url` | `String` | `https://playloop.gg` | Dev-only override (local testing). |
| `environment` | `String` | auto-derived | Sent as `X-Playloop-Environment`; auto-created on first use. Left at the default (`"dev"`), it derives from the build: editor / debug → `"dev"`, release export → `"production"`. Any explicit non-default slug (`"demo"`, `"production"`, …) wins. |
| `device_id` | `String` | auto-resolved | Override the hardware-derived device id. |
| `telemetry_flush_interval_ms` | `int` | `5000` | AutoBatch cadence. |
| `telemetry_max_buffer_size` | `int` | `200` | Force-flush threshold for the in-memory queue. |
| `heartbeat_sec` | `float` | `60.0` | Heartbeat cadence. `0` disables; values under 30 clamp to 30. |
| `timeout_s` | `float` | `30.0` | Per-request timeout. |
| `retry_attempts` | `int` | `3` | Total attempts incl. the first call. `1` disables retries. |
| `retry_base_ms` | `int` | `500` | Exponential-backoff base. |
| `retry_max_ms` | `int` | `5000` | Exponential-backoff cap. |
| `prefetch_experiments` | `bool` | `false` | Eagerly fetch A/B assignments on `configure()`. |
| `relay_secret` | `String` | - | Discord relay secret, sent as the `x-playloop-secret` header on Discord ingest calls. Copy it from **Connections > Discord** on playloop.gg (it's shown once; rotate it there any time). Trusted-relay use only; overridable per call on `discord.ingest`. |
| `install_shutdown_hooks` | `bool` | `true` | Auto-flush the session summary on window close. |
| `send_in_editor` | `bool` | `false` | When `false`, telemetry is **suppressed in the editor / debug builds** so local playtesting doesn't pollute real data (a one-time warning explains it). Set `true` to send anyway. Pair with `environment: "dev"`. No effect in a release export. |
| `auto_instrument_scenes` | `bool` | `true` | Auto-emit `scene_changed` `{from, to}` when the active scene changes. |
| `auto_instrument_idle` | `bool` | `true` | Auto-emit `idle_start` `{idleAfterSec}` / `idle_end` `{idleDurationSec}` around no-input stretches. |
| `auto_instrument_fps` | `bool` | `true` | Auto-emit `fps_drop` `{medianFps, lowFps, windowSec}` when the rolling-median frame rate dips below the threshold. Paused while the window is unfocused. |
| `auto_instrument_memory` | `bool` | `false` | Opt-in. Auto-emit `memory_pressure` `{totalMb, allocatedMb}` when static memory approaches this run's peak. |
| `auto_instrument_idle_threshold_sec` | `float` | `0.0` | Seconds of no input before `idle_start`. `0` = platform default (30s desktop / 60s mobile). |
| `auto_instrument_fps_drop_threshold` | `float` | `0.0` | Median FPS below which `fps_drop` fires. `0` = default (30). |

## The core API

Everything hangs off the configured `client`. **All network calls are
async (`await` them) and RETURN a `PlayloopError` on failure instead of
throwing**. GDScript has no `try/catch`, so always check
`if result is PlayloopError:` before using a result.

### Telemetry

```gdscript
client.telemetry.track("death", { "room": "cave-2" })   # SYNC: buffers in memory, don't await
client.telemetry.auto_batch()                            # flush every flush_interval_ms (Timer child)
await client.telemetry.flush()                           # flush now
client.telemetry.stop_auto_batch()
var sid := client.telemetry.current_session_id()         # "" until the first flush mints it
```

`track(name, data)` is synchronous. It appends to a buffer. AutoBatch,
heartbeat (`session_heartbeat` every `heartbeat_sec`), focus tracking
(`focus_lost`/`focus_gained`), and clean-shutdown flush are automatic.

**Auto-instrumented events** also fire for free (toggle each via the
`auto_instrument_*` options above): `scene_changed`, `fps_drop`,
`idle_start` / `idle_end`, and (opt-in) `memory_pressure`. They flow through
the same buffer + flush path, so the `send_in_editor` suppression applies to
them too.

### Session state (end-of-session summary)

Anything on `client.state` is summarized as the session's resolution state.
Keep updating it as the player progresses. The accumulator rides every
heartbeat, so Playloop sees how state *changed* over the run, not just the
final value. Use it for outcomes (final score, did-they-finish), not
per-action events.

```gdscript
client.state.set_state({ "final_souls": player_souls })   # merge; last-writer-wins; null deletes a key
client.state.increment_state({ "kills_total": 1 })        # numeric add
client.state.snapshot()                                   # defensive copy
client.state.flush_session_end()                          # force-flush session_summary now (idempotent)
client.state.clear_state()                                # reset for a "new game" mid-session
```

Reliability is best-effort: clean shutdowns flush; force-quits don't. If a
field MUST survive a crash, fire it as a normal `telemetry.track()` event too.

### Sessions (video/audio upload + read)

```gdscript
var session = await client.sessions.ingest_bytes(bytes, "my-game", { "title": "..." })
var session = await client.sessions.ingest_file("res://session.mp4", "my-game")
var list    = await client.sessions.list({ "limit": 10, "game": "my-game" })
var one     = await client.sessions.get_session("ses_id")
var redo    = await client.sessions.analyze("ses_id")     # re-run analysis
```

### A/B experiments

Run experiments from the dashboard and read the player's variant in-game.
Assignment is server-decided and deterministic per device. `variant()` is
async and **never returns a `PlayloopError`**. It returns the variant
string or `null`, so it's safe to call straight from gameplay.

```gdscript
client.configure({ "api_key": "..." })  # the key identifies the game

var v = await client.experiments.variant("exp_tutorial_v2")
if v == "treatment":
    show_new_tutorial()
else:
    show_classic_tutorial()   # "control", or null if the experiment isn't running

await client.experiments.refresh()   # re-pull assignments on demand
```

Assignments fetch lazily on the first `variant()` call (set
`prefetch_experiments: true` to warm them at startup), cache for the session,
and ride the first telemetry flush so the dashboard counts each session under
its variant.

### Crash reports

GDScript has no global uncaught-exception trap, so call `report_crash`
explicitly from your own error handlers. The report persists locally and
flushes on the next session start.

```gdscript
func _on_my_function_failed(err: Error) -> void:
    client.report_crash(get_stack(), str(err))
```

Per-game knobs (master switch, recent-events count, sample rate) live under
**Settings → Events** on the dashboard.

### Discord ingest

Relay a Discord channel (optionally a thread) into a playtest session so the
conversation folds in alongside telemetry. **This call needs a Management
key (`pl_mgmt_...`), not the Ingest key**, plus the account's **Discord relay
secret**, sent as the `x-playloop-secret` header (calls without it are
rejected). Copy the secret from **Connections > Discord** on playloop.gg
(it's shown once; rotate it there any time). Run it from a trusted relay
(bot/server bridge), never a packaged player build. Keep the secret
server-side like the management key.

```gdscript
client.configure({
    "api_key":      OS.get_environment("PLAYLOOP_MGMT_KEY"),
    "relay_secret": OS.get_environment("PLAYLOOP_DISCORD_RELAY_SECRET"),
})

var result = await client.discord.ingest({
    "channel_id": "123456789012345678",
    "game":       "my-game",          # game slug or id
    # "thread_id": "...",             # optional
    # "relay_secret": "...",          # optional per-call override
})
```

### Webhooks

Verify HMAC signatures on incoming `session.analyzed` / `session.failed`
events. **Synchronous**: pure HMAC + JSON parse, no I/O, don't `await`.

```gdscript
const PlayloopWebhooks = preload("res://addons/playloop/webhooks/playloop_webhooks.gd")

var event = PlayloopWebhooks.verify(body, signature, secret)
if event is PlayloopError:
    push_error(str(event))
    return
if event["event"] == "session.analyzed":
    print("%d insights ready" % event["insights"].size())
```

Configure the URL + secret at
[Settings → Webhooks](https://playloop.gg/settings/webhooks). Webhook
delivery is free on every tier.

### Per-event config (optional)

The ingest key identifies the game, so the SDK pulls per-event behavior from
the dashboard at `/games/<slug>/settings/events` on `configure()` with no
extra config: drop an event before it hits the network, merge its payload
into the session state, or hide it from AI findings. Pull mid-session in dev
with `await client.refresh_event_config()`.

## Heatmaps

Playloop aggregates per-room heatmaps from events named exactly `player_pos`
with payload `{ x, y, room }`. Stream from `_physics_process(delta)` or a
`Timer` at 10–20Hz.

```gdscript
client.telemetry.track("player_pos", {
    "x": global_position.x, "y": global_position.y, "room": current_room.name,
})
```

`x`/`y` must be finite world-space numbers; `room` a non-empty string,
stable across sessions for the same logical area. Events missing a field are
dropped server-side.

## Linking a tester (Tester Keys)

If your studio distributes beta keys via Playloop Tester Keys, the SDK can
correlate each redeemed key back to in-game sessions. The tester pastes their
`pl_tt_...` claim token once; from then on their sessions auto-tag with their
chosen handle. The ingest key identifies the game, so no extra config is
needed. Persist the `claim_token` locally at link time. `unlink_tester`
requires it.

```gdscript
# Link (minimal, 3 lines in your main menu):
var token: String = $TesterTokenInput.text
if token != "":
    await client.link_tester({ "claim_token": token })   # remember `token` for unlink later

# Show who they're playing as + offer "Switch tester":
var tester = await client.get_current_tester()
if not (tester is PlayloopError) and tester["linked"]:
    $PlayingAsLabel.text = "Playing as %s" % tester["handle"]
    # on Switch: await client.unlink_tester({ "claim_token": stored_claim_token })
```

All three return a `Dictionary` on success or a `PlayloopError` on failure,
and are idempotent (re-linking returns `alreadyLinked: true`). On rejection
read `result.body["reason"]`. `"unknown"` (404) is a uniform reject
(bad/wrong/elsewhere-bound token); the usual real-world cause is the tester
switching devices.

## Player feedback forms

Player Feedback is free for every studio (authoring and runtime). Define a
form on the dashboard at `/games/[slug]/feedback` with one or more fields;
each field gets a stable id (`q1`, `q2`, …). Supported kinds: `rating-1-5`,
`short-text`, `long-text`, `yes-no`.

### Built-in default form (drop-in)

The fastest path: the SDK builds the UI at runtime, awaits the player, and
submits for you. No scene to author. It sits on its own top-most CanvasLayer
so it never fights your game UI.

```gdscript
var result: Dictionary = await client.feedback_form.open({
    "form_id":    "ff_xyz_from_dashboard",
    "session_id": client.telemetry.current_session_id(),
    "parent":     self,
})

match result["outcome"]:
    "submitted": print("Saved as ", result["result"]["submissionId"])
    "dismissed": pass   # Cancel / close (x) / Escape
    "failed":    push_warning("feedback failed: %s" % result["error"])
```

`current_session_id()` is empty until the first telemetry flush, so if you
prompt very early in a launch pass a `session_id_provider` Callable instead
of `session_id`. It's resolved at submit time:

```gdscript
"session_id_provider": func() -> String: return client.telemetry.current_session_id(),
```

Pass `theme_overrides` to recolor, or your own `fields` Array for a custom
set. Only one default form can be open at a time; `PlayloopFeedbackForm.is_open()`
gates polled gameplay input.

### Custom UI (submit logic only)

If you already have a pause menu, render the fields yourself and submit
directly:

```gdscript
var result = await client.submit_feedback({
    "form_id":         "ff_xyz_from_dashboard",
    "session_id":      current_session_id,
    "responses": [
        { "field_id": "q1", "value": "5" },          # rating-1-5 (stringify the number)
        { "field_id": "q2", "value": what_worked },   # short-text
        { "field_id": "q3", "value": what_didnt },    # long-text
    ],
    "asked_at_sec":    asked_at,                       # optional
    "answered_at_sec": int(Time.get_unix_time_from_system()),  # optional
})
if result is PlayloopError:
    push_warning("feedback failed: %s" % result.message)
else:
    print("Saved as ", result["submissionId"])
```

Each call is ONE submission with N answer rows. Server-side spam caps apply
per session: one submission per `(session, form)` (HTTP 409
`reason: "already_submitted"`) and at most 3 submissions per session across
standard forms (HTTP 429 `reason: "session_submission_limit"`).

**When to show it:** feedback is dev-triggered. The SDK never auto-opens.
Surface a "Send feedback" button in the pause menu, render at a level-complete
breath, or capture answers in a back-to-menu handler. Do **not** submit from a
quit/`NOTIFICATION_WM_CLOSE_REQUEST` path. The request may not flush before
the process dies; capture answers before `end_session()`.

## Player bug reports

Bug Reports is free for every studio. A player reports a problem from inside
your game at a moment you choose; the report is stored in Playloop, shows on
the game's dashboard, and routes to the studio's connected issue tracker
automatically. The SDK auto-fills session + environment + platform + build
version, so your UI only collects the title / description / severity.

### Built-in default form (drop-in)

```gdscript
var result: Dictionary = await client.bug_report_form.open({
    "parent": self,
})

match result["outcome"]:
    "submitted": print("Filed as ", result["result"]["bug_report_id"])
    "dismissed": pass   # Cancel / close (x) / Escape
    "failed":    push_warning("bug report failed: %s" % result["error"].message)
```

Pass `theme_overrides` to recolor. Only one default form can be open at a time;
`PlayloopBugReportForm.is_open()` gates polled gameplay input.

### Custom UI (submit logic only)

```gdscript
var result = await client.submit_bug_report({
    "title":       "Fell through the floor",
    "description": "Dropped out of the world at the boss gate.",
    "severity":    "high",   # low | medium | high | critical (default medium)
})
if result["ok"]:
    print("Filed as ", result["bug_report_id"])
else:
    push_warning("bug report failed: %s" % result["error"].message)
```

`submit()` returns a Dictionary (GDScript has no exceptions): success is
`{ ok = true, bug_report_id, routing_status, idempotent }`, failure is
`{ ok = false, error = PlayloopError }`. Optional fields: `session_id` (else
resolved from telemetry at submit time), `player_id`, `idempotency_key`
(auto-generated per call so a retry can't duplicate), and `context`
(`environment` / `platform` / `build_version` auto-filled, your values win;
`device` is a flat primitive Dictionary you supply).

**When to show it:** dev-triggered, never auto-opened. A "Report a bug" button
in the pause menu, a debug-overlay keybind, or right after a weird moment. Do
**not** submit from a quit/`NOTIFICATION_WM_CLOSE_REQUEST` path.

## Retries & error handling

Every HTTP call retries transient failures automatically (`429/500/502/503/504`
and network errors) with exponential backoff, jitter, and `Retry-After`
support. Tune via `retry_attempts` / `retry_base_ms` / `retry_max_ms`; set
`retry_attempts: 1` to disable. Errors are always **returned** as
`PlayloopError` (with `.message`, `.status`, `.body`), never thrown.

## Shutdown

```gdscript
client.close()   # flushes the final batch + session_summary, stops timers
```

With `install_shutdown_hooks` (default true) the SDK also flushes on window
close. Call `client.end_session()` at game-defined boundaries (quit-to-menu,
end of a level that ends the playtest).

## Using this with your coding agent

When wiring this SDK into a project, an agent should:

1. **Construct once, pass it around.** `Playloop.new(self)` then
   `configure({...})` in an early-loaded autoload/Node, and hand the `client`
   to systems that emit events, not a fresh `new()` per scene. **Never name
   that autoload `Playloop`**: it collides with the SDK's `class_name
   Playloop`. Name it `PlayloopClient` (or `PL`) and hold the instance on a
   `var client` (a `Playloop` is a RefCounted, not the Node itself).
2. **Supply the Ingest key via the `PlayloopSettings` resource or a real OS
   env var** (there is no dotenv loader; a `.env` file does nothing). Never
   hardcode or commit it; keep the Management key server-side only.
3. **Always branch on `if result is PlayloopError:`** for every `await`ed call
   except `experiments.variant()` (which returns the string or `null`).
   `track()` and `webhooks.verify()` are synchronous, so don't `await` them.
4. **Use `track()` for events, `client.state` for end-of-session outcomes,**
   and reserve `player_pos` (10–20Hz, `{ x, y, room }`) for heatmaps.
5. **Wire feedback to a player-initiated moment** (button, level complete),
   never to a quit path; capture answers before `end_session()`.
6. **Keep the same option names and method shapes across SDKs.** This Godot
   surface mirrors the TypeScript, Python, Unity, and Unreal SDKs.

## Tests

The SDK ships a headless runner, no extra dependencies:

```bash
godot --headless --path . --import                          # populate the class cache (once)
godot --headless --path . --script res://tests/runner.gd    # run the suite
```

## Where to go next

- **Full docs**: <https://playloop.gg/docs>
- **All SDKs**: <https://playloop.gg/docs/sdks>
- **SDK troubleshooting**: <https://playloop.gg/docs/sdk/troubleshooting>
- **Live example (no signup)**: <https://playloop.gg/demo>

Sibling packages: `@playloop/sdk` (TypeScript), `playloop` (Python), `gg.playloop.sdk`
(Unity UPM), `PlayloopSDK` (Unreal plugin).

### Repeat voluntary feedback and safe retries

Forms default to one submission per form/session and three standard-form submissions per session. Enable **Allow repeat voluntary feedback** when creating a form for a player-opened feedback button. That form accepts new notes in the same session without consuming the standard-form allowance. It never schedules prompts.

Pass `"request_id": saved_request_id` to reuse a request ID across calls. The SDK generates a fresh ID when omitted and keeps it unchanged during transport retries. Persist the ID with the original session ID, form ID, answers and timestamps until delivery is acknowledged. Cancellation or a lost response does not prove the server rejected the note. Retry the unchanged request to receive its original receipt. Changed answers or timestamps under the same ID return `idempotency_conflict` (409). A new note needs a new ID. Retain the draft on error; only an acknowledged receipt means delivered. Existing rate limits still apply.
