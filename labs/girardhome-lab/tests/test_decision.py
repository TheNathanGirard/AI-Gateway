import json
import os
from pathlib import Path

import pytest

from gateway import expect_status, find_api, json_object, list_management


pytestmark = [pytest.mark.live, pytest.mark.decision]


def test_decision_endpoint(settings, management_client, client, checked_request):
    filename = os.getenv("APIM_DECISION_PAYLOAD_FILE")
    if not filename:
        pytest.fail("Supply APIM_DECISION_PAYLOAD_FILE with a documented synthetic Decision request", pytrace=False)
    try:
        raw = Path(filename).read_bytes()
        if len(raw) > 65536:
            raise ValueError("Payload too large")
        payload = json.loads(raw)
        if not isinstance(payload, dict) or not payload.get("model"):
            raise ValueError("Missing model")
    except (OSError, ValueError):
        pytest.fail("Decision fixture must be a JSON object under 64 KiB with a model field", pytrace=False)
    # Deployment is experimental: inspect the API before sending billable traffic.
    api = find_api(
        list_management(management_client, settings.service_id + "/apis"),
        f"{settings.api_path}/decision",
    )
    operations = list_management(management_client, api["id"] + "/operations")
    assert any(
        item.get("properties", {}).get("method") == "POST"
        and item["properties"].get("urlTemplate") in ("/", "", "/*", "*")
        for item in operations
    ), "Decision root POST operation is absent"
    response = checked_request(client, "POST", f"/{settings.api_path}/decision", json=payload)
    expect_status(response, 200)
    assert json_object(response), "Decision returned an empty object"
