import os

import pytest

from gateway import assert_completion, expect_status, json_object, positive_int


pytestmark = [pytest.mark.live, pytest.mark.governance]


def test_isolated_apim_token_limit(settings, client, checked_request):
    if os.getenv("APIM_TEST_ISOLATED") != "1":
        pytest.fail("Rate-limit test requires APIM_TEST_ISOLATED=1; never run on a shared gateway", pytrace=False)
    if not settings.openai_models:
        pytest.fail("Rate-limit test requires APIM_OPENAI_MODELS", pytrace=False)
    try:
        count = positive_int(os.getenv("APIM_RATE_LIMIT_REQUESTS", "3"), "Request count", 10)
    except ValueError:
        pytest.fail("APIM_RATE_LIMIT_REQUESTS must be between 1 and 10", pytrace=False)
    model = settings.openai_models[0]
    succeeded = False
    for _ in range(count):
        response = checked_request(
            client, "POST", settings.route("openai", "chat/completions"),
            json=settings.payload("openai", model),
        )
        if response.status_code == 429:
            assert succeeded, "Initial call throttled; result inconclusive (wait for a fresh limit window)"
            body = json_object(response)
            message = body.get("message", "")
            # APIM LLM policy emits a top-level statusCode/message. Foundry
            # typically emits an error object; never treat every 429 as success.
            assert body.get("statusCode") == 429 and "token" in str(message).lower(), (
                "429 was not recognizable as APIM token-limit rejection; inspect gateway tracing"
            )
            assert response.headers.get("Retry-After"), "Missing retry guidance"
            return
        expect_status(response, 200)
        assert_completion(response)
        succeeded = True
    pytest.fail(
        "No APIM token-limit rejection within the bounded request budget. "
        "Use a deliberately low isolated policy limit; do not increase traffic blindly.",
        pytrace=False,
    )
