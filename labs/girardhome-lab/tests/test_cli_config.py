"""Offline validation of CLI configuration, redaction, and credential selection."""

import importlib.util
import json
import os
from pathlib import Path
import stat
import sys
from types import SimpleNamespace
from unittest.mock import Mock

import pytest


SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
TENANT = "11111111-2222-3333-4444-555555555555"


def load_module(name, filename):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def cli(monkeypatch):
    module = load_module("cli_config", "cli_config.py")
    monkeypatch.setitem(sys.modules, "cli_config", module)
    return module


@pytest.fixture
def launcher(cli):
    return load_module("start_claude", "start-claude.py")


def environment(**overrides):
    return {
        "APIM_AUTH_TYPE": "EntraID",
        "APIM_GATEWAY_URL": "https://gateway.example",
        "APIM_TENANT_ID": TENANT,
        **overrides,
    }


def test_cli_routes_have_correct_version_prefix(cli):
    configuration = cli.cli_configuration(environment())
    assert configuration["openai_base"] == "https://gateway.example/foundry/openai/v1"
    assert configuration["claude_base"] == "https://gateway.example/foundry/anthropic"


def test_existing_openai_env_can_supply_gateway(cli):
    configuration = cli.cli_configuration({
        "APIM_AUTH_TYPE": "EntraID",
        "APIM_BASE_URL": "https://gateway.example/custom/prefix/openai/v1",
        "APIM_ANTHROPIC_BASE_URL": "https://gateway.example/custom/prefix/anthropic/v1",
    })
    assert configuration["prefix"] == "custom/prefix"


@pytest.mark.parametrize("overrides", [
    {"APIM_AUTH_TYPE": ""},
    {"APIM_GATEWAY_URL": "http://gateway.example"},
    {"APIM_GATEWAY_URL": "https://user:secret@gateway.example"},
    {"APIM_GATEWAY_URL": "https://gateway.example?api-key=secret"},
    {"APIM_GATEWAY_URL": "https://gateway.example/path"},
    {"APIM_GATEWAY_URL": "https://gateway.example\n"},
    {"APIM_GATEWAY_URL": "https://gateway.example:invalid"},
    {"APIM_GATEWAY_URL": "https://<your-apim>.azure-api.net"},
    {"APIM_GATEWAY_URL": "https://[invalid"},
    {"APIM_API_PATH": "../foundry"},
    {"APIM_BASE_URL": "https://other.example/foundry/openai/v1"},
    {"APIM_ANTHROPIC_BASE_URL": "https://other.example/foundry/anthropic/v1"},
    {"APIM_CLAUDE_BASE_URL": "https://gateway.example/foundry/anthropic/v1"},
    {"APIM_CLAUDE_MODEL": "invalid/model"},
])
def test_cli_rejects_invalid_or_conflicting_settings(cli, overrides):
    with pytest.raises(cli.SetupError) as failure:
        cli.cli_configuration(environment(**overrides))
    assert "secret" not in str(failure.value)


def test_api_key_credential_never_runs_azure_cli(cli, monkeypatch):
    command = Mock(side_effect=AssertionError("Must not invoke Azure CLI"))
    monkeypatch.setattr(cli.subprocess, "run", command)
    assert cli.credential({"APIM_AUTH_TYPE": "ApiKey", "APIM_API_KEY": "synthetic-key"}) == "synthetic-key"
    command.assert_not_called()


def test_entra_credential_uses_explicit_tenant_and_cognitive_audience(cli, monkeypatch):
    command = Mock(return_value=SimpleNamespace(returncode=0, stdout="synthetic.token.value", stderr=""))
    monkeypatch.setattr(cli.subprocess, "run", command)
    assert cli.credential(environment()) == "synthetic.token.value"
    arguments = command.call_args.args[0]
    assert arguments == [
        "az", "account", "get-access-token", "--tenant", TENANT,
        "--resource", "https://cognitiveservices.azure.com",
        "--query", "accessToken", "--output", "tsv",
    ]
    assert command.call_args.kwargs["timeout"] == 45
    assert "shell" not in command.call_args.kwargs


def test_tenant_fallback_uses_cli_account(cli, monkeypatch):
    command = Mock(return_value=SimpleNamespace(returncode=0, stdout=TENANT, stderr=""))
    monkeypatch.setattr(cli.subprocess, "run", command)
    assert cli.tenant_id({}) == TENANT
    assert command.call_args.args[0][1:3] == ["account", "show"]


@pytest.mark.parametrize("value", ["", "secret\nbanner", "secret value"])
def test_bad_credentials_are_redacted(cli, value):
    with pytest.raises(cli.SetupError) as failure:
        cli.credential({"APIM_AUTH_TYPE": "ApiKey", "APIM_API_KEY": value})
    assert "secret" not in str(failure.value)


def test_azure_failure_output_is_not_exposed(cli, monkeypatch):
    command = Mock(return_value=SimpleNamespace(returncode=1, stdout="secret", stderr="secret"))
    monkeypatch.setattr(cli.subprocess, "run", command)
    with pytest.raises(cli.SetupError) as failure:
        cli.credential(environment())
    assert "secret" not in str(failure.value)


def test_credential_helper_only_prints_credential(cli, monkeypatch, capsys):
    helper = load_module("apim_credential", "apim-credential.py")
    monkeypatch.setattr(helper, "credential", lambda: "synthetic-key")
    assert helper.main() == 0
    captured = capsys.readouterr()
    assert captured.out == "synthetic-key\n" and captured.err == ""


def test_credential_helper_errors_use_stderr(cli, monkeypatch, capsys):
    helper = load_module("apim_credential", "apim-credential.py")
    monkeypatch.setattr(helper, "credential", Mock(side_effect=cli.SetupError("Sign in first.")))
    assert helper.main() == 1
    captured = capsys.readouterr()
    assert captured.out == "" and captured.err == "Sign in first.\n"


def test_launcher_settings_do_not_embed_credentials(cli, launcher):
    configuration = cli.cli_configuration(environment())
    configuration["tenant"] = TENANT
    settings = launcher.launch_settings(configuration, Path("/path with spaces/apim-credential.py"))
    assert settings["env"]["ANTHROPIC_AUTH_TOKEN"] == ""
    assert settings["env"]["CLAUDE_CODE_USE_FOUNDRY"] == ""
    assert settings["env"]["APIM_TENANT_ID"] == TENANT
    assert "APIM_API_KEY" not in settings["env"]
    assert "'/path with spaces/apim-credential.py'" in settings["apiKeyHelper"]


def test_launcher_preserves_global_environment_and_removes_temp_settings(
    cli, launcher, monkeypatch, capsys
):
    # All executable calls are mocked. No Claude/Azure CLI is started.
    for name in list(os.environ):
        if name.startswith("APIM_"):
            monkeypatch.delenv(name)
    for name, value in environment(APIM_AUTH_TYPE="ApiKey", APIM_API_KEY="synthetic-key").items():
        monkeypatch.setenv(name, value)
    monkeypatch.setenv("ANTHROPIC_AUTH_TOKEN", "stale-token")
    monkeypatch.setenv("CLAUDE_CODE_USE_FOUNDRY", "1")
    monkeypatch.setattr(launcher.shutil, "which", lambda name: "/mock/claude")
    files = []

    def run(command, **kwargs):
        path = Path(command[command.index("--settings") + 1])
        files.append(path)
        content = path.read_text()
        assert "synthetic-key" not in content and "stale-token" not in content
        assert stat.S_IMODE(path.stat().st_mode) == 0o600
        assert json.loads(content)["env"]["ANTHROPIC_BASE_URL"] == (
            "https://gateway.example/foundry/anthropic"
        )
        assert kwargs["env"]["APIM_API_KEY"] == "synthetic-key"
        assert "ANTHROPIC_AUTH_TOKEN" not in kwargs["env"]
        assert "CLAUDE_CODE_USE_FOUNDRY" not in kwargs["env"]
        assert command[-2:] == ["-p", "Synthetic prompt"]
        return SimpleNamespace(returncode=0)

    monkeypatch.setattr(launcher.subprocess, "run", run)
    assert launcher.main(["--", "-p", "Synthetic prompt"]) == 0
    assert os.environ["ANTHROPIC_AUTH_TOKEN"] == "stale-token"
    assert os.environ["CLAUDE_CODE_USE_FOUNDRY"] == "1"
    assert files and not files[0].exists()
    captured = capsys.readouterr()
    assert "synthetic-key" not in captured.err and "stale-token" not in captured.err


@pytest.mark.parametrize("argument", ["--cloud", "--bg", "--settings=other.json", "--setting-sources"])
def test_launcher_rejects_background_or_configuration_replacement(launcher, monkeypatch, argument):
    command = Mock()
    monkeypatch.setattr(launcher.subprocess, "run", command)
    assert launcher.main([argument]) == 2
    command.assert_not_called()


def test_checked_in_opencode_configs_use_responses_and_env_credentials():
    lab = SCRIPTS.parent
    entra = json.loads((lab / ".opencode/opencode.json").read_text())
    key = json.loads((lab / "clients/opencode-apikey.json").read_text())
    assert entra["providers"]["azure"]["package"].endswith("/azure/responses")
    assert entra["providers"]["azure"]["settings"]["baseURL"] == "{env:APIM_BASE_URL}"
    assert key["providers"]["apim-foundry"]["env"] == ["APIM_API_KEY"]
    assert key["providers"]["apim-foundry"]["package"].endswith("/openai/responses")
