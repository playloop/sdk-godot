@tool
extends RefCounted

# Centralized URL constants for the editor menu surface. Keeping these
# in one place means we change one file when the dashboard host or
# docs path moves.

const DASHBOARD_URL_TEMPLATE := "https://playloop.gg/games/{slug}/dashboard?env={env}"
const DASHBOARD_EVENTS_URL_TEMPLATE := "https://playloop.gg/games/{slug}/settings/events"
const DOCS_URL := "https://playloop.gg/sdks#godot"
const ROADMAP_URL := "https://playloop.gg/roadmap"
const REPO_URL := "https://github.com/playloop/sdk-godot"
const SETTINGS_URL := "https://playloop.gg/settings"


# Build the dashboard deep-link for a given game slug + environment.
# Falls back to the bare dashboard host if slug is empty.
static func dashboard_for(slug: String, env: String = "production") -> String:
    var trimmed := slug.strip_edges()
    if trimmed == "":
        return "https://playloop.gg"
    var safe_env := env.strip_edges()
    if safe_env == "":
        safe_env = "production"
    return DASHBOARD_URL_TEMPLATE \
        .replace("{slug}", trimmed.uri_encode()) \
        .replace("{env}", safe_env.uri_encode())


# Dashboard URL for the Events config section of a given game.
static func dashboard_events_for(slug: String) -> String:
    var trimmed := slug.strip_edges()
    if trimmed == "":
        return "https://playloop.gg"
    return DASHBOARD_EVENTS_URL_TEMPLATE.replace("{slug}", trimmed.uri_encode())
