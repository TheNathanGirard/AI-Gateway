import os
import re
from datetime import datetime, timezone

import pytest

from gateway import Client, cli_token, expect_status, json_object


pytestmark = [pytest.mark.live, pytest.mark.telemetry]


def test_recent_caller_token_metrics(settings, checked_request, record_property):
    app_id = os.getenv("APIM_APP_INSIGHTS_APP_ID", "")
    caller_id = os.getenv("APIM_TELEMETRY_CALLER_ID", "")
    if not re.fullmatch(r"[0-9a-fA-F-]{36}", app_id):
        pytest.fail("Supply APIM_APP_INSIGHTS_APP_ID (Application Insights app UUID)", pytrace=False)
    if not re.fullmatch(r"[A-Za-z0-9_.-]{1,200}", caller_id):
        pytest.fail("Supply APIM_TELEMETRY_CALLER_ID (user oid or subscription ID)", pytrace=False)
    models = settings.openai_models + settings.claude_models
    if not models:
        pytest.fail("Configure at least one model for telemetry attribution", pytrace=False)
    # Read an explicit past interval, without sleeping/polling for ingestion.
    # Run this after smoke traffic has reached Application Insights.
    start = os.getenv("APIM_TELEMETRY_START_UTC", "")
    try:
        timestamp = datetime.fromisoformat(start.replace("Z", "+00:00"))
        if timestamp.tzinfo is None or timestamp >= datetime.now(timezone.utc):
            raise ValueError("Not a past timezone-aware time")
        start = timestamp.astimezone(timezone.utc).isoformat()
    except ValueError:
        pytest.fail("Supply a past APIM_TELEMETRY_START_UTC with timezone (smoke-run start)", pytrace=False)
    try:
        token = cli_token("https://api.applicationinsights.io/.default", settings.tenant_id)
    except Exception:
        pytest.fail("Cannot acquire Application Insights query token", pytrace=False)
    query = f"""
customMetrics
| where timestamp >= datetime({start})
| where name contains "Token"
| extend caller = tostring(customDimensions["oid"]), model = tostring(customDimensions["model"])
| where caller == '{caller_id}' and model in ({', '.join(repr(model) for model in models)})
| summarize samples=count(), tokens=sum(value) by model
"""
    telemetry = Client("https://api.applicationinsights.io", {"Authorization": f"Bearer {token}"})
    try:
        response = checked_request(
            telemetry, "POST", f"/v1/apps/{app_id}/query", json={"query": query}
        )
        expect_status(response, 200)
        body = json_object(response)
        assert "error" not in body, "Telemetry query returned a partial error"
        tables = body.get("tables", [])
        assert tables, "Missing telemetry query result"
        columns = [column["name"] for column in tables[0]["columns"]]
        rows = [dict(zip(columns, row)) for row in tables[0]["rows"]]
        observed = {row["model"] for row in rows if row["samples"] > 0 and row["tokens"] > 0}
        assert set(models) <= observed, (
            "Caller/model token metrics not found for every configured model; "
            "check ingestion delay, interval, dimensions, and caller identity"
        )
        record_property("telemetry_models_verified", len(observed))
    finally:
        telemetry.close()
