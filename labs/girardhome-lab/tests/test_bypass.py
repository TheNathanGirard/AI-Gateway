import os

import pytest

from gateway import Client, assert_completion, assert_message, expect_status, json_object


pytestmark = [pytest.mark.live, pytest.mark.bypass]


@pytest.mark.parametrize("family,operation", [("openai", "chat/completions"), ("claude", "messages")])
def test_direct_foundry_access_denied(settings, checked_request, family, operation):
    if settings.auth_type != "EntraID":
        pytest.skip("Same-user bypass control requires Entra mode")
    if os.getenv("APIM_BYPASS_IDENTITY_VERIFIED") != "1":
        pytest.fail(
            "Confirm a dedicated approved user has no Foundry role or keys with "
            "APIM_BYPASS_IDENTITY_VERIFIED=1", pytrace=False,
        )
    token = os.getenv("APIM_BYPASS_TOKEN")
    origin = os.getenv("APIM_FOUNDRY_ORIGIN")
    if not token or not origin:
        pytest.fail("Supply APIM_BYPASS_TOKEN and APIM_FOUNDRY_ORIGIN", pytrace=False)
    models = settings.openai_models if family == "openai" else settings.claude_models
    if not models:
        pytest.skip("No deployment configured for this family")
    headers = {"Authorization": f"Bearer {token}"}
    if family == "claude":
        headers["anthropic-version"] = "2023-06-01"
    payload = settings.payload(family, models[0])
    # A successful gateway control is essential: invalid/expired credentials
    # must never count as proof of backend access restriction.
    gateway = Client(settings.gateway_url, headers)
    try:
        control = checked_request(
            gateway, "POST", settings.route(family, operation), json=payload
        )
        (assert_completion if family == "openai" else assert_message)(control)
    finally:
        gateway.close()
    try:
        direct = Client(origin, headers)
    except ValueError:
        pytest.fail("APIM_FOUNDRY_ORIGIN must be an HTTPS origin", pytrace=False)
    try:
        path = f"/openai/v1/{operation}" if family == "openai" else "/anthropic/v1/messages"
        response = checked_request(direct, "POST", path, json=payload)
        expect_status(response, (401, 403))
        body = json_object(response)
        error = body.get("error", {})
        assert isinstance(error, dict), "Direct denial did not contain a recognizable authorization error"
        code = str(error.get("code", error.get("type", ""))).lower()
        assert code in {
            "401", "403", "unauthorized", "forbidden", "permissiondenied",
            "authenticationerror", "authorizationfailed", "accessdenied",
            "authentication_error", "permission_error", "invalid_api_key",
        }, "Unexpected direct error; bypass result is inconclusive"
    finally:
        direct.close()
