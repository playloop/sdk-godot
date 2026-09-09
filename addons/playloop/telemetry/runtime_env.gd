class_name PlayloopRuntimeEnv
extends RefCounted

# Single source of truth for the build-environment facts the SDK reads at
# runtime: "are we in the editor?", "is this a development build?", and the
# engine fingerprint. Centralised here so the environment auto-derive
# (Playloop.configure), the suppress-in-editor gate (PlayloopTelemetryApi),
# and the session-metadata stamp all agree on the same answer.
#
# Mirrors the Unity SDK's PlayloopRuntimeEnv exactly so the cross-engine
# session-metadata fields (`engine` / `engineVersion` / `isEditor`) and the
# env auto-derive behave identically across SDKs.
#
# Every member is a cheap Engine/OS read. All static. No instance needed.

# Cross-engine engine fingerprint. Always "godot" for this SDK.
const ENGINE_NAME := "godot"


# The engine version string (Engine.get_version_info()["string"], e.g.
# "4.5.1.stable.mono"). Empty only if the read somehow fails.
static func engine_version() -> String:
    if Engine == null:
        return ""
    var info: Dictionary = Engine.get_version_info()
    return str(info.get("string", ""))


# True when running inside the Godot editor (play-mode from the editor,
# or any --editor/--import tool context). False in an exported player.
static func is_editor() -> bool:
    if Engine != null and Engine.is_editor_hint():
        return true
    # `editor` feature tag is present for editor + editor-run play mode.
    if OS != null and OS.has_feature("editor"):
        return true
    return false


# True when this is a development build: the editor, an editor-run play
# session, or a debug (non-release) export. Drives both the environment
# auto-derive and the suppress-in-editor gate. False for a release export.
static func is_development_build() -> bool:
    if is_editor():
        return true
    if OS != null and OS.is_debug_build():
        return true
    return false


# Derive an environment slug from the build when the consumer left
# `environment` at its default ("dev") or empty: a development build
# (editor / debug export) stays "dev", a release export becomes "production".
# An explicit non-default environment always wins and never reaches this
# method.
static func derive_environment() -> String:
    return "dev" if is_development_build() else "production"
