extends "res://tests/support/test_suite.gd"

const PlayloopWebhooksScript = preload("res://addons/playloop/webhooks/playloop_webhooks.gd")
const PlayloopErrorScript = preload("res://addons/playloop/playloop_error.gd")

const SECRET := "whsec_super_secret"


static func _sign(body: String, secret: String) -> String:
    var ctx := HMACContext.new()
    ctx.start(HashingContext.HASH_SHA256, secret.to_utf8_buffer())
    ctx.update(body.to_utf8_buffer())
    var bytes := ctx.finish()
    return bytes.hex_encode()


func test_accepts_correctly_signed_session_analyzed() -> void:
    var body := JSON.stringify({
        "event": "session.analyzed",
        "session_id": "ses_8f3a2c",
        "duration": "00:42:13",
        "insights": [{ "type": "stuck-point", "severity": "high", "confidence": 0.87 }],
    })
    var signature := _sign(body, SECRET)
    var event = PlayloopWebhooks.verify(body, signature, SECRET)
    assert_false(event is PlayloopError, "verify should succeed on a correctly signed body")
    assert_str_eq(event["event"], "session.analyzed")
    assert_str_eq(event["session_id"], "ses_8f3a2c")


func test_accepts_correctly_signed_session_failed() -> void:
    var body := JSON.stringify({
        "event": "session.failed",
        "session_id": "ses_1",
        "error": "transcription timed out",
    })
    var signature := _sign(body, SECRET)
    var event = PlayloopWebhooks.verify(body, signature, SECRET)
    assert_false(event is PlayloopError)
    assert_str_eq(event["event"], "session.failed")
    assert_str_eq(event["error"], "transcription timed out")


func test_rejects_missing_signature() -> void:
    var result = PlayloopWebhooks.verify("{}", "", SECRET)
    assert_is_error(result)
    assert_error_status(result, 401)


func test_rejects_wrong_signature() -> void:
    var body := JSON.stringify({ "event": "session.analyzed", "session_id": "a" })
    var wrong := _sign(body, "a-different-secret")
    var result = PlayloopWebhooks.verify(body, wrong, SECRET)
    assert_is_error(result)
    assert_error_status(result, 401)


func test_rejects_length_mismatch() -> void:
    var result = PlayloopWebhooks.verify("{}", "ab", SECRET)
    assert_is_error(result)
    assert_error_status(result, 401)


func test_rejects_non_json_body_after_signature_passes() -> void:
    const body := "not-json-at-all"
    var signature := _sign(body, SECRET)
    var result = PlayloopWebhooks.verify(body, signature, SECRET)
    assert_is_error(result)
    assert_error_status(result, 400)


func test_rejects_empty_secret() -> void:
    var result = PlayloopWebhooks.verify("{}", "abc", "")
    assert_is_error(result)


# Sanity-check the local sign helper matches the SDK's _hmac_sha256_hex output:
# proves the test fixture and the production code agree on byte order/encoding.
func test_local_sign_matches_sdk_hmac() -> void:
    var body := JSON.stringify({ "event": "session.analyzed", "session_id": "ses_x" })
    var sig_local := _sign(body, SECRET)
    var sig_from_sdk := PlayloopWebhooks._hmac_sha256_hex(SECRET, body)
    assert_str_eq(sig_local, sig_from_sdk)
