import pytest

from gateway import assert_message, event_object, expect_status, sse_events


pytestmark = pytest.mark.live


def test_message(settings, client, checked_request, claude_model):
    assert claude_model in settings.claude_models
    response = checked_request(
        client, "POST", settings.route("claude", "messages"),
        headers={**client.headers, "anthropic-version": "2023-06-01"},
        json=settings.payload("claude", claude_model),
    )
    assert_message(response)


def test_bearer_subscription_key(settings, client, checked_request, claude_model):
    if settings.auth_type != "ApiKey":
        pytest.skip("Bearer subscription keys apply to ApiKey mode only")
    assert claude_model in settings.claude_models
    response = checked_request(
        client, "POST", settings.route("claude", "messages"),
        headers={"Authorization": f"Bearer {settings.api_key}", "anthropic-version": "2023-06-01"},
        json=settings.payload("claude", claude_model),
    )
    assert_message(response)


@pytest.mark.streaming
def test_message_stream(settings, client, checked_request, claude_model):
    assert claude_model in settings.claude_models
    with checked_request(
        client, "POST", settings.route("claude", "messages"),
        headers={**client.headers, "anthropic-version": "2023-06-01"},
        json=settings.payload("claude", claude_model, stream=True), stream=True,
    ) as response:
        expect_status(response, 200)
        assert "text/event-stream" in response.headers.get("Content-Type", ""), "Expected SSE"
        started, text_seen, stopped = False, False, False
        for event, data in sse_events(response.iter_lines()):
            body = event_object(data)
            assert event != "error" and body.get("type") != "error", "Anthropic stream returned an error"
            started |= event == "message_start" and body.get("type") == "message_start"
            if event == "content_block_delta":
                delta = body.get("delta", {})
                text_seen |= delta.get("type") == "text_delta" and bool(delta.get("text"))
            if event == "message_stop":
                stopped = body.get("type") == "message_stop"
                break
        assert started and text_seen and stopped, "Incomplete Anthropic stream"
