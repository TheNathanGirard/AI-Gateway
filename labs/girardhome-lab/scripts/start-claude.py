#!/usr/bin/env python3
"""Launch foreground Claude Code through APIM without changing global settings."""

import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile

from cli_config import SetupError, cli_configuration, tenant_id


CONFLICTS = (
    "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN",
    "CLAUDE_CODE_USE_FOUNDRY", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
    "CLAUDE_CODE_USE_MANTLE", "CLAUDE_CODE_USE_ANTHROPIC_AWS",
    "ANTHROPIC_FOUNDRY_API_KEY", "ANTHROPIC_FOUNDRY_AUTH_TOKEN",
    "ANTHROPIC_CUSTOM_HEADERS",
)
UNSUPPORTED = (
    "--settings", "--setting-sources", "--cloud", "--desktop", "--background",
    "--bg", "--environment", "--teleport",
)


def launch_settings(configuration, helper):
    # Only nonsecret values are written into temporary settings. Empty strings
    # override conflicting user/project env entries; the child shell environment
    # also removes those entries. apiKeyHelper supplies the actual credential.
    environment = {name: "" for name in CONFLICTS}
    environment.update({
        "APIM_AUTH_TYPE": configuration["auth_type"],
        "ANTHROPIC_BASE_URL": configuration["claude_base"],
        "ANTHROPIC_DEFAULT_OPUS_MODEL": configuration["opus_model"],
        "ANTHROPIC_DEFAULT_SONNET_MODEL": configuration["sonnet_model"],
        "ANTHROPIC_DEFAULT_HAIKU_MODEL": configuration["haiku_model"],
        "CLAUDE_CODE_API_KEY_HELPER_TTL_MS": "300000",
    })
    if configuration.get("tenant"):
        environment["APIM_TENANT_ID"] = configuration["tenant"]
    return {
        "apiKeyHelper": shlex.join([sys.executable, str(helper)]),
        "env": environment,
    }


def main(arguments=None):
    arguments = list(sys.argv[1:] if arguments is None else arguments)
    if arguments[:1] == ["--"]:
        arguments.pop(0)
    if any(argument.split("=", 1)[0] in UNSUPPORTED for argument in arguments):
        print("This launcher supports foreground CLI sessions only; custom settings/routes are not accepted.", file=sys.stderr)
        return 2
    try:
        configuration = cli_configuration()
        if configuration["auth_type"] == "EntraID":
            configuration["tenant"] = tenant_id()
        elif not os.environ.get("APIM_API_KEY"):
            raise SetupError("ApiKey mode requires APIM_API_KEY from your APIM subscription.")
        executable = shutil.which("claude")
        if not executable:
            raise SetupError("Claude Code is not on PATH; install the CLI first.")
    except (SetupError, ValueError):
        # ValueError from malformed URL parsing must not disclose input values.
        print("CLI configuration is incomplete or invalid. See clients/README.md; check URL, auth mode, tenant and CLI installation.", file=sys.stderr)
        return 2
    child_env = os.environ.copy()
    for variable in CONFLICTS:
        child_env.pop(variable, None)
    child_env.update({
        "APIM_AUTH_TYPE": configuration["auth_type"],
        "ANTHROPIC_BASE_URL": configuration["claude_base"],
    })
    if configuration.get("tenant"):
        child_env["APIM_TENANT_ID"] = configuration["tenant"]
    helper = Path(__file__).resolve().with_name("apim-credential.py")
    settings = launch_settings(configuration, helper)
    # A running background process cannot retain a temporary settings file.
    # Keep the launcher foreground-only and clean up after Claude exits.
    approved_tmp = Path("/tmp/opencode")
    parent = str(approved_tmp) if approved_tmp.is_dir() else None
    with tempfile.TemporaryDirectory(prefix="apim-claude-", dir=parent) as directory:
        settings_path = Path(directory) / "settings.json"
        settings_path.write_text(json.dumps(settings), encoding="utf-8")
        settings_path.chmod(0o600)
        command = [
            executable, "--settings", str(settings_path),
            "--model", configuration["claude_model"], *arguments,
        ]
        print(
            f"Claude Code -> {configuration['claude_base']} "
            f"({configuration['auth_type']}; credential helper enabled)",
            file=sys.stderr,
        )
        try:
            return subprocess.run(command, env=child_env, check=False).returncode
        except OSError:
            print("Could not start Claude Code; check the executable and PATH.", file=sys.stderr)
            return 1
        except KeyboardInterrupt:
            return 130


if __name__ == "__main__":
    sys.exit(main())
