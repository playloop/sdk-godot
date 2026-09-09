extends SceneTree

# Tiny test runner. Run via:
#   /Applications/Godot.app/Contents/MacOS/Godot --headless \
#       --path /path/to/playloop-sdk-godot \
#       --script res://tests/runner.gd
#
# Discovers every res://tests/unit/*_test.gd file, instantiates each, calls
# every method named `test_*`, and counts pass/fail. Returns non-zero exit code
# on failure so CI scripts can branch on it.
#
# Test methods may be `func test_x() -> void:` (sync) or async (use `await`).
# Await every call: synchronous methods return immediately, while asynchronous
# methods complete before teardown and the next test.

const _TESTS_DIR := "res://tests/unit/"


# _initialize() is called by the engine once the SceneTree is wired up. Using
# _init() instead would run before Engine.get_main_loop() is set, breaking
# any test that needs to add nodes to the tree.
func _initialize() -> void:
    await process_frame
    var test_files: PackedStringArray = _find_test_files(_TESTS_DIR)
    test_files.sort()
    if test_files.is_empty():
        push_error("No test files discovered")
        quit(1)
        return

    var total: int = 0
    var passed: int = 0
    var all_failures: Array = []
    var start_ticks: int = Time.get_ticks_msec()

    print("─── playloop-sdk-godot test run ────────────────────────────────")
    print("  discovered %d test files in %s" % [test_files.size(), _TESTS_DIR])

    for path in test_files:
        var script: Script = load(path)
        if script == null:
            print("  ✗ failed to load %s" % path)
            all_failures.append({"test": path, "message": "Script failed to load"})
            continue

        var test_methods: Array = _get_test_methods(script)
        if test_methods.is_empty():
            continue
        print("\n  · %s (%d tests)" % [path.get_file(), test_methods.size()])

        for method_name in test_methods:
            total += 1
            var instance: Object = script.new()
            instance._current_test = "%s::%s" % [path.get_file(), method_name]

            if instance.has_method("before_each"):
                await instance.call("before_each")

            await instance.callv(method_name, [])

            if instance.has_method("after_each"):
                await instance.call("after_each")

            var failures: Array = instance._failures
            if failures.is_empty():
                passed += 1
                print("      ✓ %s" % method_name)
            else:
                print("      ✗ %s" % method_name)
                for f in failures:
                    print("          %s" % f["message"])
                    all_failures.append(f)

    var duration: int = Time.get_ticks_msec() - start_ticks
    print("")
    print("────────────────────────────────────────────────────────────────")
    if total == 0:
        all_failures.append({"test": "discovery", "message": "No test methods discovered"})
    if all_failures.is_empty():
        print("  %d / %d passed (%d ms)" % [passed, total, duration])
        quit(0)
    else:
        print("  %d / %d passed, %d failures (%d ms)" % [passed, total, all_failures.size(), duration])
        for f in all_failures:
            print("    ✗ %s: %s" % [f["test"], f["message"]])
        quit(1)


func _find_test_files(dir_path: String) -> PackedStringArray:
    var result: PackedStringArray = PackedStringArray()
    var dir: DirAccess = DirAccess.open(dir_path)
    if dir == null:
        push_error("Could not open test dir %s" % dir_path)
        return result
    dir.list_dir_begin()
    var name: String = dir.get_next()
    while name != "":
        if dir.current_is_dir():
            if name != "." and name != "..":
                result.append_array(_find_test_files(dir_path + name + "/"))
        elif name.ends_with("_test.gd"):
            result.append(dir_path + name)
        name = dir.get_next()
    dir.list_dir_end()
    return result


func _get_test_methods(script: Script) -> Array:
    var out: Array = []
    var instance: Object = script.new()
    for info in instance.get_method_list():
        var n: String = info["name"]
        if n.begins_with("test_"):
            out.append(n)
    out.sort()
    return out
