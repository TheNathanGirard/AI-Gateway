"""Small HTTP helpers shared by integration tests and offline unit tests."""

import json
import os
import re
from dataclasses import dataclass, field
from urllib.parse import urlsplit

import requests


PROMPT = "Reply with one short sentence explaining an AI gateway."


def https_base(value):
    parts = urlsplit(value)
    if (
        parts.scheme != "https"
        or not parts.hostname
        or parts.username
        or parts.password
        or parts.query
        or parts.fragment
        or parts.path not in ("", "/")
    ):
        raise ValueError("Endpoint must be an HTTPS origin without credentials or a path")
    return value.rstrip("/")


def model_list(value):
    models = tuple(dict.fromkeys(x.strip() for x in value.split(",") if x.strip()))
    if any(not re.fullmatch(r"[A-Za-z0-9_.-]+", model) for model in models):
        raise ValueError("Model deployment names must contain only letters, numbers, _, . or -")
    return models


def positive_int(value, name, maximum):
    number = int(value)
    if not 1 <= number <= maximum:
        raise ValueError(f"{name} must be between 1 and {maximum}")
    return number


@dataclass(frozen=True)
class Settings:
    gateway_url: str
    auth_type: str
    tenant_id: str = ""
    api_path: str = "foundry"
    openai_models: tuple = ()
    claude_models: tuple = ()
    responses_models: tuple = ()
    openai_max_tokens: int = 512
    claude_max_tokens: int = 64
    service_id: str = ""
    api_key: str = field(default="", repr=False)
    entra_token: str = field(default="", repr=False)

    @classmethod
    def from_env(cls, env=None):
        env = os.environ if env is None else env
        gateway_url = https_base(env.get("APIM_GATEWAY_URL", ""))
        auth_type = env.get("APIM_AUTH_TYPE", "")
        if auth_type not in ("EntraID", "ApiKey"):
            raise ValueError("APIM_AUTH_TYPE must be EntraID or ApiKey")
        tenant_id = env.get("APIM_TENANT_ID", "")
        if auth_type == "EntraID" and not re.fullmatch(
            r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", tenant_id
        ):
            raise ValueError("EntraID tests require APIM_TENANT_ID as a tenant UUID")
        api_path = env.get("APIM_API_PATH", "foundry").strip("/")
        if not re.fullmatch(r"[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*", api_path):
            raise ValueError("APIM_API_PATH must be a relative API path")
        api_key = env.get("APIM_API_KEY", "")
        if auth_type == "ApiKey" and not api_key:
            raise ValueError("ApiKey tests require APIM_API_KEY")
        service_id = env.get("APIM_SERVICE_ID", "").rstrip("/")
        if service_id and not re.fullmatch(
            r"/subscriptions/[0-9a-fA-F-]+/resourceGroups/[^/?#]+"
            r"/providers/Microsoft\.ApiManagement/service/[^/?#]+",
            service_id,
        ):
            raise ValueError("APIM_SERVICE_ID must be an APIM resource ID")
        return cls(
            gateway_url=gateway_url,
            auth_type=auth_type,
            tenant_id=tenant_id,
            api_path=api_path,
            api_key=api_key,
            entra_token=env.get("APIM_ENTRA_TOKEN", ""),
            service_id=service_id,
            openai_models=model_list(env.get("APIM_OPENAI_MODELS", "")),
            claude_models=model_list(env.get("APIM_CLAUDE_MODELS", "")),
            responses_models=model_list(env.get("APIM_RESPONSES_MODELS", "")),
            openai_max_tokens=positive_int(
                env.get("APIM_OPENAI_MAX_COMPLETION_TOKENS", "512"), "OpenAI output limit", 4096
            ),
            claude_max_tokens=positive_int(
                env.get("APIM_CLAUDE_MAX_TOKENS", "64"), "Claude output limit", 1024
            ),
        )

    def route(self, family, operation):
        surface = "openai/v1" if family == "openai" else "anthropic/v1"
        return f"/{self.api_path}/{surface}/{operation}"

    def payload(self, family, model, stream=False):
        body = {"model": model, "messages": [{"role": "user", "content": PROMPT}]}
        if family == "openai":
            body["max_completion_tokens"] = self.openai_max_tokens
        else:
            body["max_tokens"] = self.claude_max_tokens
        if stream:
            body["stream"] = True
        return body


def cli_token(scope, tenant_id=""):
    # Explicitly use the CLI login; do not silently select a managed identity or
    # environment service principal from DefaultAzureCredential.
    from azure.identity import AzureCliCredential

    with AzureCliCredential(tenant_id=tenant_id or None, process_timeout=30) as credential:
        return credential.get_token(scope).token


def auth_headers(settings):
    if settings.auth_type == "ApiKey":
        return {"api-key": settings.api_key}
    token = settings.entra_token or cli_token(
        "https://cognitiveservices.azure.com/.default", settings.tenant_id
    )
    return {"Authorization": f"Bearer {token}"}


class Client:
    def __init__(self, origin, headers=None, session=None):
        self.origin = https_base(origin)
        self.headers = dict(headers or {})
        self.session = session or requests.Session()
        # Avoid ambient netrc credentials and proxy/environment overrides.
        self.session.trust_env = False

    def request(self, method, path, *, headers=None, **kwargs):
        if not path.startswith("/") or path.startswith("//") or "?" in path or "#" in path:
            raise ValueError("Request path must be origin-relative without query or fragment")
        request_headers = self.headers if headers is None else headers
        response = self.session.request(
            method,
            self.origin + path,
            headers=request_headers,
            timeout=(10, 120),
            allow_redirects=False,
            **kwargs,
        )
        return response

    def close(self):
        self.session.close()


def diagnostic(response):
    # Never include request headers, URLs with secrets, or arbitrary error bodies.
    parts = [f"HTTP {response.status_code}"]
    for header in ("apim-request-id", "x-request-id", "x-ms-request-id", "Retry-After"):
        value = response.headers.get(header, "")
        if re.fullmatch(r"[A-Za-z0-9 .,:_-]{1,160}", value):
            parts.append(f"{header}={value}")
    return "; ".join(parts)


def expect_status(response, expected):
    statuses = (expected,) if isinstance(expected, int) else expected
    assert response.status_code in statuses, diagnostic(response)


def json_object(response):
    try:
        body = response.json()
    except ValueError:
        raise AssertionError(f"Expected JSON object; {diagnostic(response)}") from None
    assert isinstance(body, dict), "Expected a JSON object"
    return body


def assert_usage(usage, prompt_key, completion_key):
    assert isinstance(usage, dict), "Missing usage object"
    for key in (prompt_key, completion_key):
        assert type(usage.get(key)) is int and usage[key] >= 0, f"Invalid usage field: {key}"


def assert_completion(response):
    expect_status(response, 200)
    body = json_object(response)
    choices = body.get("choices")
    assert isinstance(choices, list) and choices, "Missing completion choices"
    content = choices[0].get("message", {}).get("content")
    assert isinstance(content, str) and content.strip(), "No completion text; check model output budget"
    assert_usage(body.get("usage"), "prompt_tokens", "completion_tokens")


def assert_message(response):
    expect_status(response, 200)
    body = json_object(response)
    assert body.get("type") == "message", "Expected Anthropic message"
    assert any(
        block.get("type") == "text" and isinstance(block.get("text"), str) and block["text"].strip()
        for block in body.get("content", []) if isinstance(block, dict)
    ), "Missing Anthropic text content"
    assert_usage(body.get("usage"), "input_tokens", "output_tokens")


def sse_events(lines, max_bytes=1024 * 1024, max_events=256):
    """Parse bounded SSE input, including multiline data and EOF without a blank line."""
    event, data, size, count = "message", [], 0, 0
    for line in lines:
        if isinstance(line, bytes):
            line = line.decode("utf-8")
        size += len(line.encode("utf-8")) + 1
        if size > max_bytes:
            raise AssertionError("SSE stream exceeded the test size limit")
        if not line:
            if data:
                count += 1
                if count > max_events:
                    raise AssertionError("SSE stream exceeded the test event limit")
                yield event, "\n".join(data)
            event, data = "message", []
        elif line.startswith("event:"):
            event = line[6:].lstrip(" ")
        elif line.startswith("data:"):
            data.append(line[5:].lstrip(" "))
    if data:
        if count >= max_events:
            raise AssertionError("SSE stream exceeded the test event limit")
        yield event, "\n".join(data)


def event_object(data):
    try:
        body = json.loads(data)
    except ValueError:
        raise AssertionError("Invalid SSE JSON") from None
    assert isinstance(body, dict), "Expected SSE JSON object"
    return body


def list_management(client, path):
    """Read paginated ARM collections without following cross-origin nextLinks."""
    url = f"{client.origin}{path}?api-version=2024-05-01"
    items = []
    seen = set()
    while url:
        if url in seen or len(seen) >= 100:
            raise AssertionError("Unexpected ARM pagination")
        seen.add(url)
        parts = urlsplit(url)
        assert f"{parts.scheme}://{parts.netloc}" == client.origin, "Unsafe ARM nextLink origin"
        assert parts.path.startswith("/subscriptions/"), "Unsafe ARM nextLink path"
        response = client.session.get(
            url, headers=client.headers, timeout=(10, 60), allow_redirects=False
        )
        expect_status(response, 200)
        body = json_object(response)
        assert isinstance(body.get("value"), list), "Missing ARM collection"
        items.extend(body["value"])
        url = body.get("nextLink")
    return items


def find_api(api_inventory, path):
    matches = [
        api for api in api_inventory
        if api.get("properties", {}).get("path", "").strip("/") == path.strip("/")
    ]
    assert len(matches) == 1, "Expected exactly one deployed API at the configured path"
    return matches[0]
