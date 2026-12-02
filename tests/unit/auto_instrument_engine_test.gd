extends "res://tests/support/test_suite.gd"

# Pure-logic tests for the auto-instrument kernel: FPS rolling-median +
# cooldown, the idle state machine, and the memory cooldown. No SceneTree /
# Input / Engine glue: just numbers in, decisions out. Mirrors the Unity
# AutoInstrumentEngineTests.

const EngineScript = preload("res://addons/playloop/telemetry/auto_instrument_engine.gd")
const FPS_FLOOR_MINUS_ONE := 29  # FPS_MIN_SAMPLES - 1


# ─────────────────────────── fps_drop ───────────────────────────

func test_fps_no_fire_before_enough_samples() -> void:
    var e = EngineScript.new(30.0, 30.0)
    # 10 slow frames (~5 fps): below the 30-sample floor, so no fire yet.
    var fired := false
    for i in range(10):
        var d: Dictionary = e.record_frame(0.2, i * 0.2)
        if d.get("fire", false):
            fired = true
    assert_false(fired, "fps_drop must not fire before the sample floor")


func test_fps_fires_on_sustained_low_framerate() -> void:
    var e = EngineScript.new(30.0, 30.0)
    # 40 frames at 0.1s each = ~10 fps, well under the 30 fps threshold.
    var fire_decision: Dictionary = {}
    var t := 0.0
    for i in range(40):
        var d: Dictionary = e.record_frame(0.1, t)
        if d.get("fire", false) and fire_decision.is_empty():
            fire_decision = d
        t += 0.1
    assert_true(not fire_decision.is_empty(), "fps_drop must fire on sustained low fps")
    assert_true(fire_decision["medianFps"] < 30.0, "median fps must be below threshold")
    assert_eq(fire_decision["windowSec"], 3.0, "windowSec must equal the 3s window")
    assert_true(fire_decision.has("lowFps"), "payload must carry lowFps")


func test_fps_no_fire_when_above_threshold() -> void:
    var e = EngineScript.new(30.0, 30.0)
    # 60 frames at ~120 fps: comfortably above threshold.
    var fired := false
    var t := 0.0
    for i in range(60):
        var d: Dictionary = e.record_frame(1.0 / 120.0, t)
        if d.get("fire", false):
            fired = true
        t += 1.0 / 120.0
    assert_false(fired, "fps_drop must not fire above the threshold")


func test_fps_cooldown_throttles_repeat_fires() -> void:
    var e = EngineScript.new(30.0, 30.0)
    var fire_count := 0
    var t := 0.0
    # 200 slow frames spanning ~20s; the 5s cooldown should cap fires well
    # below the number of qualifying ticks.
    for i in range(200):
        var d: Dictionary = e.record_frame(0.1, t)
        if d.get("fire", false):
            fire_count += 1
        t += 0.1
    assert_true(fire_count >= 1, "must fire at least once")
    assert_true(fire_count <= 5, "cooldown must throttle repeat fires (got %d)" % fire_count)


func test_fps_ignores_bad_deltas() -> void:
    var e = EngineScript.new(30.0, 30.0)
    assert_false(e.record_frame(0.0, 1.0).get("fire", false), "zero delta ignored")
    assert_false(e.record_frame(-0.5, 1.0).get("fire", false), "negative delta ignored")
    assert_false(e.record_frame(NAN, 1.0).get("fire", false), "NaN delta ignored")
    assert_false(e.record_frame(INF, 1.0).get("fire", false), "inf delta ignored")


func test_fps_never_fires_while_unfocused() -> void:
    # A background-throttled window (the real case: a game capped to 15 fps
    # while unfocused) must not produce fps_drop at all.
    var e = EngineScript.new(30.0, 30.0)
    e.set_focused(false)
    var t := 0.0
    for i in range(600):
        var d: Dictionary = e.record_frame(1.0 / 15.0, t)
        assert_false(d.get("fire", false), "fps_drop must not fire while unfocused")
        t += 1.0 / 15.0
    assert_false(e.is_focused(), "engine must report unfocused")


func test_fps_refocus_needs_fresh_samples() -> void:
    # Slow frames recorded before focus loss must not count after refocus:
    # the window is cleared, so the sample floor applies again.
    var e = EngineScript.new(30.0, 30.0)
    var t := 0.0
    for i in range(25):
        e.record_frame(0.1, t)
        t += 0.1
    e.set_focused(false)
    e.set_focused(true)
    var fired_early := false
    for i in range(FPS_FLOOR_MINUS_ONE):
        if e.record_frame(0.1, t).get("fire", false):
            fired_early = true
        t += 0.1
    assert_false(fired_early, "refocus must restart the sample floor")
    assert_true(e.record_frame(0.1, t).get("fire", false), "a real drop after refocus still fires")


func test_fps_focus_loss_mid_drop_stops_fires() -> void:
    var e = EngineScript.new(30.0, 30.0)
    var t := 0.0
    var fired_focused := 0
    for i in range(100):
        if e.record_frame(0.1, t).get("fire", false):
            fired_focused += 1
        t += 0.1
    assert_true(fired_focused >= 1, "focused slow patch fires")
    e.set_focused(false)
    for i in range(300):
        assert_false(e.record_frame(0.1, t).get("fire", false), "no fires after focus loss")
        t += 0.1


# ─────────────────────────── idle ───────────────────────────

func test_idle_start_after_threshold() -> void:
    var e = EngineScript.new(30.0, 30.0)
    e.reset_idle(0.0)
    # No input for 29s. Not yet idle.
    assert_eq(e.tick(false, 29.0).get("outcome"), "none")
    assert_false(e.is_idle())
    # 30s elapsed: idle_start fires with the threshold in the payload.
    var d: Dictionary = e.tick(false, 30.0)
    assert_eq(d.get("outcome"), "start")
    assert_eq(d.get("idleAfterSec"), 30.0)
    assert_true(e.is_idle())


func test_idle_end_on_input_resume() -> void:
    var e = EngineScript.new(30.0, 30.0)
    e.reset_idle(0.0)
    e.tick(false, 30.0)  # enters idle
    assert_true(e.is_idle())
    # Input returns at 45s: idle_end carries the 15s duration.
    var d: Dictionary = e.tick(true, 45.0)
    assert_eq(d.get("outcome"), "end")
    assert_eq(d.get("idleDurationSec"), 15.0)
    assert_false(e.is_idle())


func test_idle_no_double_start() -> void:
    var e = EngineScript.new(30.0, 30.0)
    e.reset_idle(0.0)
    e.tick(false, 30.0)  # start
    # Still idle, more no-input ticks must NOT re-fire start.
    assert_eq(e.tick(false, 40.0).get("outcome"), "none")
    assert_eq(e.tick(false, 100.0).get("outcome"), "none")


func test_idle_input_resets_clock() -> void:
    var e = EngineScript.new(30.0, 30.0)
    e.reset_idle(0.0)
    # Input at 20s resets the clock; 25s later (total 45s) still not idle.
    assert_eq(e.tick(true, 20.0).get("outcome"), "none")
    assert_eq(e.tick(false, 45.0).get("outcome"), "none", "clock reset by input at 20s")
    # 30s after the last input (t=50) idle fires.
    assert_eq(e.tick(false, 50.0).get("outcome"), "start")


func test_idle_threshold_default_when_nonpositive() -> void:
    var e = EngineScript.new(0.0, 0.0)
    assert_eq(e.idle_threshold_sec, 30.0, "non-positive idle threshold falls back to 30s")
    assert_eq(e.fps_drop_threshold, 30.0, "non-positive fps threshold falls back to 30")


# ─────────────────────────── memory cooldown ───────────────────────────

func test_memory_cooldown() -> void:
    var e = EngineScript.new(30.0, 30.0)
    assert_true(e.try_record_memory_event(0.0), "first memory event allowed")
    assert_false(e.try_record_memory_event(10.0), "within 30s cooldown: suppressed")
    assert_false(e.try_record_memory_event(29.0), "still inside cooldown")
    assert_true(e.try_record_memory_event(31.0), "past cooldown: allowed again")
