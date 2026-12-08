"""Startup security checks: voice-proxy is the public webhook entry point, so it
must not start without a webhook secret or a user allowlist (unless the
operator explicitly opts in to allowing all users)."""
import sys

import pytest


def _server():
    return sys.modules["server"]


def test_secure_config_has_no_errors():
    assert _server().security_config_errors("s3cret", frozenset({1}), allow_all_users=False) == []


def test_missing_webhook_secret_is_an_error():
    errors = _server().security_config_errors("", frozenset({1}), allow_all_users=False)
    assert any("WEBHOOK_SECRET" in e for e in errors)


def test_missing_allowlist_is_an_error():
    errors = _server().security_config_errors("s3cret", frozenset(), allow_all_users=False)
    assert any("TELEGRAM_ALLOWED_USER_IDS" in e for e in errors)


def test_allow_all_users_opt_out_permits_empty_allowlist():
    assert _server().security_config_errors("s3cret", frozenset(), allow_all_users=True) == []


def test_allow_all_users_does_not_waive_webhook_secret():
    errors = _server().security_config_errors("", frozenset(), allow_all_users=True)
    assert len(errors) == 1 and "WEBHOOK_SECRET" in errors[0]


@pytest.mark.parametrize("raw, expected", [("true", True), ("TRUE", True), ("false", False), ("", False), ("1", False)])
def test_parse_allow_all_users(raw, expected):
    assert _server().parse_bool(raw) is expected
