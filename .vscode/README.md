## Fixing Pylance unresolved import warnings

Follow [this documentation](https://github.com/microsoft/pylance-release/blob/main/TROUBLESHOOTING.md#unresolved-import-warnings).

## Azure Diagram MCP server

The dev container installs the [Azure Diagram MCP server](https://github.com/dminkovski/azure-diagram-mcp) and Graphviz. Rebuild the container to install them, then start `azure-diagram` from the MCP servers list in VS Code. Diagrams requested with the workspace directory are saved under `diagrams/`.

The server executes generated Python code with your container user privileges. Use it only with trusted requests and review tool calls before approving them.
