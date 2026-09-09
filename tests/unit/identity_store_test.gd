extends "res://tests/support/test_suite.gd"

# Godot SDK identity persistence + payload assertions.
#
# PlayloopIdentityStore writes to user://playloop_identity.cfg via
# ConfigFile. Each test resets state via _reset_for_tests() so they
# don't leak.

const PlayloopIdentityStoreScript = preload("res://addons/playloop/identity_store.gd")


func before_each() -> void:
	PlayloopIdentityStoreScript._reset_for_tests()


func after_each() -> void:
	PlayloopIdentityStoreScript._reset_for_tests()


func test_linked_id_defaults_to_empty_string() -> void:
	assert_eq(PlayloopIdentityStoreScript.get_linked_id(), "", "default linked id is empty string")


func test_linked_id_round_trips() -> void:
	PlayloopIdentityStoreScript.set_linked_id("player@example.com")
	assert_eq(PlayloopIdentityStoreScript.get_linked_id(), "player@example.com", "round-trips a value")


func test_linked_id_trims_whitespace() -> void:
	PlayloopIdentityStoreScript.set_linked_id("  alice@example.com  ")
	assert_eq(PlayloopIdentityStoreScript.get_linked_id(), "alice@example.com", "trims whitespace")


func test_linked_id_clears_on_null() -> void:
	PlayloopIdentityStoreScript.set_linked_id("bob@example.com")
	PlayloopIdentityStoreScript.set_linked_id(null)
	assert_eq(PlayloopIdentityStoreScript.get_linked_id(), "", "null clears the value")


func test_linked_id_clears_on_empty_or_whitespace() -> void:
	PlayloopIdentityStoreScript.set_linked_id("carol@example.com")
	PlayloopIdentityStoreScript.set_linked_id("")
	assert_eq(PlayloopIdentityStoreScript.get_linked_id(), "", "empty string clears")

	PlayloopIdentityStoreScript.set_linked_id("dave@example.com")
	PlayloopIdentityStoreScript.set_linked_id("   ")
	assert_eq(PlayloopIdentityStoreScript.get_linked_id(), "", "whitespace-only clears")


func test_consent_defaults_to_anonymous() -> void:
	assert_eq(PlayloopIdentityStoreScript.get_consent(), "anonymous", "default consent is anonymous")


func test_consent_persists_every_valid_level() -> void:
	for level in ["anonymous", "studio-wide", "cross-platform", "opt-out"]:
		PlayloopIdentityStoreScript.set_consent(level)
		assert_eq(PlayloopIdentityStoreScript.get_consent(), level, "persists consent: " + level)


func test_consent_unknown_value_reads_as_default() -> void:
	PlayloopIdentityStoreScript.set_consent("something-weird")
	assert_eq(PlayloopIdentityStoreScript.get_consent(), "anonymous", "unknown values normalize to anonymous on read")
