#!/usr/bin/env bash
set -euo pipefail

revision="140eb320881ebd151f9c22486e135cd4b91e157d"
server_dir="$HOME/.local/share/azure-diagram-mcp/$revision"
uv="$HOME/.local/bin/uv"

if ! command -v dot >/dev/null 2>&1; then
    sudo -n apt-get update
    sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y graphviz
fi

if [ ! -d "$server_dir" ]; then
    mkdir -p "$(dirname "$server_dir")"
    git clone --no-checkout https://github.com/dminkovski/azure-diagram-mcp.git "$server_dir"
    git -C "$server_dir" checkout --detach "$revision"
fi

if [ "$(git -C "$server_dir" rev-parse HEAD)" != "$revision" ]; then
    printf 'Unexpected Azure Diagram MCP revision in %s\n' "$server_dir" >&2
    exit 1
fi

"$uv" venv --allow-existing "$server_dir/.venv"
"$uv" pip install --python "$server_dir/.venv/bin/python" -r "$server_dir/requirements.txt" 'mcp[cli]<2'