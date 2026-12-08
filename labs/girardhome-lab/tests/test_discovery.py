import re

import pytest

from gateway import expect_status, json_object


pytestmark = pytest.mark.live


def test_protected_resource_metadata(settings, public_client, checked_request):
    if settings.auth_type != "EntraID":
        pytest.skip("Metadata is deployed only in Entra mode")
    path = "/.well-known/oauth-protected-resource"
    challenge = checked_request(
        public_client, "POST", settings.route("openai", "chat/completions"),
        json=settings.payload("openai", "nonexistent-auth-test-model"),
    )
    expect_status(challenge, 401)
    hint = re.search(r'resource_metadata="([^"]+)"', challenge.headers.get("WWW-Authenticate", ""))
    assert hint and hint.group(1) == settings.gateway_url + path, "Incorrect metadata URL"
    # Do not follow arbitrary URLs advertised by an untrusted response.
    response = checked_request(public_client, "GET", path)
    expect_status(response, 200)
    assert "application/json" in response.headers.get("Content-Type", ""), "Expected JSON content type"
    metadata = json_object(response)
    assert metadata.get("resource") == "https://cognitiveservices.azure.com", "Incorrect resource audience"
    assert metadata.get("authorization_servers") == [
        f"https://login.microsoftonline.com/{settings.tenant_id}/v2.0"
    ], "Incorrect authorization server"
    assert "header" in metadata.get("bearer_methods_supported", []), "Missing bearer header support"
    assert "https://cognitiveservices.azure.com/.default" in metadata.get("scopes_supported", []), "Missing scope"
