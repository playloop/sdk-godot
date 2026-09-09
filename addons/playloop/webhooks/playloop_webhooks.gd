class_name PlayloopWebhooks
extends RefCounted

# Static-style webhook verifier. Synchronous: pure HMAC + JSON parse, no I/O.
# Mirrors the TS/Python/C# implementations. Returns the parsed event dict on
# success, or a PlayloopError instance on failure (GDScript doesn't have user
# exceptions).
#
# Plan note: webhook delivery (configuring URL + secret on the dashboard and
# receiving outbound events) is free on every account/tier. This verifier
# ships in every install and is plan-agnostic, but it has nothing to validate
# until you configure a webhook URL + secret on the dashboard.

const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")


# Returns the parsed webhook dict, or a PlayloopError. Check with `is PlayloopError`.
static func verify(body: String, signature: String, secret: String) -> Variant:
    if signature == "":
        return PlayloopErrorScript.new("Missing X-Playloop-Signature header", 401, null)
    if secret == "":
        return PlayloopErrorScript.new("webhooks.verify() requires a secret", 0, null)

    var expected := _hmac_sha256_hex(secret, body)
    if not _constant_time_equal(expected, signature):
        return PlayloopErrorScript.new("Invalid webhook signature", 401, null)

    var parsed = JSON.parse_string(body)
    if parsed == null or not (parsed is Dictionary):
        return PlayloopErrorScript.new("Webhook body is not valid JSON", 400, null)
    return parsed


static func _hmac_sha256_hex(secret: String, message: String) -> String:
    var ctx := HMACContext.new()
    var err := ctx.start(HashingContext.HASH_SHA256, secret.to_utf8_buffer())
    if err != OK:
        push_error("HMACContext.start failed: %d" % err)
        return ""
    ctx.update(message.to_utf8_buffer())
    var bytes: PackedByteArray = ctx.finish()
    return bytes.hex_encode()


# Constant-time compare to defeat timing attacks on signature comparison.
# Returns false fast on length mismatch (length itself isn't secret).
static func _constant_time_equal(a: String, b: String) -> bool:
    if a.length() != b.length():
        return false
    var mismatch: int = 0
    for i in range(a.length()):
        mismatch |= a.unicode_at(i) ^ b.unicode_at(i)
    return mismatch == 0
