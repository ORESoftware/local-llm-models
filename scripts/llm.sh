#!/usr/bin/env bash
# macOS Bash 3.2 compatible; requires curl, jq and lsof for lifecycle operations.
set -euo pipefail
umask 077
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$ROOT/llama-env.sh"
STATE=${LLM_STATE_DIR:-"${XDG_STATE_HOME:-$HOME/.local/state}/local-llm-models"}
NVIDIA_MODEL=moonshotai/kimi-k3.1-pro
NVIDIA_URL=https://integrate.api.nvidia.com/v1
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "missing $1; run scripts/setup.sh"; }
model_info() {
  case "$1" in
    qwen) port=18080; alias=qwen4-q6; repo=ggml-org/Qwen4-35B-A3B-GGUF:Q6_K; provider=llamacpp ;;
    kimi) port=18081; alias=kimi-linear; repo=bartowski/moonshotai_Kimi-Linear-48B-A3B-Instruct-GGUF:Q4_K_M; provider=kimi-local ;;
    kimi-pro) port=18082; alias=kimi-k3-pro; repo=; provider=kimi-pro-local ;;
    *) fail "unknown model: $1" ;;
  esac
}
local_get() { curl -q --noproxy '*' -fsS --connect-timeout 2 --max-time 4 "http://127.0.0.1:$1$2"; }
ready() (
  model_info "$1"
  local_get "$port" /health >/dev/null 2>&1 &&
    local_get "$port" /v1/models 2>/dev/null | jq -e --arg id "$alias" 'any(.data[]?; .id == $id)' >/dev/null
)
# Match both PID and process start/command to avoid killing a reused PID.
identity() { LC_ALL=C ps -ww -p "$1" -o lstart= -o command= 2>/dev/null; }
owned() {
  local name=$1 saved actual
  [[ -f "$STATE/$name.pid" && -f "$STATE/$name.identity" ]] || return 1
  read -r pid < "$STATE/$name.pid" || return 1
  [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
  saved=$(cat "$STATE/$name.identity")
  actual=$(identity "$pid") || return 1
  [[ -n $saved && $saved == "$actual" && $actual == *llama-server* ]] && kill -0 "$pid" 2>/dev/null
}
lock() {
  mkdir -p "$STATE"
  mkdir "$STATE/lock" 2>/dev/null || fail "another lifecycle operation is active (or stale lock: $STATE/lock)"
  trap 'rmdir "$STATE/lock"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}
listener() { lsof -nP -iTCP:"$1" -sTCP:LISTEN -t 2>/dev/null | grep -q .; }
start() {
  local name=$1 other model_file server
  [[ $name != kimi-pro ]] || fail 'full Kimi belongs on a dedicated server; see README'
  need lsof; need nohup; need jq; need curl
  lock
  model_info "$name"
  if owned "$name"; then printf '%s already started (PID %s)\n' "$name" "$pid"; return; fi
  if ready "$name"; then printf '%s already running externally; not adopted\n' "$name"; return; fi
  [[ ! -e "$STATE/$name.pid" && ! -e "$STATE/$name.identity" ]] || fail "stale or unverified PID state for $name; inspect and remove records manually"
  for other in qwen kimi; do
    if owned "$other"; then
      fail "$other has a managed process (PID $pid); stop it first"
    fi
    if (model_info "$other"; listener "$port"); then
      model_info "$other"
      lsof -nP -iTCP:"$port" -sTCP:LISTEN >&2 || true
      fail "$other port $port is occupied; inspect the listener (external processes are never killed)"
    fi
  done
  model_info "$name"
  server=$(llama_server_bin) || return 1
  args=(--alias "$alias" --ctx-size 131072 --flash-attn on --parallel 1 --jinja --no-mmproj --host 127.0.0.1 --port "$port")
  if [[ $name == qwen ]]; then
    model_file=${QWEN_GGUF:-}
    args+=(--load-mode mmap --lazy-mode auto --cache-type-k q8_0 --cache-type-v q8_0 --cache-ram 1024)
  else
    model_file=${KIMI_GGUF:-}
  fi
  if [[ -n $model_file ]]; then [[ -f $model_file ]] || fail "GGUF file missing: $model_file"; args+=(-m "$model_file"); else args+=(-hf "$repo"); fi
  printf 'Starting %s; first launch can download large weights. Log: %s\n' "$name" "$STATE/$name.log" >&2
  nohup "$server" "${args[@]}" </dev/null >>"$STATE/$name.log" 2>&1 &
  local child=$! snapshot
  # Let the shell exec the server before capturing its identity.
  sleep 1
  snapshot=$(identity "$child") || fail "server exited; inspect $STATE/$name.log"
  [[ $snapshot == *llama-server* ]] || fail "cannot identify server PID $child; inspect log and process manually"
  printf '%s\n' "$snapshot" > "$STATE/$name.identity"
  printf '%s\n' "$child" > "$STATE/$name.pid"
  printf '%s launched (PID %s); use wait or status to check readiness\n' "$name" "$child"
}
stop() {
  local name=$1 n
  model_info "$name"; lock
  if ! owned "$name"; then
    if [[ -e "$STATE/$name.pid" || -e "$STATE/$name.identity" ]]; then fail 'PID state is stale or unverified; inspect it manually'; fi
    if ready "$name"; then fail 'external server is not managed; stop it yourself'; fi
    printf '%s is not managed/running\n' "$name"; return
  fi
  kill -TERM "$pid"
  for ((n=0;n<30;n++)); do
    if ! owned "$name"; then
      if kill -0 "$pid" 2>/dev/null && ! ps -p "$pid" -o stat= 2>/dev/null | grep -q "^[[:space:]]*Z"; then fail 'process identity changed; verify manually'; fi
      rm -f "$STATE/$name.pid" "$STATE/$name.identity"
      printf '%s stopped\n' "$name"; return
    fi
    sleep 1
  done
  fail 'server did not stop within 30s; inspect manually (no SIGKILL sent)'
}
cloud_check() {
  need curl; need jq
  [[ ${LLM_OFFLINE:-0} != 1 ]] || fail 'cloud access disabled by LLM_OFFLINE=1'
  [[ -n ${NVIDIA_API_KEY:-} ]] || fail 'export NVIDIA_API_KEY first'
  [[ $NVIDIA_API_KEY =~ ^[a-zA-Z0-9._-]+$ ]] || fail 'unexpected API key characters'
  printf 'Checking NVIDIA with a tiny public prompt; quota/charges may apply.\n' >&2
  # Keep the secret out of curl argv; do not follow redirects or print response bodies.
  local result
  result=$(printf 'header = "Authorization: Bearer %s"\n' "$NVIDIA_API_KEY" | curl -q --config - -fsS --connect-timeout 5 --max-time 90 -H 'Content-Type: application/json' --data '{"model":"moonshotai/kimi-k3.1-pro","messages":[{"role":"user","content":"Say OK."}],"max_tokens":16,"stream":false}' "$NVIDIA_URL/chat/completions") || fail 'NVIDIA Kimi API unavailable, unauthorized, or quota exhausted'
  printf '%s' "$result" | jq -e '(.choices | type == "array") and (.choices | length > 0)' >/dev/null || fail 'NVIDIA returned no completion choice'
  printf 'NVIDIA Kimi probe succeeded\n' >&2
}
choose() {
  case "$1" in
    qwen|kimi-local|kimi-pro-local)
      case "$1" in qwen) name=qwen;; kimi-local) name=kimi;; kimi-pro-local) name=kimi-pro;; esac
      ready "$name" || fail "$name not ready; start it or check tunnel"
      model_info "$name"; printf '%s/%s\n' "$provider" "$alias" ;;
    kimi)
      if ready kimi-pro; then printf 'kimi-pro-local/kimi-k3-pro\n';
      elif ready kimi; then printf 'kimi-local/kimi-linear\n';
      elif owned kimi; then fail 'local Kimi is starting or unhealthy; use wait/status or choose kimi-cloud explicitly';
      else cloud_check; printf 'nvidia/%s\n' "$NVIDIA_MODEL"; fi ;;
    kimi-cloud) cloud_check; printf 'nvidia/%s\n' "$NVIDIA_MODEL" ;;
    *) fail 'choose qwen, kimi, kimi-local, kimi-pro-local or kimi-cloud' ;;
  esac
}
usage() { cat <<'HELP'
Usage: scripts/llm.sh COMMAND [MODEL] [ARGS]
  start qwen|kimi          Launch a single local server (downloads if needed)
  stop qwen|kimi           Stop only a verified, managed server
  status                   List readiness/ownership of all three endpoints
  wait qwen|kimi|kimi-pro  Wait up to 300s for health and exact model ID
  logs qwen|kimi           Follow managed server log
  choose [qwen|kimi|kimi-local|kimi-pro-local|kimi-cloud]
  code [same choices]      Launch OpenCode V2 mini (or run) in current directory
  server-bin               Print the exact source-built llama-server path
  cloud-check              Check NVIDIA with a tiny public prompt
HELP
}
cmd=${1:-help}; target=${2:-qwen}
case "$cmd" in
  start|stop) [[ $# == 2 ]] || fail "$cmd requires a model"; "$cmd" "$target" ;;
  status) need curl; need jq; for name in qwen kimi kimi-pro; do model_info "$name"; state=down; if ready "$name"; then state=ready; elif owned "$name"; then state=starting-or-unhealthy; fi; printf '%-10s port=%s %s\n' "$name" "$port" "$state"; done ;;
  wait) need curl; need jq; model_info "$target"; deadline=$((SECONDS+300)); while (( SECONDS < deadline )); do if ready "$target"; then printf '%s ready\n' "$target"; exit 0; fi; if [[ -e "$STATE/$target.pid" ]] && ! owned "$target"; then fail 'server exited; inspect log'; fi; sleep 1; done; fail 'readiness timeout; inspect logs and retry' ;;
  logs) model_info "$target"; [[ -f "$STATE/$target.log" ]] || fail "no log for $target yet; run start $target successfully first"; exec tail -n 100 -f "$STATE/$target.log" ;;
  server-bin) llama_server_bin ;;
  cloud-check) cloud_check ;;
  choose) need curl; need jq; choose "$target" ;;
  code) need curl; need jq; need opencode; selected=$(choose "$target"); printf 'Selected %s\n' "$selected" >&2; [[ $selected != nvidia/* ]] || printf 'Cloud selected: prompts and repository context may leave this Mac.\n' >&2; export NO_PROXY="127.0.0.1,localhost${NO_PROXY:+,$NO_PROXY}"; export no_proxy="127.0.0.1,localhost${no_proxy:+,$no_proxy}"; if [[ $# -gt 1 ]]; then shift 2; else shift; fi; mode=mini; case "${1:-}" in run|mini) mode=$1; shift;; esac; for arg in "$@"; do case "$arg" in -m|--model|--model=*|-m*|--server|--server=*) fail 'model/server override not permitted; select model with code argument';; esac; done; exec opencode "$mode" --standalone --model "$selected" "$@" ;;
  help|-h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
