@tool
class_name PlayloopSettings
extends Resource

# Editor-authored configuration for the Playloop SDK. Pairs with the
# runtime `Playloop.configure(Dictionary)` API by exposing a typed,
# inspector-friendly Resource that serializes to the same Dictionary
# shape via `to_config_dict()`.
#
# Saved at `res://addons/playloop/PlayloopSettings.tres` by default.
# Loaded via `editor/playloop_settings_loader.gd`.
#
# This is a NEW surface. Existing Dictionary-based `configure()`
# callers keep working unchanged. The resource is consumed by the
# editor menu (Settings… window, Set Environment, Send Test Event) and
# is intended as the recommended "set it once in the inspector"
# pattern for game projects.

# Connection ---------------------------------------------------------------
@export_group("Connection")

# Playloop ingest API key (`pl_ik_...`). Required at runtime; the
# editor menu surfaces a friendly empty-state when this is blank so
# devs can paste a key without diving into the runtime config.
@export var api_key: String = ""

# Base URL the SDK talks to. Default is the canonical production
# host; dev / on-prem deployments override.
@export var base_url: String = "https://playloop.gg"

# Environment label stamped onto every session + sent as
# `X-Playloop-Environment` on every request. The editor menu Set
# Environment submenu writes this field. "Custom…" lets devs type a
# free-form value (stored in `custom_environment_override`). The
# resolver below prefers the override when `environment == "custom"`.
@export_enum("production", "demo", "dev", "custom") var environment: String = "dev"

# Free-form override used only when `environment == "custom"`. Stored
# separately so flipping back to "dev" doesn't lose the custom
# label the user typed earlier.
@export var custom_environment_override: String = ""

# Telemetry ----------------------------------------------------------------
@export_group("Telemetry")

# Heartbeat cadence in seconds. `0` disables heartbeats entirely.
# Sub-30s values are clamped at runtime with a warning: see
# `Playloop.MIN_HEARTBEAT_SEC`.
@export_range(0, 600, 1, "or_greater") var heartbeat_sec: int = 60

# Telemetry batch flush cadence in ms.
@export var telemetry_flush_interval_ms: int = 5000

# Max events buffered before a forced flush.
@export var telemetry_max_buffer_size: int = 200

# Auto-instrument ----------------------------------------------------------
@export_group("Auto-instrument")

# When false (the default), telemetry sends are SUPPRESSED while running in
# the Godot editor or a development (debug) build, so editor playtesting and
# local debug runs don't pollute your real session data. The SDK logs a
# one-time warning explaining the suppression and how to opt in. Set true to
# send from the editor / debug builds anyway (pair with a "dev" environment so
# the traffic is easy to filter out). No effect in a release export.
@export var send_in_editor: bool = false

# Auto-emit `scene_changed` when the active scene changes.
@export var auto_instrument_scenes: bool = true

# Auto-emit `idle_start` / `idle_end` around no-input stretches.
@export var auto_instrument_idle: bool = true

# Auto-emit `fps_drop` when the rolling median frame rate dips below the
# threshold below.
@export var auto_instrument_fps: bool = true

# Auto-emit `memory_pressure` when static memory approaches this run's peak.
# Opt-in (default off): it polls allocation every frame.
@export var auto_instrument_memory: bool = false

# Seconds of no input before `idle_start` fires. `0` resolves the platform
# default at runtime (30s desktop / 60s mobile).
@export_range(0, 600, 1, "or_greater") var auto_instrument_idle_threshold_sec: float = 0.0

# Rolling-median FPS below which `fps_drop` fires. `0` uses the SDK default (30).
@export_range(0, 240, 1, "or_greater") var auto_instrument_fps_drop_threshold: float = 0.0

# Networking ---------------------------------------------------------------
@export_group("Networking")

# Total HTTP attempts including the first call (so `3` = 1 try + 2
# retries). `1` disables retry.
@export_range(1, 10) var retry_attempts: int = 3

# Exponential-backoff base in ms.
@export var retry_base_ms: int = 250

# Exponential-backoff cap in ms.
@export var retry_max_ms: int = 5000

# Per-request timeout in seconds.
@export var timeout_s: float = 30.0


# Resolve the effective environment string. Returns
# `custom_environment_override` (stripped) when `environment` is
# "custom" and the override is non-empty; otherwise the raw enum
# value. Used by both `to_config_dict()` and the editor menu's
# Set Environment > Production checked-state mirror.
func resolved_environment() -> String:
    if environment == "custom":
        var override := custom_environment_override.strip_edges()
        if override != "":
            return override
        # Custom selected but no override typed yet. Fall back to
        # production so we never emit an empty env string. The editor
        # menu prompts for an override before persisting "custom".
        return "production"
    return environment


# Build the Dictionary shape `Playloop.configure()` accepts. Caller
# is responsible for `Playloop.new(parent).configure(settings.to_config_dict())`.
func to_config_dict() -> Dictionary:
    var out: Dictionary = {
        "api_key": api_key,
        "base_url": base_url,
        "environment": resolved_environment(),
        "heartbeat_sec": heartbeat_sec,
        "telemetry_flush_interval_ms": telemetry_flush_interval_ms,
        "telemetry_max_buffer_size": telemetry_max_buffer_size,
        "retry_attempts": retry_attempts,
        "retry_base_ms": retry_base_ms,
        "retry_max_ms": retry_max_ms,
        "timeout_s": timeout_s,
        "send_in_editor": send_in_editor,
        "auto_instrument_scenes": auto_instrument_scenes,
        "auto_instrument_idle": auto_instrument_idle,
        "auto_instrument_fps": auto_instrument_fps,
        "auto_instrument_memory": auto_instrument_memory,
        "auto_instrument_idle_threshold_sec": auto_instrument_idle_threshold_sec,
        "auto_instrument_fps_drop_threshold": auto_instrument_fps_drop_threshold,
    }
    return out
