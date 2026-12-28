#!/bin/sh
set -eu
export DSH_HOME="${DSH_HOME:-/root/.dsh}"

# Owner-only umask so dsh-created secrets (.credentials.yaml etc.) are 0600,
# which dsh-credentials-local enforces on load.
umask 077

mkdir -p "$DSH_HOME" /root
cp /opt/deploy-dsh/cordis.patch.yml "$DSH_HOME/cordis.patch.yml"

# Harden any existing sensitive files (dsh refuses 0644 credentials).
chmod 600 "$DSH_HOME/.credentials.yaml" "$DSH_HOME/.env" 2>/dev/null || true

# .dsh/profiles is dsh-managed runtime (plugin bundles + dynamic #include files),
# rebuilt from the image each boot; a persisted copy can collide with the
# image's built-in services (e.g. stale #subprocess-node → "service subprocess
# has been registered"). Wipe it so dsh starts clean. .dsh/sessions (chat
# history) is kept. S3 mode: the sync daemon wipes it after its boot pull, so
# skip here.
if [ -z "${S3_BUCKET:-}" ]; then
  rm -rf "$DSH_HOME/profiles"
fi

# Official DeepSeek route: only when not using a custom BASE_URL.
if [ -z "${BASE_URL:-}" ] && [ -n "${API_KEY:-}" ] && [ -z "${DEEPSEEK_API_KEY:-}" ]; then
  export DEEPSEEK_API_KEY="$API_KEY"
fi

# Optional: persist /root (workspace) to S3 via Node SDK sync (sets EXIT trap;
# do not exec before dsh). Boot-pulled files must win over nothing: this starts
# the sync daemon and its boot pull, then the managed provider config is written
# below so a stale bucket copy of cordis.patch.yml cannot clobber env-driven models.
# shellcheck source=/dev/null
. /opt/deploy-dsh/sync-workspace.sh

# Custom OpenAI-compatible provider (BASE_URL + MODEL), or clear managed block.
# Runs after the S3 boot pull so the env-generated home patch is never
# overwritten by an older copy of the file stored in the bucket.
/opt/deploy-dsh/sync-provider.sh

# Seed a default workspace directory so the first-run directory picker in the
# web UI has a ready option. Skipped when S3 is configured (the sync daemon
# owns /root). Override the name with WORKSPACE_DIR.
if [ -z "${S3_BUCKET:-}" ]; then
  default_ws="${WORKSPACE_DIR:-default}"
  case "$default_ws" in
    /?*) ws_path="$default_ws" ;;
    *)   ws_path="/root/$default_ws" ;;
  esac
  mkdir -p "$ws_path"
fi

# Preserve Docker CMD args (e.g. --port 3080). Stash each original argv entry
# on its own line so they can be re-appended without eval — arg values (spaces,
# quotes, metacharacters) are never re-parsed.
cmd_args_tmp=$(mktemp)
printf '%s\n' "$@" > "$cmd_args_tmp"

# DSH 0.4 rejects unspecified listen addresses. Bind the container's concrete
# interface address so published ports stay reachable, with loopback as a
# fallback when no non-loopback IPv4 address exists.
dsh_host=$(/opt/deploy-dsh/dsh-host.sh)
set -- dsh --profile web --no-open --host "$dsh_host"

# Domain access: browser Host must be trusted (comma-separated host or host:port).
if [ -n "${TRUSTED_HOST:-}" ]; then
  OLDIFS=$IFS
  IFS=','
  for host in $TRUSTED_HOST; do
    host=$(printf '%s' "$host" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    if [ -n "$host" ]; then
      set -- "$@" --trusted-host "$host"
    fi
  done
  IFS=$OLDIFS
fi

# Append the original CMD args, one line at a time, values untouched.
while IFS= read -r arg; do
  set -- "$@" "$arg"
done < "$cmd_args_tmp"
rm -f "$cmd_args_tmp"

# Restart dsh in a loop so plugin installs (which exit dsh) do not tear down
# the container. PID 1 stays alive; SIGTERM/SIGINT forwards to the running dsh,
# then the loop exits cleanly (S3 final sync runs on EXIT).
stopping=0
dsh_pid=0
sleep_pid=0
stop_now() {
  stopping=1
  # Forward the stop signal to the running dsh so it can shut down cleanly.
  [ "$dsh_pid" -ne 0 ] && kill -TERM "$dsh_pid" 2>/dev/null || true
  # Interrupt a restart backoff sleep so shutdown does not wait for it.
  [ "$sleep_pid" -ne 0 ] && kill "$sleep_pid" 2>/dev/null || true
}

trap stop_now TERM INT
delay=1
while [ "$stopping" -eq 0 ]; do
  started_at=$(date +%s)
  "$@" &
  dsh_pid=$!
  if wait "$dsh_pid"; then
    code=0
  else
    code=$?
  fi
  dsh_pid=0
  [ "$stopping" -eq 1 ] && break
  # Back off when dsh keeps crashing; reset the delay after a stable run.
  ran_for=$(( $(date +%s) - started_at ))
  if [ "$ran_for" -ge 10 ]; then
    delay=2
  else
    delay=$(( delay * 2 ))
    [ "$delay" -le 30 ] || delay=30
  fi
  echo "dsh exited (code $code) after ${ran_for}s; restarting in ${delay}s..."
  sleep "$delay" &
  sleep_pid=$!
  wait "$sleep_pid" 2>/dev/null || true
  sleep_pid=0
done
exit $code
