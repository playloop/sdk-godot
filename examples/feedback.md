# Player Feedback example

Minimum integration for the multi-field Player Feedback surface.

## Setup

1. Open `/games/<slug>/feedback` in your Playloop dashboard and create a form.
2. Copy the form's `ff_...` id.
3. Drop the script below into your project (or attach it to a UI Button's `pressed` signal).

## Default Control-node form

The fastest path. One call. The SDK builds a CanvasLayer + Panel + VBoxContainer at runtime, renders one widget per field kind, awaits the player, and submits when they click Send.

```gdscript
extends Node

const PlayloopScript = preload("res://addons/playloop/playloop.gd")

@export var api_key: String = "pl_ik_..."
@export var form_id: String = "ff_..."

var playloop: Playloop


func _ready() -> void:
    playloop = PlayloopScript.new(self)
    playloop.configure({
        "api_key": api_key,
    })
    # configure() auto-fires `session_start`; the server mints the session id on
    # the first telemetry flush. There is NO `sessions.start()` call to make.


# Wire this to a "Send feedback" button in your pause menu.
func _on_send_feedback_pressed() -> void:
    var result: Dictionary = await playloop.feedback_form.open({
        "form_id": form_id,
        # Resolve the session id at SUBMIT time. current_session_id() is empty
        # until the first flush, so pass a provider rather than a snapshot.
        "session_id_provider": func() -> String: return playloop.telemetry.current_session_id(),
        "parent": self,
    })
    match result["outcome"]:
        "submitted":
            print("[Playloop example] submission %s, %d answers"
                % [result["result"]["submissionId"], (result["response_ids"] as Array).size()])
        "dismissed":
            print("[Playloop example] player dismissed the form")
        "failed":
            push_warning("[Playloop example] failed: %s" % result["error"].message)
```

## Custom UI

When you already render your own overlay, skip the default form and submit directly. Your UI collects the answers; the SDK just carries them.

```gdscript
func _submit_from_my_pause_menu(rating: String, comment: String) -> void:
    var result = await playloop.submit_feedback({
        "form_id": form_id,
        "session_id": playloop.telemetry.current_session_id(),
        "responses": [
            {"field_id": "q1", "value": rating},   # rating-1-5
            {"field_id": "q2", "value": comment},  # short-text
        ],
    })
    if result is PlayloopError:
        push_warning("Couldn't submit: %s" % result.message)
        return
    print("Saved as ", result["submissionId"])
```

## When to show the form

- **Pause menu**: surface a "Send feedback" button.
- **Level complete / boss down**: a natural breath moment.
- **Back-to-menu handler**: capture answers, then call `playloop.telemetry.end_session()` so the submission flushes with the session boundary.

Do not call `submit_feedback` from `NOTIFICATION_WM_CLOSE_REQUEST` or other quit paths. The HTTP request may not flush before the process dies.

## Customizing the default form

Pass `theme_overrides` to override colors. Pass your own `fields` Array instead of the dashboard-defined form to render a code-defined one:

```gdscript
var fields: Array = [
    {"id": "q1", "label": "How was the boss fight?", "kind": "rating-1-5", "required": true},
    {"id": "q2", "label": "Anything to fix?", "kind": "long-text"},
]
await playloop.feedback_form.open({
    "form_id": form_id,
    "session_id_provider": func() -> String: return playloop.telemetry.current_session_id(),
    "parent": self,
    "fields": fields,
    "theme_overrides": {
        "accent_color": Color(0.9, 0.4, 0.6, 1),
        "title": "Quick feedback",
    },
})
```
