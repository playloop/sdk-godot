# Heatmaps: the `player_pos` event

Playloop builds per-room heatmaps from telemetry events named exactly
`player_pos` with a payload of `{ x, y, room }`. The SDK has always
supported arbitrary events; this file shows the convention so your data
shows up on the dashboard.

## Minimal example

Attach this script to your player CharacterBody2D / Node2D. A `Timer`
node fires every 0.1s (10Hz), which is the right cadence for clean
maps without inflating event counts.

```gdscript
extends CharacterBody2D

# Your bootstrap autoload (named PlayloopClient, NOT Playloop) holds the client.
@onready var client = PlayloopClient.client          # however your project wires the SDK
@export var current_room: String = "tutorial_01"

const STAMP_INTERVAL := 0.1                              # 10Hz

func _ready() -> void:
    var t := Timer.new()
    t.wait_time = STAMP_INTERVAL
    t.autostart = true
    t.timeout.connect(_on_stamp)
    add_child(t)

func _on_stamp() -> void:
    client.telemetry.track("player_pos", {
        "x":    global_position.x,
        "y":    global_position.y,
        "room": current_room,
    })
```

Or, if you'd rather stamp inside `_physics_process(delta)` (already
firing at ~60Hz), gate it to 10–20Hz with an accumulator:

```gdscript
var _t := 0.0

func _physics_process(delta: float) -> void:
    _t += delta
    if _t < 0.1: return
    _t = 0.0
    client.telemetry.track("player_pos", {
        "x":    global_position.x,
        "y":    global_position.y,
        "room": current_room,
    })
```

## Payload rules

- `x` and `y` must be finite numbers (world-space, any unit: pixels,
  meters, tiles, etc.).
- `room` must be a non-empty string and stable across sessions for the
  same logical area. `"tutorial_01"` always, never `"tutorial_01_v2"`
  after a reload.
- Events missing any field are silently dropped server-side.

## Cadence

10–20Hz is enough for clean maps. Higher rates inflate event counts
without improving fidelity.

## Stable room IDs

Use scene name, level resource path, or any other identifier that's
stable across runs, not a runtime-generated value.
