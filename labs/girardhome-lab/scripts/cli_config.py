"""Configuration and credential helpers for the lab's foreground CLI launchers."""

import os
import re
import subprocess
from urllib.parse import urlsplit


class SetupError(Exception):
    """An actionable error that does not disclose credentials."""


def origin(value):
    if not value or any(character.isspace() for character in value):
        raise SetupError("Set a valid HTTPS APIM URL without whitespace.")
    try:
        parts = urlsplit(value)
        parts.port
    except ValueError:
        raise SetupError("APIM URL has an invalid host or port.") from None
    if (
        parts.scheme != "https" or not parts.hostname
        or parts.username or parts.password or parts.query or parts.fragment
        or any(character in parts.netloc for character in "<>{}\\")
    ):
        raise SetupError("APIM URLs must use HTTPS without credentials, query, or fragment.")
    return f"{parts.scheme}://{parts.netloc}", parts.path.rstrip("/")


def model_name(value):
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", value):
        raise SetupError("Use an actual deployment name containing only letters, numbers, _, . or -.")
    return value


def cli_configuration(env=None):
    env = os.environ if env is None else env
    auth_type = env.get("APIM_AUTH_TYPE", "")
    if auth_type not in ("EntraID", "ApiKey"):
        raise SetupError("Set APIM_AUTH_TYPE to the deployed mode: EntraID or ApiKey.")
    base = env.get("APIM_GATEWAY_URL", "")
    configured_openai = env.get("APIM_BASE_URL", "")
    if base:
        gateway, path = origin(base)
        if path:
            raise SetupError("APIM_GATEWAY_URL must be the gateway origin without an API path.")
        prefix = env.get("APIM_API_PATH", "foundry").strip("/")
    elif configured_openai:
        gateway, path = origin(configured_openai)
        if not path.endswith("/openai/v1"):
            raise SetupError("APIM_BASE_URL must end in /<api-prefix>/openai/v1.")
        prefix = path[:-len("/openai/v1")].strip("/")
        supplied_prefix = env.get("APIM_API_PATH")
        if supplied_prefix is not None and supplied_prefix.strip("/") != prefix:
            raise SetupError("APIM_API_PATH conflicts with APIM_BASE_URL.")
    else:
        raise SetupError("Set APIM_GATEWAY_URL or APIM_BASE_URL before launching.")
    if not re.fullmatch(r"[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*", prefix):
        raise SetupError("APIM_API_PATH must be a relative API prefix, for example foundry.")
    openai_base = f"{gateway}/{prefix}/openai/v1"
    claude_base = f"{gateway}/{prefix}/anthropic"
    for variable, expected in (
        ("APIM_BASE_URL", openai_base),
        ("APIM_ANTHROPIC_BASE_URL", claude_base + "/v1"),
        ("APIM_CLAUDE_BASE_URL", claude_base),
    ):
        supplied = env.get(variable)
        if supplied:
            supplied_origin, supplied_path = origin(supplied)
            if supplied_origin + supplied_path != expected:
                raise SetupError(f"{variable} conflicts with the configured APIM gateway or API prefix.")
    return {
        "auth_type": auth_type,
        "gateway": gateway,
        "prefix": prefix,
        "openai_base": openai_base,
        "claude_base": claude_base,
        "claude_model": model_name(env.get("APIM_CLAUDE_MODEL", "claude-sonnet-5-5")),
        "opus_model": model_name(env.get("APIM_CLAUDE_OPUS_MODEL", "claude-opus-5-5")),
        "sonnet_model": model_name(env.get("APIM_CLAUDE_SONNET_MODEL", "claude-sonnet-5-5")),
        "haiku_model": model_name(env.get("APIM_CLAUDE_HAIKU_MODEL", "claude-haiku-5-5")),
    }


def az_value(arguments):
    try:
        completed = subprocess.run(
            ["az", *arguments], capture_output=True, text=True, timeout=45, check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise SetupError("Azure CLI is unavailable or timed out; check PATH and your login.") from None
    if completed.returncode:
        raise SetupError("Azure CLI failed; sign in to the intended tenant and retry.") from None
    return completed.stdout.strip()


def tenant_id(env=None):
    env = os.environ if env is None else env
    tenant = env.get("APIM_TENANT_ID") or az_value(
        ["account", "show", "--query", "tenantId", "--output", "tsv"]
    )
    if not re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", tenant):
        raise SetupError("Set APIM_TENANT_ID to the gateway tenant UUID.")
    return tenant


def credential(env=None):
    env = os.environ if env is None else env
    auth_type = env.get("APIM_AUTH_TYPE")
    if auth_type == "ApiKey":
        value = env.get("APIM_API_KEY", "")
        if not value:
            raise SetupError("ApiKey mode requires APIM_API_KEY from your APIM subscription.")
    elif auth_type == "EntraID":
        value = az_value([
            "account", "get-access-token",
            "--tenant", tenant_id(env),
            "--resource", "https://cognitiveservices.azure.com",
            "--query", "accessToken", "--output", "tsv",
        ])
    else:
        raise SetupError("Set APIM_AUTH_TYPE to EntraID or ApiKey.")
    if not re.fullmatch(r"[A-Za-z0-9._~+/-]+=*", value):
        raise SetupError("Credential is empty or contains unexpected characters; details redacted.")
    return value
