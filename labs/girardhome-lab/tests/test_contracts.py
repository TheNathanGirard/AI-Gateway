"""Exercise live-test logic against synthetic responses, without network access."""

import json
from unittest.mock import Mock

import pytest
import requests

import test_anthropic as anthropic_tests
import test_bypass as bypass_tests
import test_discovery as discovery_tests
import test_governance as governance_tests
import test_openai as openai_tests
from gateway import Settings


def settings():
    return Settings(
        gateway_url="https://gateway.example", auth_type="EntraID",
        tenant_id="11111111-2222-3333-4444-555555555555",
        openai_models=("gpt-test",), claude_models=("claude-test",),
        responses_models=("gpt-test",),
    )


def response(body, status=200, headers=None, lines=None):
    result = requests.Response()
    result.status_code = status
    result.headers.update(headers or {})
    result._content = json.dumps(body).encode()
    result._content_consumed = True
    if lines is not None:
        result.iter_lines = lambda: iter(lines)
    return result


def completion():
    return response({
        "choices": [{"message": {"content": "Synthetic completion."}}],
        "usage": {"prompt_tokens": 10, "completion_tokens": 5},
    })


def test_responses_contract():
    request = Mock(return_value=response({
        "status": "completed",
        "output": [{"type": "message", "content": [{"type": "output_text", "text": "Synthetic text."}]}],
        "usage": {"input_tokens": 10, "output_tokens": 5},
    }))
    openai_tests.test_responses(settings(), Mock(), request, "gpt-test")
    assert request.call_args.args[2] == "/foundry/openai/v1/responses"


def test_incomplete_responses_fail():
    with pytest.raises(AssertionError, match="incomplete"):
        openai_tests.test_responses(
            settings(), Mock(), Mock(return_value=response({"status": "incomplete"})), "gpt-test"
        )


def test_openai_stream_completes():
    result = response({}, headers={"Content-Type": "text/event-stream"}, lines=[
        b'data: {"choices":[{"delta":{"content":"Synthetic text."},"finish_reason":null}]}', b"",
        b'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}', b"",
        b"data: [DONE]", b"",
    ])
    openai_tests.test_chat_stream(settings(), Mock(), Mock(return_value=result), "gpt-test")


@pytest.mark.parametrize("lines", [
    [b'data: {"error":{"message":"synthetic error"}}', b""],
    [b'data: {"choices":[{"delta":{"content":"text"},"finish_reason":"stop"}]}', b""],
])
def test_openai_stream_errors_or_missing_done_fail(lines):
    result = response({}, headers={"Content-Type": "text/event-stream"}, lines=lines)
    with pytest.raises(AssertionError):
        openai_tests.test_chat_stream(settings(), Mock(), Mock(return_value=result), "gpt-test")


def test_anthropic_stream_completes():
    result = response({}, headers={"Content-Type": "text/event-stream"}, lines=[
        b"event: message_start", b'data: {"type":"message_start"}', b"",
        b"event: content_block_delta",
        b'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Synthetic text."}}', b"",
        b"event: message_stop", b'data: {"type":"message_stop"}', b"",
    ])
    anthropic_tests.test_message_stream(
        settings(), Mock(headers={}), Mock(return_value=result), "claude-test"
    )


def test_anthropic_stream_error_fails():
    result = response({}, headers={"Content-Type": "text/event-stream"}, lines=[
        b"event: error", b'data: {"type":"error"}', b"",
    ])
    with pytest.raises(AssertionError, match="error"):
        anthropic_tests.test_message_stream(
            settings(), Mock(headers={}), Mock(return_value=result), "claude-test"
        )


def test_discovery_never_follows_foreign_hint():
    request = Mock(return_value=response({}, 401, {
        "WWW-Authenticate": 'Bearer resource_metadata="https://other.example/metadata"',
    }))
    with pytest.raises(AssertionError, match="metadata URL"):
        discovery_tests.test_protected_resource_metadata(settings(), Mock(), request)
    assert request.call_count == 1


def test_discovery_metadata_contract():
    configured = settings()
    request = Mock(side_effect=[
        response({}, 401, {"WWW-Authenticate": (
            'Bearer resource_metadata="https://gateway.example/.well-known/oauth-protected-resource"'
        )}),
        response({
            "resource": "https://cognitiveservices.azure.com",
            "authorization_servers": [
                f"https://login.microsoftonline.com/{configured.tenant_id}/v2.0"
            ],
            "bearer_methods_supported": ["header"],
            "scopes_supported": ["https://cognitiveservices.azure.com/.default"],
        }, headers={"Content-Type": "application/json"}),
    ])
    discovery_tests.test_protected_resource_metadata(configured, Mock(), request)
    assert request.call_args.args[2] == "/.well-known/oauth-protected-resource"


def test_governance_requires_isolated_confirmation(monkeypatch):
    monkeypatch.delenv("APIM_TEST_ISOLATED", raising=False)
    request = Mock()
    with pytest.raises(pytest.fail.Exception, match="ISOLATED"):
        governance_tests.test_isolated_apim_token_limit(settings(), Mock(), request)
    request.assert_not_called()


def test_governance_stops_at_apim_rejection(monkeypatch):
    monkeypatch.setenv("APIM_TEST_ISOLATED", "1")
    monkeypatch.setenv("APIM_RATE_LIMIT_REQUESTS", "3")
    request = Mock(side_effect=[
        completion(),
        response({"statusCode": 429, "message": "Token limit is exceeded"}, 429, {"Retry-After": "60"}),
    ])
    governance_tests.test_isolated_apim_token_limit(settings(), Mock(), request)
    assert request.call_count == 2


def test_governance_does_not_accept_backend_throttling(monkeypatch):
    monkeypatch.setenv("APIM_TEST_ISOLATED", "1")
    monkeypatch.setenv("APIM_RATE_LIMIT_REQUESTS", "3")
    request = Mock(side_effect=[
        completion(), response({"error": {"code": "TooManyRequests"}}, 429),
    ])
    with pytest.raises(AssertionError, match="not recognizable"):
        governance_tests.test_isolated_apim_token_limit(settings(), Mock(), request)
    assert request.call_count == 2


def test_governance_respects_request_cap(monkeypatch):
    monkeypatch.setenv("APIM_TEST_ISOLATED", "1")
    monkeypatch.setenv("APIM_RATE_LIMIT_REQUESTS", "2")
    request = Mock(side_effect=[completion(), completion()])
    with pytest.raises(pytest.fail.Exception, match="bounded"):
        governance_tests.test_isolated_apim_token_limit(settings(), Mock(), request)
    assert request.call_count == 2


def test_bypass_requires_identity_confirmation(monkeypatch):
    monkeypatch.delenv("APIM_BYPASS_IDENTITY_VERIFIED", raising=False)
    request = Mock()
    with pytest.raises(pytest.fail.Exception, match="dedicated"):
        bypass_tests.test_direct_foundry_access_denied(settings(), request, "openai", "chat/completions")
    request.assert_not_called()


def test_bypass_control_and_direct_use_same_token(monkeypatch):
    monkeypatch.setenv("APIM_BYPASS_IDENTITY_VERIFIED", "1")
    monkeypatch.setenv("APIM_BYPASS_TOKEN", "synthetic-token")
    monkeypatch.setenv("APIM_FOUNDRY_ORIGIN", "https://foundry.example")
    factory = Mock(side_effect=[Mock(), Mock()])
    monkeypatch.setattr(bypass_tests, "Client", factory)
    request = Mock(side_effect=[completion(), response({"error": {"code": "PermissionDenied"}}, 403)])
    bypass_tests.test_direct_foundry_access_denied(settings(), request, "openai", "chat/completions")
    assert factory.call_args_list[0].args[1] == factory.call_args_list[1].args[1]
    assert request.call_args_list[0].args[2] == "/foundry/openai/v1/chat/completions"
    assert request.call_args_list[1].args[2] == "/openai/v1/chat/completions"


def test_bypass_failed_control_never_calls_foundry(monkeypatch):
    monkeypatch.setenv("APIM_BYPASS_IDENTITY_VERIFIED", "1")
    monkeypatch.setenv("APIM_BYPASS_TOKEN", "synthetic-token")
    monkeypatch.setenv("APIM_FOUNDRY_ORIGIN", "https://foundry.example")
    factory = Mock(return_value=Mock())
    monkeypatch.setattr(bypass_tests, "Client", factory)
    request = Mock(return_value=response({}, 401))
    with pytest.raises(AssertionError, match="HTTP 401"):
        bypass_tests.test_direct_foundry_access_denied(settings(), request, "openai", "chat/completions")
    assert request.call_count == 1 and factory.call_count == 1
