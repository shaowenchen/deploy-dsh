#!/bin/sh
# Merge the managed custom OpenAI-compatible provider into the DSH 0.4 home
# Cordis patch ($DSH_HOME/cordis.patch.yml). Env: BASE_URL, MODEL (required
# when BASE_URL is set; comma-separated list), API_KEY (referenced as
# apiKeyEnv). The first model id becomes the default.
set -eu

home="${DSH_HOME:?DSH_HOME required}"
patch="$home/cordis.patch.yml"
legacy="$home/settings.yaml"
begin='# >>> deploy-dsh-managed'
end='# <<< deploy-dsh-managed'

yaml_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"
}

strip_managed() {
  file=$1
  if [ ! -f "$file" ]; then
    return 0
  fi
  awk -v b="$begin" -v e="$end" '
    $0 == b { skip = 1; next }
    skip && $0 == e { skip = 0; next }
    !skip { print }
  ' "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
  [ -s "$file" ] || rm -f "$file"
}

# DSH 0.4 persists live configuration in Cordis patches. Remove the old
# settings.yaml provider sections so the one-time legacy import cannot
# reintroduce a stale route.
strip_legacy_settings() {
  if [ ! -f "$legacy" ]; then
    return 0
  fi
  strip_managed "$legacy"
  if [ ! -f "$legacy" ]; then
    return 0
  fi
  awk '
    BEGIN { skip = 0 }
    {
      if (skip) {
        if ($0 ~ /^[[:space:]]/ || $0 ~ /^$/ || $0 ~ /^#/) { next }
        skip = 0
      }
      if ($0 == "llm-pi-ai:" || $0 == "agent-default-model:") { skip = 1; next }
      print
    }
  ' "$legacy" > "$legacy.tmp"
  mv "$legacy.tmp" "$legacy"
  [ -s "$legacy" ] || rm -f "$legacy"
}

if [ -z "${BASE_URL:-}" ]; then
  # No custom route: remove the managed home patch rows and old settings
  # sections so dsh falls back to its defaults cleanly.
  strip_managed "$patch"
  strip_legacy_settings
  exit 0
fi

if [ -z "${MODEL:-}" ]; then
  echo "sync-provider: MODEL is required when BASE_URL is set" >&2
  exit 1
fi

if [ -z "${API_KEY:-}" ]; then
  echo "sync-provider: API_KEY is required when BASE_URL is set" >&2
  exit 1
fi

mkdir -p "$home"
strip_managed "$patch"
strip_legacy_settings

base_q=$(yaml_quote "$BASE_URL")

# Split MODEL on commas via IFS word-splitting (sh-portable), trimming each id
# and dropping empty segments; the first non-empty id becomes the default.
models_block=
first_model=
old_ifs=$IFS
set -f
IFS=','
for id in $MODEL; do
  id=$(printf '%s' "$id" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  [ -n "$id" ] || continue
  if [ -z "$first_model" ]; then
    first_model=$id
  fi
  models_block="${models_block}
          - id: $(yaml_quote "$id")
            # Selectable thinking strength - all seven pi-ai levels. The
            # off level sends no reasoning field and is the provider default
            # (see reasoning: off below); the rest map to OpenAI-compatible
            # wire spellings. Declaring reasoningEfforts opts this model into
            # the selectable-thinking UI, so compat.supportsReasoningEffort
            # is set.
            reasoningEfforts:
              off: null
              minimal: minimal_effort
              low: low_effort
              medium: medium_effort
              high: high_effort
              xhigh: xhigh_effort
              max: max_effort
            compat:
              supportsReasoningEffort: true"
done
set +f
IFS=$old_ifs

if [ -z "$first_model" ]; then
  echo "sync-provider: MODEL contains no model ids" >&2
  exit 1
fi
default_q=$(yaml_quote "$first_model")

{
  if [ -f "$patch" ]; then
    cat "$patch"
    printf '\n'
  fi
  cat <<EOF
$begin
- id: llm-pi-ai
  name: '@deepseek-ai/dsh-llm-pi-ai'
  config:
    providers:
      custom:
        displayName: Custom
        apiKeyEnv: API_KEY
        api: openai-completions
        baseURL: $base_q
        # Provider-wide default thinking strength for every model below (off = closed).
        reasoning: off
        # All models under this gateway declare image support. This is a claim
        # about the endpoint, not a check: a model that actually refuses images
        # will be rejected by the provider mid-turn. Narrow per-model with the
        # model's 'input' field once the true vision set is known.
        defaultInput: [text, image]
        models:$models_block
- id: agent-default-model
  name: '@deepseek-ai/dsh-agent-default-model'
  config:
    provider: custom
    model: $default_q
$end
EOF
} > "$patch.tmp"
mv "$patch.tmp" "$patch"
