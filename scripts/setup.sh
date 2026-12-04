#!/usr/bin/env bash
set -euo pipefail
umask 077
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/llama-env.sh"
CTX=$(llama_context_size) || exit 1
config_only=0; replace_managed=0
for opt in "$@"; do case "$opt" in --config-only) config_only=1;; --replace-managed) replace_managed=1;; *) echo 'Usage: setup.sh [--config-only] [--replace-managed]' >&2; exit 2;; esac; done
if [[ $config_only == 0 ]]; then
  command -v brew >/dev/null || { echo 'Install Homebrew from https://brew.sh first.' >&2; exit 1; }
  for pkg in cmake git openssl@3 opencode jq; do brew list --versions "$pkg" >/dev/null 2>&1 || brew install "$pkg"; done
  command -v python3 >/dev/null 2>&1 || brew install python
  "$ROOT/scripts/build-llama.sh"
  opencode --version
fi
command -v jq >/dev/null || { echo 'jq is required' >&2; exit 1; }
DIR=${OPENCODE_CONFIG_DIR:-"${XDG_CONFIG_HOME:-$HOME/.config}/opencode"}
FILE=$DIR/opencode.json
mkdir -p "$DIR"
LOCK=$DIR/.local-llm-config.lock
mkdir "$LOCK" 2>/dev/null || { echo "Another config installation is active or left a stale lock: $LOCK" >&2; exit 1; }
TMP=; MANAGED=
trap '[[ -z $TMP ]] || rm -f "$TMP"; [[ -z $MANAGED ]] || rm -f "$MANAGED"; rmdir "$LOCK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# Refuse ambiguous JSONC/v1 config rather than overwrite it.
for old in "$DIR/opencode.jsonc" "$DIR/config.json"; do
  if [[ -e $old || -L $old ]]; then echo "Existing config at $old: merge config/opencode.json manually." >&2; exit 1; fi
done
[[ ! -L $FILE ]] || { echo 'Refusing to replace a config symlink; merge manually.' >&2; exit 1; }
TMP=$(mktemp "$DIR/.local-llm-config.XXXXXX")
MANAGED=$(mktemp "$DIR/.local-llm-managed.XXXXXX")
jq --argjson ctx "$CTX" '(.providers.llamacpp.models["qwen4-q6"].limit, .providers["kimi-local"].models["kimi-linear"].limit) |= (.context = $ctx | .output = ([16384, ($ctx / 2)] | min))' "$ROOT/config/opencode.json" > "$MANAGED"
if [[ -e $FILE ]]; then
  [[ -f $FILE ]] || { echo 'Existing config is not a regular file; merge manually.' >&2; exit 1; }
  jq -e -s 'length == 1 and (.[0] | type == "object" and (has("provider") | not) and ((.providers // {}) | type == "object"))' "$FILE" >/dev/null || { echo 'Existing config is not strict V2 JSON; merge manually.' >&2; exit 1; }
  # Preserve unrelated providers/settings and existing default; refuse conflicting managed IDs.
  if [[ $replace_managed == 0 ]]; then
    jq -e -s '.[0] as $old | .[1] as $new | [($new.providers | keys[]) as $k | select($old.providers[$k] != null and $old.providers[$k] != $new.providers[$k])] | length == 0' "$FILE" "$MANAGED" >/dev/null || { echo 'Conflicting provider ID; merge manually or explicitly use --replace-managed.' >&2; exit 1; }
  fi
  jq -s '.[0] as $old | .[1] as $new | $old + {"$schema": ($old["$schema"] // $new["$schema"]), model: ($old.model // $new.model), providers: (($old.providers // {}) + $new.providers)}' "$FILE" "$MANAGED" > "$TMP"
  BACKUP=$(mktemp "$FILE.backup.XXXXXX")
  cp "$FILE" "$BACKUP"
  printf 'Backup: %s\n' "$BACKUP"
else
  cp "$MANAGED" "$TMP"
fi
mv "$TMP" "$FILE"
printf 'Configured %s\nRun scripts/llm.sh download all (native llama downloader).\nRun scripts/llm.sh start qwen, then scripts/llm.sh wait qwen.\n' "$FILE"
