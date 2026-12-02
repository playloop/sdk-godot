# Changelog

## Unreleased

### Fixed

- `fps_drop` no longer fires while the game window is unfocused. Many games
  cap their frame rate in the background on purpose, and the OS can slow an
  unfocused window too, so a low frame rate there is not stutter a player
  sees. Before this fix a game left open in the background sent one
  `fps_drop` every 5 seconds for as long as it stayed open, which crowded
  real progress events out of long sessions. Sampling pauses on focus loss
  and the rolling window restarts on refocus, so a drop needs fresh focused
  frames before it can fire.
- A game launched in the background now starts with `fps_drop` sampling
  paused. Godot only sends focus notifications on transitions, so the SDK
  reads the window's focus once when it starts instead of assuming focus.
- Web exports pause `fps_drop` sampling when the canvas loses focus. Godot's
  Web backend reports canvas focus as window focus, not application focus,
  so the earlier fix never paused on Web.

## 0.5.0 Git distribution

- Install from the public Git repository using the pinned v0.5.0 tag.
- Updated setup and release instructions for Git installation.


## [0.5.0] - 2026-05-23

### Auto-instrument suite, environment auto-derive, suppress-in-editor (added 2026-06-23)

Auto-emitted "useful by default" telemetry events, matching the Unity SDK:
`scene_changed` `{from, to}`, `fps_drop` `{medianFps, lowFps, windowSec}`,
`idle_start` `{idleAfterSec}` / `idle_end` `{idleDurationSec}`, and (opt-in)
`memory_pressure` `{totalMb, allocatedMb}`. Each has a per-event toggle
(`auto_instrument_scenes` / `_idle` / `_fps` / `_memory`) plus
`auto_instrument_idle_threshold_sec` / `auto_instrument_fps_drop_threshold`.
They flow through the normal buffer and flush path and are exposed on the
`PlayloopSettings` resource.

`environment` now auto-derives from the build when left at the default:
editor / debug builds become `dev`, release exports stay `production`. Any
explicit non-default slug still wins.

New `send_in_editor` option (default `false`): telemetry sends are suppressed
in the editor / debug builds so local playtesting doesn't pollute real session
data (a one-time warning explains the suppression and how to opt in). No effect
in a release export.

Session metadata now carries the cross-engine fingerprint on session create:
`engine` (`"godot"`), `engineVersion`, and `isEditor`.

### Removed: in-engine Event Config editor (added 2026-06-19)

Removed the `Project > Tools > Playloop > Event Config…` editor window
(`addons/playloop/editor/event_config_window.gd`). Per-event config is now
managed only from the web dashboard at
`playloop.gg/games/<slug>/settings/events`. The SDK still reads the resolved
config at runtime (the `sdk_ignore` / `link_to_summary` / `hide_from_ai`
filters and crash settings are unchanged) via `client.refresh_event_config()`;
only the in-editor *editing* surface (which wrote changes back with a
management key) is gone.

Pre-launch version pin. All four Playloop SDKs (Unity, Godot, Python,
TypeScript) are locked at `0.5.0` until first public launch. This keeps
`plugin.cfg`, the runtime `SDK_VERSION` constant on `playloop.gd`, and
the CHANGELOG aligned so the dashboard's "shipped on" attribution
stays accurate during the remaining pre-launch iterations.

### Player Feedback (added 2026-05-25)

Multi-field feedback forms, unified with the earlier single-question
prompt feature. Free for every studio.

- `addons/playloop/feedback/feedback_api.gd` (`PlayloopFeedbackApi`) with `submit(options)` for multi-field submissions to `POST /api/telemetry/feedback`.
- `addons/playloop/feedback/feedback_form.gd` (`PlayloopFeedbackForm`), a programmatic Control-node default form. `playloop.feedback_form.open({form_id, session_id, parent})` builds a CanvasLayer + Panel + VBoxContainer at runtime (no .tscn to maintain) and resolves when the player submits or cancels.
- `FIELD_KIND_RATING_1_5`, `FIELD_KIND_SHORT_TEXT`, `FIELD_KIND_LONG_TEXT`, `FIELD_KIND_YES_NO` constants. `long-text` is new to the multi-field path.
- `PlayloopFeedbackApi.default_fields()`, matches the dashboard's "New form" starter (1-5 rating + two text fields). Use it for a no-dashboard-setup integration.
- `playloop.submit_feedback({...})` top-level convenience wrapper.
- `playloop.feedback` / `playloop.feedback_form` accessors on the main `Playloop` class.

### Player Feedback form: session-id timing + single-open guard (added 2026-06-19)

- `feedback_form.open({...})` now accepts a `session_id_provider` Callable as an alternative to `session_id`. The provider is resolved at submit time (not open time), so a prompt shown before the first telemetry flush still attributes to the right session once the id is minted. A provider that yields an empty id resolves the form as `failed` instead of submitting against a blank session.
- A single-overlay guard rejects a second concurrent `open()` (resolving it as `failed`) so feedback backdrops can no longer stack and fight for input focus. New `PlayloopFeedbackForm.is_open()` lets game code gate polled gameplay input while the form is up.
- Added `tests/unit/feedback_form_test.gd` covering form construction, the submit and dismiss flows, the concurrent-open guard, and submit-time session-id resolution.

### Player Feedback form: "Powered by Playloop" badge (added 2026-06-19)

- The default feedback form now renders a small "Powered by Playloop" badge at the bottom that opens https://playloop.gg when tapped. Shown by default and on every free-tier game; studios on a paid plan can hide it, which the SDK resolves automatically from the server (`show_branding` on the event-config `game` block). The Playloop brand mark ships embedded in the addon (`feedback/branding_logo.gd`), so there is no texture asset to import.
- `PlayloopEventConfigStore.game_settings()` now carries `show_branding` (bool, default `true`).

### Player Feedback form: UI polish (added 2026-06-19)

- The default form now has a **close (x)** button in the top-right and dismisses on the **Escape** key, both equivalent to Cancel. Escape is handled via the `ui_cancel` action so it respects custom input maps.
- The card is centered with a capped, responsive width (a modest dialog on large displays, shrinks to fit narrow ones) instead of a fixed hard-positioned panel, honoring the project's content-scale.
- New form tests cover the close button, Escape dismissal, and the centered capped-width layout.

## [0.1.0] - 2026-05-13

Initial release.

### Added
- `Playloop` class with `configure()`, exposes `sessions` / `telemetry` / `discord`
- Sessions: `ingest_bytes` / `ingest_file` / `list` / `get_session` / `analyze`
- Telemetry: synchronous `track`, async `flush` + `auto_batch` via a child `Timer`
- Discord: `ingest({ channel_id, game, thread_id? })`
- Static `PlayloopWebhooks.verify`: HMAC-SHA256 via Godot's built-in `HMACContext`, constant-time compare
- `IHttpHandler`-style transport abstraction so tests can mock without HTTPRequest
- Headless test runner: `godot --headless --script res://tests/runner.gd`
- 45 unit tests covering construction, HTTP dispatcher, sessions, telemetry, discord, webhooks
