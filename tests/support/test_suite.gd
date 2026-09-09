class_name PlayloopTestSuite
extends RefCounted

# Tiny test-suite base class. Tests inherit, declare methods named `test_*`, and
# call `assert_*` helpers. Failures accumulate on `_failures` so a single test
# can record multiple problems instead of aborting on the first one.
#
# The runner (tests/runner.gd) reflects on each instance to discover test
# methods and runs them. `before_each` / `after_each` are honoured if defined.

var _failures: Array[Dictionary] = []
var _current_test: String = ""


func _record(message: String) -> void:
    _failures.append({ "test": _current_test, "message": message })


# ─────────────────────────── assertions ───────────────────────────

func assert_eq(actual: Variant, expected: Variant, message: String = "") -> void:
    if not _values_equal(actual, expected):
        var prefix := message + ": " if message != "" else ""
        _record("%sexpected %s, got %s" % [prefix, _repr(expected), _repr(actual)])


func assert_ne(actual: Variant, unexpected: Variant, message: String = "") -> void:
    if _values_equal(actual, unexpected):
        _record(_prefix(message) + "expected != %s" % _repr(unexpected))


func assert_true(value: Variant, message: String = "") -> void:
    if value != true:
        _record(_prefix(message) + "expected true, got %s" % _repr(value))


func assert_false(value: Variant, message: String = "") -> void:
    if value != false:
        _record(_prefix(message) + "expected false, got %s" % _repr(value))


func assert_null(value: Variant, message: String = "") -> void:
    if value != null:
        _record(_prefix(message) + "expected null, got %s" % _repr(value))


func assert_not_null(value: Variant, message: String = "") -> void:
    if value == null:
        _record(_prefix(message) + "expected non-null")


func assert_contains(haystack: String, needle: String, message: String = "") -> void:
    if not haystack.contains(needle):
        _record(_prefix(message) + "expected %s to contain %s" % [_repr(haystack), _repr(needle)])


func assert_str_eq(actual: String, expected: String, message: String = "") -> void:
    if actual != expected:
        _record(_prefix(message) + "expected %s, got %s" % [_repr(expected), _repr(actual)])


func assert_array_eq(actual: Array, expected: Array, message: String = "") -> void:
    if actual.size() != expected.size():
        _record(_prefix(message) + "array sizes differ: expected %d, got %d" % [expected.size(), actual.size()])
        return
    for i in range(actual.size()):
        if not _values_equal(actual[i], expected[i]):
            _record(_prefix(message) + "element %d: expected %s, got %s" % [i, _repr(expected[i]), _repr(actual[i])])
            return


func assert_is_error(value: Variant, message: String = "") -> void:
    if not (value is PlayloopError):
        _record(_prefix(message) + "expected PlayloopError, got %s" % _repr(value))


func assert_error_status(error: Variant, expected_status: int, message: String = "") -> void:
    if not (error is PlayloopError):
        _record(_prefix(message) + "expected PlayloopError, got %s" % _repr(error))
        return
    if error.status != expected_status:
        _record(_prefix(message) + "expected status %d, got %d (%s)" % [expected_status, error.status, error.message])


# ─────────────────────────── helpers ───────────────────────────

func _prefix(message: String) -> String:
    return message + ": " if message != "" else ""


func _repr(value: Variant) -> String:
    if value == null: return "null"
    if value is String: return '"%s"' % value
    return str(value)


static func _values_equal(a: Variant, b: Variant) -> bool:
    # Dictionaries / Arrays need deep-compare for the tests we run here.
    if a == null and b == null: return true
    if a == null or b == null: return false
    # Treat int and float as equal when the numeric value matches. Godot's
    # JSON parser returns whole-number JSON values as floats, so tests using
    # `assert_eq(api_result, 1)` would otherwise spuriously fail.
    if (a is int or a is float) and (b is int or b is float):
        return float(a) == float(b)
    if typeof(a) != typeof(b): return false
    if a is Dictionary and b is Dictionary:
        if a.size() != b.size(): return false
        for k in a:
            if not b.has(k): return false
            if not _values_equal(a[k], b[k]): return false
        return true
    if a is Array and b is Array:
        if a.size() != b.size(): return false
        for i in range(a.size()):
            if not _values_equal(a[i], b[i]): return false
        return true
    return a == b
