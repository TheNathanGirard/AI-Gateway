import pytest

from gateway import (
    PROMPT, assert_completion, assert_usage, event_object, expect_status, json_object, sse_events,
)


pytestmark = pytest.mark.live


def test_chat_completion(settings, client, checked_request, openai_model):
    assert openai_model in settings.openai_models
    response = checked_request(
        client, "POST", settings.route("openai", "chat/completions"),
        json=settings.payload("openai", openai_model),
    )
    assert_completion(response)


def test_bearer_subscription_key(settings, client, checked_request, openai_model):
    if settings.auth_type != "ApiKey":
        pytest.skip("Bearer subscription keys apply to ApiKey mode only")
    assert openai_model in settings.openai_models
    response = checked_request(
        client, "POST", settings.route("openai", "chat/completions"),
        headers={"Authorization": f"Bearer {settings.api_key}"},
        json=settings.payload("openai", openai_model),
    )
    assert_completion(response)


def test_responses(settings, client, checked_request, responses_model):
    assert responses_model in settings.responses_models
    response = checked_request(
        client, "POST", settings.route("openai", "responses"),
        json={"model": responses_model, "input": PROMPT, "max_output_tokens": settings.openai_max_tokens},
    )
    expect_status(response, 200)
    body = json_object(response)
    assert body.get("status") == "completed", "Response incomplete; check output budget and model support"
    assert any(
        part.get("type") == "output_text" and isinstance(part.get("text"), str) and part["text"].strip()
        for item in body.get("output", []) if isinstance(item, dict)
        for part in item.get("content", []) if isinstance(part, dict)
    ), "Missing Responses API output text"
    assert_usage(body.get("usage"), "input_tokens", "output_tokens")


@pytest.mark.streaming
def test_chat_stream(settings, client, checked_request, openai_model):
    assert openai_model in settings.openai_models
    with checked_request(
        client, "POST", settings.route("openai", "chat/completions"),
        json=settings.payload("openai", openai_model, stream=True), stream=True,
    ) as response:
        expect_status(response, 200)
        assert "text/event-stream" in response.headers.get("Content-Type", ""), "Expected SSE"
        text_seen, finished, done = False, False, False
        for _, data in sse_events(response.iter_lines()):
            if data == "[DONE]":
                done = True
                break
            body = event_object(data)
            assert "error" not in body, "OpenAI stream returned an error"
            for choice in body.get("choices", []):
                text_seen |= bool(choice.get("delta", {}).get("content"))
                finished |= choice.get("finish_reason") is not None
        assert text_seen and finished and done, "Incomplete OpenAI stream"
