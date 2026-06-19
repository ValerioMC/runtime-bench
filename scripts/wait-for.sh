#!/usr/bin/env bash
# Wait for a URL to return HTTP 200.
# Usage: wait-for.sh <url> [timeout_seconds]

set -euo pipefail

URL="${1:?Usage: wait-for.sh <url> [timeout_seconds]}"
TIMEOUT="${2:-60}"
ELAPSED=0
INTERVAL=2

echo "==> Waiting for $URL (timeout: ${TIMEOUT}s)"

until curl -sf "$URL" > /dev/null 2>&1; do
  if [ "$ELAPSED" -ge "$TIMEOUT" ]; then
    echo "ERROR: $URL did not become healthy within ${TIMEOUT}s"
    exit 1
  fi
  sleep "$INTERVAL"
  ELAPSED=$((ELAPSED + INTERVAL))
done

echo "    $URL is healthy (${ELAPSED}s)"
