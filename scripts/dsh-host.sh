#!/bin/sh
# Print a concrete local IPv4 address for the dsh 0.4 webserver bind.
# DSH 0.4 rejects unspecified addresses such as 0.0.0.0, while a container
# published port still needs a non-loopback interface address.
set -eu

host=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '
  {
    for (i = 1; i <= NF; i++) {
      if ($i == "src") { print $(i + 1); exit }
    }
  }
')
if [ -z "$host" ]; then
  host=$(ip -4 -o addr show scope global 2>/dev/null | awk '
    NR == 1 { split($4, parts, "/"); print parts[1] }
  ')
fi
[ -n "$host" ] || host=127.0.0.1
printf '%s\n' "$host"
