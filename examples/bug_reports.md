# Player Bug Reports example

Minimum integration for player-initiated bug reports.

## Setup

Bug Reports needs no dashboard setup. Wire the SDK, then surface the form (or the submit call) wherever a player might want to report a problem. Each report is stored in Playloop, shows on the game's dashboard, and routes to your studio's connected issue tracker automatically.

## Default Control-node form

The fastest path. One call. The SDK builds a CanvasLayer + Panel + VBoxContainer at runtime, collects a title, a description, and a severity, awaits the player, and submits when they click Send.

```gdscript
extends Node

const PlayloopScript = preload("res://addons/playloop/playloop.gd")

@export var api_key: String = "pl_ik_..."

var playloop: Playloop


func _ready() -> void:
    playloop = PlayloopScript.new(self)
    playloop.configure({
        "api_key": api_key,
    })


# Wire this to a "Report a bug" button in your pause menu.
func _on_report_bug_pressed() -> void:
    var result: Dictionary = await playloop.bug_report_form.open({
        "parent": self,
    })
    match result["outcome"]:
        "submitted":
            print("[Playloop example] filed as %s (%s)"
                % [result["result"]["bug_report_id"], result["result"]["routing_status"]])
        "dismissed":
            print("[Playloop example] player dismissed the form")
        "failed":
            push_warning("[Playloop example] failed: %s" % result["error"].message)
```

The SDK stamps the current session, environment, platform, and build version onto the report for you, so the form only asks the player for a title, a description, and how bad it is.

## Custom UI

When you already render your own overlay or debug menu, skip the default form and submit directly. Your UI collects the report; the SDK just carries it.

```gdscript
func _submit_from_my_debug_menu(title: String, details: String, severity: String) -> void:
    var result = await playloop.submit_bug_report({
        "title": title,
        "description": details,
        "severity": severity,   # "low" | "medium" | "high" | "critical"
    })
    if result["ok"]:
        print("Filed as ", result["bug_report_id"])
    else:
        push_warning("Couldn't file: %s" % result["error"].message)
```

Add extra context when you have it. `environment`, `platform`, and `build_version` are auto-filled; anything you pass wins, and `device` is a flat Dictionary you supply:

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

## Severity + result

`severity` defaults to `medium`. The submit call returns a Dictionary rather than raising:

- Success: `{ ok = true, bug_report_id, routing_status, idempotent }`. `routing_status` is where the report is in the pipeline (`pending`, `stored_only`, `routed`, `partial`, `failed`).
- Failure: `{ ok = false, error }`, where `error` is a `PlayloopError`.

The SDK auto-generates an idempotency key per submit call, so a network retry never files a duplicate report.

## When to show the form

- **Pause menu**: a "Report a bug" button.
- **Debug / dev overlay**: bind it to a key.
- **After a weird moment**: a soft-lock recovery, a rage-quit, an obviously wrong result.

Do not call `submit_bug_report` from `NOTIFICATION_WM_CLOSE_REQUEST` or other quit paths. The HTTP request may not flush before the process dies. Capture the report BEFORE you call `end_session()`.
