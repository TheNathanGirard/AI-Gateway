import os
import time

import pytest

from gateway import Client, Settings, auth_headers, cli_token, diagnostic


OPTIONS = ("live", "inventory", "streaming", "bypass", "governance", "decision", "telemetry")


@pytest.fixture(autouse=True)
def block_offline_network(request, monkeypatch):
    if request.node.get_closest_marker("live"):
        return
    import requests

    def blocked(*args, **kwargs):
        raise AssertionError("Offline tests must not send HTTP requests")

    monkeypatch.setattr(requests.sessions.Session, "send", blocked)


def pytest_addoption(parser):
    group = parser.getgroup("girardhome-lab")
    for option in OPTIONS:
        group.addoption(
            f"--{option}", action="store_true", default=False,
            help=f"Enable {option} endpoint tests (other categories also require --live)",
        )


def pytest_collection_modifyitems(config, items):
    for item in items:
        for option in OPTIONS:
            if item.get_closest_marker(option) and not config.getoption(f"--{option}"):
                item.add_marker(pytest.mark.skip(reason=f"Requires --{option}"))


@pytest.fixture(scope="session")
def settings(pytestconfig):
    # Defense in depth: even accidentally unmarked tests cannot activate HTTP.
    if not pytestconfig.getoption("--live"):
        pytest.skip("Live requests require --live")
    try:
        return Settings.from_env()
    except (ValueError, TypeError):
        pytest.fail("Invalid APIM configuration; see tests/README.md", pytrace=False)


@pytest.fixture(scope="session")
def credentials(settings):
    try:
        return auth_headers(settings)
    except Exception:
        pytest.fail("Unable to obtain caller credential; check Azure CLI login/tenant", pytrace=False)


@pytest.fixture
def client(settings, credentials):
    gateway = Client(settings.gateway_url, credentials)
    yield gateway
    gateway.close()


@pytest.fixture
def public_client(settings):
    gateway = Client(settings.gateway_url)
    yield gateway
    gateway.close()


@pytest.fixture
def checked_request(record_property):
    def request(client, method, path, **kwargs):
        start = time.monotonic()
        try:
            response = client.request(method, path, **kwargs)
        except Exception:
            pytest.fail("HTTP request failed; check connectivity and timeouts (details redacted)", pytrace=False)
        record_property("http_duration_seconds", round(time.monotonic() - start, 3))
        record_property("http_result", diagnostic(response))
        return response
    return request


@pytest.fixture(scope="session")
def management_client(settings):
    if not settings.service_id:
        pytest.fail("Management tests require APIM_SERVICE_ID", pytrace=False)
    try:
        token = cli_token("https://management.azure.com/.default", settings.tenant_id)
    except Exception:
        pytest.fail("Unable to obtain Azure CLI management credential", pytrace=False)
    client = Client("https://management.azure.com", {"Authorization": f"Bearer {token}"})
    yield client
    client.close()


def pytest_generate_tests(metafunc):
    for parameter, variable in (
        ("openai_model", "APIM_OPENAI_MODELS"),
        ("claude_model", "APIM_CLAUDE_MODELS"),
        ("responses_model", "APIM_RESPONSES_MODELS"),
    ):
        if parameter in metafunc.fixturenames:
            # Validate model names only when tests actually run, never put raw
            # environment content (possibly a misconfigured secret) in test IDs.
            values = tuple(dict.fromkeys(x.strip() for x in os.getenv(variable, "").split(",") if x.strip()))
            metafunc.parametrize(parameter, values, ids=[f"deployment-{i + 1}" for i in range(len(values))])
