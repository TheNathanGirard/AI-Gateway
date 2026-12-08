#!/usr/bin/env python3
"""Claude apiKeyHelper: stdout is ONLY the current APIM caller credential."""

import sys

from cli_config import SetupError, credential


def main():
    try:
        value = credential()
    except SetupError as error:
        print(str(error), file=sys.stderr)
        return 1
    print(value)
    return 0


if __name__ == "__main__":
    sys.exit(main())
