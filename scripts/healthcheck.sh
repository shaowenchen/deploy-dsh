#!/bin/sh
# DSH 0.4 requires authentication on the root page and answers 401 without a
# token. Treat any valid non-error HTTP response as proof that the listener is
# up, and fail only when it cannot be reached or returns a 5xx error.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
host=$("$script_dir/dsh-host.sh")
port=${1:-3080}
code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "http://$host:$port/" 2>/dev/null || true)
case "$code" in
  2??|3??|401|403) exit 0 ;;
  *)
    echo "healthcheck: no healthy response from $host:$port (HTTP ${code:-000})" >&2
    exit 1
    ;;
esac
