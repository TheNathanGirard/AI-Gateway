import pytest

from gateway import find_api, list_management


pytestmark = [pytest.mark.live, pytest.mark.inventory]


@pytest.fixture(scope="session")
def api_inventory(settings, management_client):
    return list_management(management_client, settings.service_id + "/apis")


@pytest.mark.parametrize("surface", ["openai/v1", "anthropic"])
def test_inference_api_configuration(settings, api_inventory, surface):
    api = find_api(api_inventory, f"{settings.api_path}/{surface}")
    properties = api["properties"]
    assert properties.get("subscriptionRequired") == (settings.auth_type == "ApiKey"), "Auth mode mismatch"
    assert properties.get("subscriptionKeyParameterNames", {}).get("header") == "api-key", "Wrong key header"
    # Some ARM API versions omit the preview bearer extension. Exercise it
    # behaviorally in the model tests rather than assuming it is returned here.


@pytest.mark.parametrize("surface,operation", [
    ("openai/v1", "/chat/completions"),
    ("openai/v1", "/responses"),
    ("anthropic", "/v1/messages"),
])
def test_operations(settings, api_inventory, management_client, surface, operation):
    api = find_api(api_inventory, f"{settings.api_path}/{surface}")
    operations = list_management(management_client, api["id"] + "/operations")
    assert any(
        item.get("properties", {}).get("method") == "POST"
        and item["properties"].get("urlTemplate") in (operation, "/*", "*")
        for item in operations
    ), "POST operation is not exposed by APIM"
