import os

import pytest

from gateway import cli_token, expect_status


pytestmark = pytest.mark.live


@pytest.mark.parametrize("family,operation", [
    ("openai", "chat/completions"),
    ("claude", "messages"),
])
@pytest.mark.parametrize("credential", ["missing", "invalid"])
def test_rejects_missing_or_invalid_credentials(
    settings, public_client, checked_request, family, operation, credential
):
    headers = {}
    if credential == "invalid":
        headers = (
            {"Authorization": "Bearer invalid-test-token"}
            if settings.auth_type == "EntraID" else {"api-key": "invalid-test-key"}
        )
    if family == "claude":
        headers["anthropic-version"] = "2023-06-01"
    body = settings.payload(family, "nonexistent-auth-test-model")
    response = checked_request(
        public_client, "POST", settings.route(family, operation), headers=headers, json=body
    )
    expect_status(response, 401)
    if settings.auth_type == "EntraID":
        assert "resource_metadata=" in response.headers.get("WWW-Authenticate", ""), "Missing discovery hint"


@pytest.mark.parametrize("family,operation", [("openai", "chat/completions"), ("claude", "messages")])
def test_entra_rejects_nonmember(settings, public_client, checked_request, family, operation):
    if settings.auth_type != "EntraID":
        pytest.skip("Entra mode only")
    token = os.getenv("APIM_NONMEMBER_TOKEN")
    if not token:
        pytest.skip("Supply a valid same-tenant APIM_NONMEMBER_TOKEN")
    response = checked_request(
        public_client, "POST", settings.route(family, operation),
        headers={"Authorization": f"Bearer {token}", "anthropic-version": "2023-06-01"},
        json=settings.payload(family, "nonexistent-auth-test-model"),
    )
    expect_status(response, 403)


@pytest.mark.parametrize("family,operation", [("openai", "chat/completions"), ("claude", "messages")])
def test_entra_rejects_wrong_audience(settings, public_client, checked_request, family, operation):
    if settings.auth_type != "EntraID":
        pytest.skip("Entra mode only")
    token = os.getenv("APIM_WRONG_AUDIENCE_TOKEN")
    if not token:
        try:
            token = cli_token("https://management.azure.com/.default", settings.tenant_id)
        except Exception:
            pytest.fail("Cannot obtain wrong-audience test token", pytrace=False)
    response = checked_request(
        public_client, "POST", settings.route(family, operation),
        headers={"Authorization": f"Bearer {token}", "anthropic-version": "2023-06-01"},
        json=settings.payload(family, "nonexistent-auth-test-model"),
    )
    expect_status(response, 401)


@pytest.mark.parametrize("family,operation", [("openai", "chat/completions"), ("claude", "messages")])
def test_entra_rejects_subscription_key(settings, public_client, checked_request, family, operation):
    if settings.auth_type != "EntraID":
        pytest.skip("Entra mode only")
    if not settings.api_key:
        pytest.skip("Supply APIM_API_KEY to prove a valid subscription key is insufficient")
    response = checked_request(
        public_client, "POST", settings.route(family, operation),
        headers={"api-key": settings.api_key, "anthropic-version": "2023-06-01"},
        json=settings.payload(family, "nonexistent-auth-test-model"),
    )
    expect_status(response, 401)
