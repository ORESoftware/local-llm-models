#!/usr/bin/env bash
# macOS Bash 3.2 compatible; requires curl, jq and lsof for lifecycle operations.
set +x # Never trace credential handling or inherited secrets.
set -euo pipefail
umask 077
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$ROOT/llama-env.sh"
STATE=${LLM_STATE_DIR:-"${XDG_STATE_HOME:-$HOME/.local/state}/local-llm-models"}
NVIDIA_MODEL=moonshotai/kimi-k3.1-pro
NVIDIA_URL=https://integrate.api.nvidia.com/v1
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "missing $1; run scripts/setup.sh"; }
# Explicit arguments are the configuration contract. Ignore ambient llama argument
# variables, which otherwise can add remote sources, sidecars or server options.
llama_clean_env() {
  local key
  clean_env=(env -u NVIDIA_API_KEY)
  while IFS= read -r key; do
    case "$key" in LLAMA_ARG_*) clean_env+=(-u "$key");; esac
  done < <(compgen -e)
  if [[ $1 == inference ]]; then clean_env+=(-u HF_TOKEN -u HUGGING_FACE_HUB_TOKEN); fi
}
model_info() {
  case "$1" in
    qwen) port=18080; alias=qwen4-q6; provider=llamacpp ;;
    kimi) port=18081; alias=kimi-linear; provider=kimi-local ;;
    kimi-pro) port=18082; alias=kimi-k3-pro; provider=kimi-pro-local ;;
    *) fail "unknown model: $1" ;;
  esac
}
model_file_info() {
  local root=${LLM_MODELS_DIR:-$HOME/models}
  [[ $root == /* ]] || fail 'LLM_MODELS_DIR must be absolute'
  case "$1" in
    qwen) download_repo=lmstudio-community/Qwen4-35B-A3B-GGUF; download_dir=$root/qwen4; filename=Qwen4-35B-A3B-Q6_K.gguf; model_file=${QWEN_GGUF:-$download_dir/$filename} ;;
    qwen-uncensored) download_repo=OpenUncensored/Qwen4-35B-A3B-Uncensored-GGUF; download_dir=$root/qwen4; filename=Qwen4-35B-A3B-Uncensored-Q6_K.gguf; model_file=$download_dir/$filename ;;
    kimi) download_repo=bartowski/moonshotai_Kimi-Linear-48B-A3B-Instruct-GGUF; download_dir=$root/kimi-linear; filename=moonshotai_Kimi-Linear-48B-A3B-Instruct-Q4_K_M.gguf; model_file=${KIMI_GGUF:-$download_dir/$filename} ;;
    *) fail 'download supports qwen, qwen-uncensored, kimi or all (full Kimi Pro is for a dedicated server)' ;;
  esac
}
valid_gguf() {
  [[ $1 == /* && -f $1 && -r $1 ]] && [[ $(head -c 4 "$1") == GGUF ]]
}
# Pinned publisher SHA256 values for the exact default files, not Xet hashes.
# Overrides require an explicit expected digest; never assume model identity by filename.
verify_model() {
  local requested=$1 expected=${2:-} actual
  model_file_info "$requested"
  valid_gguf "$model_file" || fail "missing or invalid GGUF: $model_file"
  if [[ -z $expected && $model_file == "$download_dir/$filename" ]]; then
    case "$requested" in
      qwen) expected=b860432fed533a378616651e9b5da6d5c675c0de2ab0a6cfebdcf3999c42ce2b ;;
      kimi) expected=a1a7d865370652221f937163f7e94c99e1f114861335ba4f8666606843f1620f ;;
    esac
  fi
  [[ $expected =~ ^[a-fA-F0-9]{64}$ ]] || fail 'provide the trusted publisher SHA256 as the third argument for this model'
  expected=$(printf '%s' "$expected" | tr '[:upper:]' '[:lower:]')
  printf 'Verifying all bytes of %s (no network)\n' "$model_file" >&2
  command -v python3 >/dev/null 2>&1 || fail 'python3 is required for progress verification; install with brew install python'
  local rc=0
  actual=$(python3 "$ROOT/sha256-progress.py" "$model_file") || rc=$?
  [[ $rc == 0 ]] || return "$rc"
  [[ $actual == "$expected" ]] || fail "SHA256 mismatch: expected $expected; got $actual"
  printf 'SHA256 verified: %s  %s\n' "$actual" "$model_file"
}
smoke_model() (
  local name=$1 mode=${2:-chat} expected context result payload
  case "$mode" in chat|tools) ;; *) fail 'smoke mode must be chat or tools';; esac
  need curl; need jq
  model_info "$name"
  ready "$name" || fail "$name is not healthy or model ID does not match"
  if [[ $name == kimi-pro ]]; then expected=131072; else expected=$(llama_context_size) || exit 1; fi
  context=$(local_get "$port" /props | jq -er -s 'select(length == 1) | .[0].default_generation_settings.n_ctx | select(type == "number" and . > 0 and floor == .)') || fail 'cannot determine actual server context'
  [[ $context == "$expected" ]] || fail "actual context $context differs from configured $expected; reconfigure before OpenCode use"
  printf 'Context verified: %s tokens\n' "$context"
  if [[ $mode == tools ]]; then
    payload=$(jq -nc --arg model "$alias" '{model:$model,messages:[{role:"user",content:"Call the echo_value tool with value exactly 42. Do not answer in text."}],tools:[{type:"function",function:{name:"echo_value",description:"Echo an integer",parameters:{type:"object",properties:{value:{type:"integer"}},required:["value"],additionalProperties:false}}}],tool_choice:{type:"function",function:{name:"echo_value"}},temperature:0,max_tokens:512,stream:false}')
  else
    payload=$(jq -nc --arg model "$alias" '{model:$model,messages:[{role:"user",content:"Say OK."}],temperature:0,max_tokens:128,stream:false}')
  fi
  local status body
  result=$(curl -q --noproxy '*' -sS --connect-timeout 5 --max-time 300 -w '\n%{http_code}' -H 'Content-Type: application/json' --data "$payload" "http://127.0.0.1:$port/v1/chat/completions") || fail "local connection failed; inspect $STATE/$name.log"
  status=${result##*$'\n'}
  body=${result%$'\n'*}
  if [[ $status != 200 ]]; then
    printf 'Local %s completion returned HTTP %s\n' "$name" "$status" >&2
    # Print JSON escaped, not arbitrary terminal control characters from the response.
    if ! printf '%s' "$body" | jq -c -e -s 'select(length == 1) | .[0] | {error: (.error // .)}' >&2; then
      printf 'Response was not valid JSON; see the local server log.\n' >&2
    fi
    fail "local completion failed; inspect $STATE/$name.log"
  fi
  result=$body
  if [[ $mode == tools ]]; then
    printf '%s' "$result" | jq -e -s 'length == 1 and (.[0].error == null) and any(.[0].choices[]?.message.tool_calls[]?; .function.name == "echo_value" and (try (.function.arguments | fromjson | .value == 42) catch false))' >/dev/null || fail 'model did not return the expected structured tool call'
  else
    printf '%s' "$result" | jq -e -s 'length == 1 and (.[0].error == null) and any(.[0].choices[]?; (.message.content | type == "string" and length > 0))' >/dev/null || fail 'model did not generate usable text'
  fi
  printf 'PASS: %s %s inference (local endpoint only)\n' "$name" "$mode"
)
download_model() (
  model_file_info "$1"
  if [[ $model_file != "$download_dir/$filename" ]]; then
    valid_gguf "$model_file" || fail "custom GGUF missing or invalid: $model_file; download it yourself or unset override"
    printf '%s\n' "$model_file"
    exit 0
  fi
  mkdir -p "$download_dir"
  local download_lock="$model_file.download-lock"
  mkdir "$download_lock" 2>/dev/null || fail "download already active or stale lock: $download_lock"
  trap 'rmdir "$download_lock"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if valid_gguf "$model_file"; then printf 'Already downloaded: %s\n' "$model_file"; exit 0; fi
  if [[ -e $model_file || -L $model_file ]]; then fail "existing file or broken link is not GGUF: $model_file; inspect before retrying"; fi
  [[ ${LLM_OFFLINE:-0} != 1 ]] || fail 'offline mode: download requires network access'
  printf 'Downloading %s/%s to %s\n' "$download_repo" "$filename" "$download_dir" >&2
  case "${LLM_DOWNLOAD_BACKEND:-llama}" in
    llama)
      # The native app returns the resolved HF cache path on stdout.
      local server native cached
      server=$(llama_server_bin) || exit 1
      native="$(dirname "$server")/llama"
      [[ -x $native ]] || fail "native llama app not found: $native; rebuild source or set LLM_DOWNLOAD_BACKEND=hf"
      llama_clean_env download
      cached=$("${clean_env[@]}" "$native" download -hf "$download_repo" -hff "$filename" --no-mmproj) || fail 'native download failed; retry or explicitly choose LLM_DOWNLOAD_BACKEND=hf'
      [[ $cached != *$'\n'* && $cached == /* && ${cached##*/} == "$filename" ]] && valid_gguf "$cached" || fail 'native downloader did not return the expected GGUF cache path'
      # Keep the native cache as the sole copy of the weights.
      if [[ $cached != "$model_file" ]]; then
        [[ ! -e $model_file && ! -L $model_file ]] || fail "destination appeared during download: $model_file"
        ln -s "$cached" "$model_file" || fail "cannot create model link: $model_file"
      fi
      ;;
    hf)
      need hf
      env -u NVIDIA_API_KEY hf download "$download_repo" "$filename" --local-dir "$download_dir"
      ;;
    *) fail 'LLM_DOWNLOAD_BACKEND must be llama or hf' ;;
  esac
  valid_gguf "$model_file" || fail "download did not produce a GGUF: $model_file"
  printf 'Downloaded: %s\n' "$model_file"
)
# Only discard state for a recorded PID which has actually disappeared.
# Never signal a PID during cleanup; refuse ambiguous/live or malformed records.
clear_dead_state() {
  local name=$1 old_pid
  if [[ ! -e "$STATE/$name.pid" && ! -e "$STATE/$name.identity" ]]; then return 0; fi
  [[ -f "$STATE/$name.pid" && -f "$STATE/$name.identity" ]] || fail "incomplete state for $name; inspect manually"
  read -r old_pid < "$STATE/$name.pid" || fail "invalid PID record for $name"
  [[ $old_pid =~ ^[1-9][0-9]*$ ]] || fail "invalid PID record for $name"
  if ps -p "$old_pid" -o pid= >/dev/null 2>&1 || kill -0 "$old_pid" 2>/dev/null; then
    fail "unverified/live PID $old_pid for $name; inspect manually"
  fi
  rm -f "$STATE/$name.pid" "$STATE/$name.identity"
  printf 'Cleared exited server state for %s (PID %s)\n' "$name" "$old_pid" >&2
}

local_get() { curl -q --noproxy '*' -fsS --connect-timeout 2 --max-time 4 "http://127.0.0.1:$1$2"; }
ready() (
  model_info "$1"
  local_get "$port" /health 2>/dev/null | jq -e -s 'length == 1 and .[0].status == "ok"' >/dev/null 2>&1 &&
    local_get "$port" /v1/models 2>/dev/null | jq -e -s --arg id "$alias" 'length == 1 and (.[0].data | type == "array") and any(.[0].data[]?; .id == $id)' >/dev/null 2>&1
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
  case "$name" in qwen|kimi) ;; *) fail 'start supports qwen or kimi; full Kimi belongs on a dedicated server' ;; esac
  need lsof; need nohup; need jq; need curl
  model_info "$name"
  model_file_info "$name"
  printf 'Requested local GGUF: %s\n' "$model_file" >&2
  lock
  if owned "$name"; then
    printf '%s already started (PID %s); existing process arguments:\n' "$name" "$pid"
    identity "$pid"
    return
  fi
  if ready "$name"; then printf '%s already running externally; not adopted\n' "$name"; return; fi
  clear_dead_state "$name"
  if listener "$port"; then
    lsof -nP -iTCP:"$port" -sTCP:LISTEN >&2 || true
    fail "$name port $port is occupied; inspect the listener (external processes are never killed)"
  fi
  case "$name" in qwen) other=kimi;; kimi) other=qwen;; esac
  if owned "$other" || (model_info "$other"; listener "$port"); then
    printf 'Warning: %s may already be running. Both endpoints are allowed, but combined memory pressure can be severe; monitor memory_pressure and swap.\n' "$other" >&2
  fi
  server=$(llama_server_bin) || return 1
  local ctx
  ctx=$(llama_context_size) || return 1
  args=(--alias "$alias" --ctx-size "$ctx" --flash-attn on --parallel 1 --jinja --no-mmproj --host 127.0.0.1 --port "$port")
  if [[ $name == qwen ]]; then
    args+=(--load-mode mmap --lazy-mode auto --cache-type-k q8_0 --cache-type-v q8_0 --cache-ram 1024)

  fi
  valid_gguf "$model_file" || fail "GGUF missing or invalid: $model_file; run scripts/llm.sh download $name first"
  args+=(-m "$model_file")
  local log="$STATE/$name.log" archived
  [[ ! -L $log ]] || fail "refusing symlink log: $log"
  if [[ -e $log ]]; then
    [[ -f $log ]] || fail "invalid log file: $log"
    archived=$(mktemp "$STATE/$name.log.previous.XXXXXX")
    mv -f "$log" "$archived" || fail "could not archive old log"
    printf 'Previous log archived: %s\n' "$archived" >&2
  fi
  printf 'Started at %s\nLocal GGUF: %s\nContext: %s\nEndpoint: http://127.0.0.1:%s/v1\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$model_file" "$ctx" "$port" > "$log"
  printf 'Starting %s using %s (context %s, port %s). Log: %s\n' "$name" "$model_file" "$ctx" "$port" "$log" >&2
  llama_clean_env inference
  nohup "${clean_env[@]}" "$server" "${args[@]}" </dev/null >>"$log" 2>&1 &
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
  case "$name" in qwen|kimi) ;; *) fail 'stop supports qwen or kimi only' ;; esac
  model_info "$name"; lock
  if ! owned "$name"; then
    clear_dead_state "$name"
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
  printf '%s' "$result" | jq -e -s 'length == 1 and (.[0].error == null) and (.[0].choices | type == "array") and any(.[0].choices[]?; (.message | type == "object") and (.message.role == "assistant" or .message.role == null) and ((.message.content | type == "string" and length > 0) or (.message.reasoning_content | type == "string" and length > 0)))' >/dev/null 2>&1 || fail 'NVIDIA returned no usable completion choice'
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
      elif [[ -e "$STATE/kimi.pid" || -e "$STATE/kimi.identity" || -d "$STATE/lock" ]]; then fail 'local Kimi may be starting, unhealthy or unverified; use wait/status/stop or choose kimi-cloud explicitly';
      else cloud_check; printf 'nvidia/%s\n' "$NVIDIA_MODEL"; fi ;;
    kimi-cloud) cloud_check; printf 'nvidia/%s\n' "$NVIDIA_MODEL" ;;
    *) fail 'choose qwen, kimi, kimi-local, kimi-pro-local or kimi-cloud' ;;
  esac
}
usage() { cat <<'HELP'
Usage: scripts/llm.sh COMMAND [MODEL] [ARGS]
  download qwen|kimi|all   Native llama download; no inference (hf backend optional)
  download qwen-uncensored Download alternate Qwen variant explicitly
  model-path MODEL         Print expected local GGUF path
  verify MODEL [SHA256]    Read all weights and compare to trusted digest
  smoke qwen|kimi|kimi-pro [chat|tools]  Verify actual context and inference
  start qwen|kimi|all      Launch local GGUF server(s); independent ports
  stop qwen|kimi|all       Stop only verified, managed servers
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
  download) [[ $# == 2 ]] || fail "download requires qwen, qwen-uncensored, kimi or all"; if [[ $target == all ]]; then download_model qwen; download_model kimi; else download_model "$target"; fi ;;
  model-path) model_file_info "$target"; printf '%s\n' "$model_file" ;;
  verify) [[ $# == 2 || $# == 3 ]] || fail 'verify MODEL [SHA256]'; verify_model "$target" "${3:-}" ;;
  smoke) [[ $# == 2 || $# == 3 ]] || fail 'smoke MODEL [chat|tools]'; smoke_model "$target" "${3:-chat}" ;;
  start|stop) [[ $# == 2 ]] || fail "$cmd requires a model"; if [[ $target == all ]]; then ("$cmd" qwen); ("$cmd" kimi); else "$cmd" "$target"; fi ;;
  status) need curl; need jq; for name in qwen kimi kimi-pro; do model_info "$name"; state=down; if ready "$name"; then state=ready; elif owned "$name"; then state=starting-or-unhealthy; fi; printf '%-10s port=%s %s\n' "$name" "$port" "$state"; done ;;
  wait) need curl; need jq; model_info "$target"; deadline=$((SECONDS+300)); while (( SECONDS < deadline )); do if ready "$target"; then printf '%s ready\n' "$target"; exit 0; fi; if [[ -e "$STATE/$target.pid" ]] && ! owned "$target"; then fail 'server exited; inspect log'; fi; sleep 1; done; fail 'readiness timeout; inspect logs and retry' ;;
  logs) model_info "$target"; [[ -f "$STATE/$target.log" ]] || fail "no log for $target yet; run start $target successfully first"; if ! owned "$target"; then printf 'Warning: %s is not a verified running managed process; showing its last launch attempt.\n' "$target" >&2; fi; exec tail -n 100 -f "$STATE/$target.log" ;;
  server-bin) llama_server_bin ;;
  cloud-check) cloud_check ;;
  choose) need curl; need jq; choose "$target" ;;
  code) need curl; need jq; need opencode; selected=$(choose "$target"); printf 'Selected %s\n' "$selected" >&2; [[ $selected != nvidia/* ]] || printf 'Cloud selected: prompts and repository context may leave this Mac.\n' >&2; export NO_PROXY="127.0.0.1,localhost${NO_PROXY:+,$NO_PROXY}"; export no_proxy="127.0.0.1,localhost${no_proxy:+,$no_proxy}"; if [[ $# -gt 1 ]]; then shift 2; else shift; fi; mode=mini; case "${1:-}" in run|mini) mode=$1; shift;; esac; for arg in "$@"; do case "$arg" in -m|--model|--model=*|-m*|--server|--server=*) fail 'model/server override not permitted; select model with code argument';; esac; done; exec opencode "$mode" --standalone --model "$selected" "$@" ;;
  help|-h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
