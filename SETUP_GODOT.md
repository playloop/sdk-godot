# Set up Playloop in this Godot project

You are an AI coding agent. The user has asked you to install and configure **Playloop**, a player-behavior telemetry SDK, into the Godot project you're currently working in.

Follow the steps below in order. Skip any step that's already done.

## Prerequisites

- Godot **4.4** or newer. The SDK uses 4.x `await` and Signal semantics.
- GDScript only. No .NET / Mono required.
- You should have been given an ingest key starting with `pl_ik_`. Each game has its own ingest key. The user can copy theirs from the game's **Connections → Godot** page on https://playloop.gg.
  - **No key yet?** If you have access to the Playloop MCP server, you can create the game (and get its ingest key) programmatically: call the **`create_game`** tool (backed by `POST /api/v1/games`, requires an ADMIN or OWNER role) with a `name` + `genre`. It returns `{ game, ingestKey }`, where `ingestKey` is the show-once `pl_ik_...` key to use below. Otherwise, ask the user to create the game on https://playloop.gg and paste the **Connections → Godot** ingest key.

## Step 1. Copy the addon

The SDK ships as a Godot editor plugin. Clone `https://github.com/playloop/sdk-godot.git` at tag `v0.5.0` into a directory outside the Godot project and copy its `addons/playloop/` folder into the user's project so the path becomes `res://addons/playloop/`.

If `res://addons/playloop/` already exists, skip this step.

## Step 2. Enable the plugin

In Godot, open **Project → Project Settings → Plugins** and tick the box next to **Playloop**.

If you can't run the editor (you're a headless agent), instead edit `project.godot` and ensure the `[editor_plugins]` section contains:

```
enabled=PackedStringArray("res://addons/playloop/plugin.cfg")
```

## Step 3. Store the key

The SDK has **no dotenv loader**: a `.env` file at the project root does nothing on its own, and `OS.get_environment(...)` only reads variables that are actually present in the OS/shell environment. A committed `.env` file will NOT populate it: the key would silently be empty, and `configure()` would build a disabled client that no-ops every call. Pick one of the two supported paths instead:

**Option A: PlayloopSettings resource (recommended, no env plumbing).** In the Godot editor, open **Project → Tools → Playloop → Settings…** and paste the ingest key (this authors `res://addons/playloop/PlayloopSettings.tres`; you can also create that resource directly and set its `api_key`). Add that `.tres` to `.gitignore` so the key stays out of source control. Step 4 loads it.

**Option B: real OS environment variable.** Export `PLAYLOOP_INGEST_KEY` in the actual shell/OS that launches Godot (a launcher script, a CI secret, your shell profile), then read it with `OS.get_environment("PLAYLOOP_INGEST_KEY")`. Again: a `.env` file does not do this for you.

Never hardcode the key in a committed `.gd` file. The ingest key is write-only and is meant to ship inside the exported player build; the account-wide Management key (`pl_mgmt_...`) is not. Keep it server-side only.

## Step 4. Bootstrap autoload

Create `res://autoload/playloop_bootstrap.gd`:

```gdscript
extends Node

# A Playloop instance is a RefCounted, not a Node, so the autoload Node HOLDS
# the client on a var rather than being the client.
var client

func _ready() -> void:
    client = Playloop.new(self)   # `self` is the Node the SDK attaches its HTTPRequest + Timer children to

    # Option A: load the inspector-authored settings resource (Step 3):
    var settings: PlayloopSettings = load("res://addons/playloop/PlayloopSettings.tres")
    client.configure(settings.to_config_dict())

    # Option B: configure inline from a real OS env var instead of the resource:
    # client.configure({
    #     "api_key":     OS.get_environment("PLAYLOOP_INGEST_KEY"),
    #     "environment": "production",
    # })

    # A `session_start` event fires automatically inside configure(); batching,
    # heartbeat, focus tracking, and the shutdown flush are all handled for you.
    # Start the background flush timer so buffered events ship on an interval:
    client.telemetry.auto_batch()
```

Register it as an autoload named **`PlayloopClient`**, NOT `Playloop`. The SDK already defines a global class `Playloop` (`class_name Playloop` in `addons/playloop/playloop.gd`); an autoload with that same name collides with and shadows the class, so `Playloop.new(...)` inside your bootstrap would fail to resolve. Use `PlayloopClient` (or a short alias like `PL`):

**Project → Project Settings → Autoload**, add `res://autoload/playloop_bootstrap.gd` with the name `PlayloopClient`. Or edit `project.godot` directly:

```
[autoload]
PlayloopClient="*res://autoload/playloop_bootstrap.gd"
```

The `*` makes it a singleton.

## Step 5. Track your first event

Pick one existing line in the user's code where something interesting happens, and add:

```gdscript
PlayloopClient.client.telemetry.track("level_completed", {
    "level":  3,
    "deaths": 0,
})
```

`telemetry.track(...)` is **synchronous**: don't `await` it. It buffers the event in memory; `auto_batch()` (Step 4) ships buffered events on an interval, and a clean shutdown flushes the rest.

## Step 6. Verify

Open the project in Godot. Godot's Output panel should be silent. If you see `Identifier "PlayloopClient" not found`, the autoload didn't register. Re-check Step 4. If Godot reports a name conflict on `Playloop` (a class/autoload clash), you named the autoload `Playloop` instead of `PlayloopClient`. Rename it.

Note: telemetry is **suppressed in the editor and in debug builds by default** (`send_in_editor` defaults to `false`), so a silent Output panel is expected and does NOT mean events are flowing. See Step 7 to actually see events during local testing.

If you can't open the editor (headless), at least run:

```bash
godot --headless --check-only res://addons/playloop/plugin.cfg
```

to confirm the plugin file is well-formed.

## Step 7. See events during local testing (suppress-in-editor)

By default the SDK does **not** send telemetry from the Godot editor or a debug build (`send_in_editor` defaults to `false`), so local playtesting doesn't pollute real session data. It logs a one-time warning and silently drops events. If you want to confirm events actually reach Playloop while testing locally, opt in, and tag the traffic as `dev` so it's easy to filter out later:

```gdscript
client.configure({
    "api_key":        OS.get_environment("PLAYLOOP_INGEST_KEY"),
    "send_in_editor": true,
    "environment":    "dev",
})
```

(Or set `send_in_editor` + `environment` on the PlayloopSettings resource.) This has no effect in a release export, which always sends. Revert `send_in_editor` to `false` before shipping.

## Things you must not do

- **Do not commit the ingest key to source control.** Use the gitignored `PlayloopSettings.tres` or a real OS env var (Step 3). The key MAY ship inside the exported player build (it's write-only) but must not land in a repo.
- **Do not ship the Management key** (starts with `pl_mgmt_`). Those are account-wide admin keys for server-side scripts only.
- **Do not rely on a `.env` file to configure the SDK.** There is no dotenv loader; a `.env` file at the project root is inert (Step 3).
- **Do not name the autoload `Playloop`.** It collides with the SDK's `class_name Playloop`. Use `PlayloopClient` (Step 4).
- **Do not pin a base URL other than `https://playloop.gg`** unless the user explicitly provides a development or test endpoint.

## When you are done

Tell the user, verbatim:

> Playloop is installed. Play the game for a few seconds, then check https://playloop.gg/sessions. Your first session should appear within a minute. (Note: while testing in the editor, events are suppressed by default. Set `send_in_editor: true` if you want to see them during local runs.)

## If you get stuck

Full SDK reference, gotchas, and the public API surface live in `AGENTS.md` at the repo root: https://github.com/playloop/sdk-godot/blob/main/AGENTS.md. Read that if a Step above raises questions you can't resolve from this file alone.
