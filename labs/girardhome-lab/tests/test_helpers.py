"""Offline checks. These never acquire Azure credentials or send HTTP requests."""

from types import SimpleNamespace
from unittest.mock import Mock

import pytest
import requests

from conftest import OPTIONS, pytest_collection_modifyitems
from gateway import (
    Client, Settings, assert_completion, assert_message, assert_usage, auth_headers,
    diagnostic, event_object, expect_status, find_api, https_base, json_object,
    list_management, model_list, positive_int, sse_events,
)


def response(status=200, body=None, headers=None):
    result = Mock()
    result.status_code = status
    result.headers = headers or {}
    result.json.return_value = body if body is not None else {}
    return result


def environment(**overrides):
    return {
        "APIM_GATEWAY_URL": "https://gateway.example",
        "APIM_AUTH_TYPE": "EntraID",
        "APIM_TENANT_ID": "11111111-2222-3333-4444-555555555555",
        "APIM_OPENAI_MODELS": "gpt-test",
        "APIM_CLAUDE_MODELS": "claude-test",
        **overrides,
    }


@pytest.mark.parametrize("url", [
    "", "http://gateway.example", "https://user:secret@gateway.example",
    "https://gateway.example/path", "https://gateway.example?api-key=secret",
    "https://gateway.example#fragment",
])
def test_origin_validation(url):
    with pytest.raises(ValueError):
        https_base(url)


def test_settings_and_payloads():
    settings = Settings.from_env(environment(APIM_API_PATH="/custom/foundry/"))
    assert settings.route("openai", "chat/completions") == "/custom/foundry/openai/v1/chat/completions"
    assert settings.route("claude", "messages") == "/custom/foundry/anthropic/v1/messages"
    openai = settings.payload("openai", "gpt-test", stream=True)
    claude = settings.payload("claude", "claude-test")
    assert openai["stream"] is True and openai["max_completion_tokens"] == 512
    assert "max_tokens" not in openai
    assert claude["max_tokens"] == 64 and "stream" not in claude
    assert "reasoning_effort" not in openai


@pytest.mark.parametrize("overrides", [
    {"APIM_AUTH_TYPE": "automatic"},
    {"APIM_TENANT_ID": ""},
    {"APIM_API_PATH": "../foundry"},
    {"APIM_OPENAI_MODELS": "model'; malicious"},
    {"APIM_OPENAI_MAX_COMPLETION_TOKENS": "999999"},
    {"APIM_SERVICE_ID": "/not-an-apim-id"},
    {"APIM_AUTH_TYPE": "ApiKey"},
])
def test_invalid_settings(overrides):
    with pytest.raises(ValueError):
        Settings.from_env(environment(**overrides))


def test_secrets_are_excluded_from_settings_repr():
    settings = Settings.from_env(environment(APIM_API_KEY="secret-key", APIM_ENTRA_TOKEN="secret-token"))
    assert "secret-key" not in repr(settings)
    assert "secret-token" not in repr(settings)
    assert auth_headers(settings) == {"Authorization": "Bearer secret-token"}


def test_api_key_auth_does_not_acquire_cli_credential(monkeypatch):
    monkeypatch.setattr("gateway.cli_token", Mock(side_effect=AssertionError("No CLI token needed")))
    settings = Settings.from_env(environment(APIM_AUTH_TYPE="ApiKey", APIM_API_KEY="test-key"))
    assert auth_headers(settings) == {"api-key": "test-key"}


def test_entra_auth_uses_explicit_cli_scope(monkeypatch):
    acquire = Mock(return_value="fake-token")
    monkeypatch.setattr("gateway.cli_token", acquire)
    settings = Settings.from_env(environment())
    assert auth_headers(settings) == {"Authorization": "Bearer fake-token"}
    acquire.assert_called_once_with(
        "https://cognitiveservices.azure.com/.default", settings.tenant_id
    )


def test_model_deduplication():
    assert model_list("one, two,one, ,three") == ("one", "two", "three")


@pytest.mark.parametrize("value", ["0", "-1", "11", "no"])
def test_request_budget_is_bounded(value):
    with pytest.raises(ValueError):
        positive_int(value, "budget", 10)


def test_http_client_disables_redirects_and_ambient_auth():
    session = Mock()
    client = Client("https://gateway.example", {"api-key": "test-key"}, session=session)
    client.request("POST", "/foundry/openai/v1/chat/completions", json={"model": "test"})
    assert session.trust_env is False
    call = session.request.call_args
    assert call.args == ("POST", "https://gateway.example/foundry/openai/v1/chat/completions")
    assert call.kwargs["allow_redirects"] is False
    assert call.kwargs["timeout"] == (10, 120)
    assert call.kwargs["headers"] == {"api-key": "test-key"}
    client.request("GET", "/test", headers={})
    assert session.request.call_args.kwargs["headers"] == {}
    client.close()
    session.close.assert_called_once()


@pytest.mark.parametrize("path", [
    "https://other.example/path", "//other.example/path", "/test?api-key=secret", "/test#fragment",
])
def test_http_client_rejects_unsafe_paths(path):
    session = Mock()
    client = Client("https://gateway.example", session=session)
    with pytest.raises(ValueError):
        client.request("GET", path)
    session.request.assert_not_called()


def test_diagnostics_do_not_include_bodies_or_arbitrary_headers():
    result = response(401, {"error": "secret"}, {
        "apim-request-id": "test-id-123",
        "Retry-After": "60",
        "Authorization": "Bearer secret",
        "x-request-id": "https://host/path?secret",
    })
    summary = diagnostic(result)
    assert "HTTP 401" in summary and "Retry-After=60" in summary
    assert "test-id-123" in summary and "secret" not in summary
    with pytest.raises(AssertionError) as failure:
        expect_status(result, 200)
    assert "secret" not in str(failure.value)


def test_json_failure_is_redacted():
    result = response()
    result.json.side_effect = ValueError("sensitive body")
    with pytest.raises(AssertionError) as failure:
        json_object(result)
    assert "sensitive" not in str(failure.value)


def test_completion_contract():
    assert_completion(response(body={
        "choices": [{"message": {"content": "An AI gateway governs AI traffic."}}],
        "usage": {"prompt_tokens": 12, "completion_tokens": 8},
    }))
    with pytest.raises(AssertionError, match="No completion text"):
        assert_completion(response(body={"choices": [{"message": {"content": None}}]}))


def test_anthropic_contract():
    assert_message(response(body={
        "type": "message",
        "content": [{"type": "text", "text": "A gateway governs AI traffic."}],
        "usage": {"input_tokens": 12, "output_tokens": 8},
    }))
    with pytest.raises(AssertionError, match="Missing Anthropic text"):
        assert_message(response(body={"type": "message", "content": []}))


@pytest.mark.parametrize("usage", [None, {}, {"input_tokens": True, "output_tokens": 2}])
def test_usage_validation(usage):
    with pytest.raises(AssertionError):
        assert_usage(usage, "input_tokens", "output_tokens")


def test_sse_multiline_comments_and_eof():
    lines = [
        b": heartbeat", b"event: content_block_delta",
        b'data: {"type":', b'data: "content_block_delta"}', b"",
        b"event: message_stop", b'data: {"type":"message_stop"}',
    ]
    events = list(sse_events(lines))
    assert events[0][0] == "content_block_delta"
    assert event_object(events[0][1]) == {"type": "content_block_delta"}
    assert events[-1][0] == "message_stop"


def test_sse_size_limit():
    with pytest.raises(AssertionError, match="size limit"):
        list(sse_events([b"data: large"], max_bytes=5))


def test_sse_event_limit():
    with pytest.raises(AssertionError, match="event limit"):
        list(sse_events([b"data: 1", b"", b"data: 2"], max_events=1))


def test_sse_invalid_json_is_redacted():
    with pytest.raises(AssertionError) as failure:
        event_object("sensitive data is not JSON")
    assert "sensitive" not in str(failure.value)


def test_arm_pagination():
    session = Mock()
    session.get.side_effect = [
        response(body={"value": [{"name": "first"}], "nextLink": (
            "https://management.azure.com/subscriptions/test/apis?next=page2"
        )}),
        response(body={"value": [{"name": "second"}]}),
    ]
    client = Client("https://management.azure.com", {"Authorization": "Bearer fake"}, session)
    assert list_management(client, "/subscriptions/test/apis") == [
        {"name": "first"}, {"name": "second"},
    ]
    assert session.get.call_args.kwargs["allow_redirects"] is False


def test_arm_rejects_cross_origin_nextlink():
    session = Mock()
    session.get.return_value = response(body={
        "value": [], "nextLink": "https://other.example/subscriptions/test",
    })
    client = Client("https://management.azure.com", session=session)
    with pytest.raises(AssertionError, match="origin"):
        list_management(client, "/subscriptions/test/apis")
    assert session.get.call_count == 1


def test_find_api():
    api = {"properties": {"path": "/foundry/anthropic"}}
    assert find_api([api], "foundry/anthropic") == api
    with pytest.raises(AssertionError):
        find_api([api, api], "foundry/anthropic")


@pytest.mark.parametrize("option", OPTIONS)
def test_live_categories_require_explicit_flags(option):
    item = Mock()
    item.get_closest_marker.side_effect = lambda name: name == option
    config = SimpleNamespace(getoption=lambda name: False)
    pytest_collection_modifyitems(config, [item])
    assert item.add_marker.call_count == 1
    assert item.add_marker.call_args.args[0].kwargs["reason"] == f"Requires --{option}"


def test_offline_network_guard():
    with pytest.raises(AssertionError, match="Offline tests"):
        requests.get("https://must-not-be-contacted.example")
