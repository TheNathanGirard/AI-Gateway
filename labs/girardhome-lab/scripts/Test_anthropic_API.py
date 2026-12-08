import os

import requests
from azure.identity import DefaultAzureCredential


DEFAULT_ANTHROPIC_BASE_URL = (
    "https://apim-w3j4tdrz4efv6.azure-api.net/foundry/anthropic/v1"
)

anthropic_base_url = os.getenv(
    "APIM_ANTHROPIC_BASE_URL",
    DEFAULT_ANTHROPIC_BASE_URL,
).rstrip("/")
model = os.getenv("APIM_ANTHROPIC_MODEL", "claude-sonnet-5-5")

api_key = os.getenv("APIM_API_KEY")
if api_key:
    auth_headers = {"api-key": api_key}
else:
    credential = DefaultAzureCredential()
    access_token = credential.get_token(
        "https://cognitiveservices.azure.com/.default"
    ).token
    auth_headers = {"Authorization": f"Bearer {access_token}"}

headers = {
    **auth_headers,
    "anthropic-version": "2023-06-01",
    "Content-Type": "application/json",
}
body = {
    "model": model,
    "max_tokens": 1024,
    "system": "You are a helpful assistant.",
    "messages": [
        {
            "role": "user",
            "content": "In one sentence, what is an AI gateway?",
        }
    ],
}

response = requests.post(
    f"{anthropic_base_url}/messages",
    headers=headers,
    json=body,
    timeout=120,
)

print(f"Model: {model}")
print(f"Status: {response.status_code}")
if not response.ok:
    print(response.text)
    response.raise_for_status()

result = response.json()
text_blocks = [
    block["text"]
    for block in result.get("content", [])
    if block.get("type") == "text" and "text" in block
]
if text_blocks:
    print("\n".join(text_blocks))
else:
    print(
        "No text block returned;"
        f" stop_reason={result.get('stop_reason')},"
        f" content_block_types={[block.get('type') for block in result.get('content', [])]}"
    )