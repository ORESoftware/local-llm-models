#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
cleanup() {
  for model in qwen kimi; do
    if [[ -f "$TMP/state/$model.pid" ]]; then
      "$ROOT/scripts/llm.sh" stop "$model" >/dev/null 2>&1 || true
    fi
  done
  rm -rf "$TMP"
}
trap cleanup EXIT
export LLM_STATE_DIR="$TMP/state" OPENCODE_CONFIG_DIR="$TMP/config"
export MOCK_DIR="$TMP" NVIDIA_API_KEY=nvapi-test-only
export LLAMA_CPP_DIR="$TMP/source checkout"
unset LLAMA_SERVER_BIN QWEN_GGUF KIMI_GGUF LLM_DOWNLOAD_BACKEND LLM_CONTEXT_SIZE
export LLM_MODELS_DIR="$TMP/models"
mkdir -p "$LLAMA_CPP_DIR/build/bin"
mkdir -p "$TMP/bin" "$LLM_STATE_DIR"
export PATH="$TMP/bin:$PATH"
cat > "$TMP/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -eu
url=${!#}
case "$url" in
  https://integrate.api.nvidia.com/v1/chat/completions)
    cat >/dev/null
    touch "$MOCK_DIR/cloud-called"
    [[ ! -f "$MOCK_DIR/cloud-fail" ]] || exit 22
    if [[ -f "$MOCK_DIR/cloud-malformed" ]]; then echo '{"choices":[{}]}'; else echo '{"choices":[{"message":{"content":"OK"}}]}'; fi ;;
  http://127.0.0.1:*)
    port=${url#http://127.0.0.1:}; port=${port%%/*}
    [[ -f "$MOCK_DIR/$port" ]] || exit 7
    case "$url" in */health) if [[ -f "$MOCK_DIR/unhealthy-$port" ]]; then echo '{"status":"loading"}'; else echo '{"status":"ok"}'; fi;; */v1/models) jq -n --arg id "$(cat "$MOCK_DIR/$port")" '{data:[{id:$id}]}';; */props) jq -n --argjson ctx "$(cat "$MOCK_DIR/context-$port")" '{default_generation_settings:{n_ctx:$ctx}}';; */v1/chat/completions) if [[ -f "$MOCK_DIR/http-error" ]]; then printf '%s\n500\n' '{"error":{"message":"simulated backend failure","type":"server_error"}}'; exit 0; fi; if [[ -f "$MOCK_DIR/tool-response" ]]; then echo '{"choices":[{"message":{"tool_calls":[{"function":{"name":"echo_value","arguments":"{\"value\":42}"}}]}}]}'; elif [[ -f "$MOCK_DIR/bad-response" ]]; then echo '{"choices":[{}]}'; else echo '{"choices":[{"message":{"content":"OK"}}]}'; fi; printf '\n200\n';; *) exit 1;; esac ;;
  *) exit 2 ;;
esac
MOCK
cat > "$TMP/bin/opencode" <<'MOCK'
#!/usr/bin/env bash
case "${1:-}" in mini|run) ;; *) echo "Unrecognized flag on root command" >&2; exit 1;; esac
[[ "$2" == --standalone && "$3" == --model ]] || exit 1
printf '%s\n' "$@" > "$MOCK_DIR/opencode-args"
MOCK
chmod +x "$TMP/bin/"*
llm() { "$ROOT/scripts/llm.sh" "$@"; }
assert_eq() { [[ $1 == "$2" ]] || { printf 'Expected %s, got %s\n' "$2" "$1" >&2; exit 1; }; }
reject() { if "$@" >"$TMP/reject.out" 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi; }
count=0
pass() { count=$((count+1)); printf 'ok %s - %s\n' "$count" "$*"; }
for s in "$ROOT"/scripts/*.sh "$ROOT"/tests/*.sh; do bash -n "$s"; done
pass 'all shell scripts parse'
# Test the built-in HOME paths independently of the test model root.
assert_eq "$(env -u LLM_MODELS_DIR "$ROOT/scripts/llm.sh" model-path qwen)" "$HOME/models/qwen4/Qwen4-35B-A3B-Q6_K.gguf"
assert_eq "$(env -u LLM_MODELS_DIR "$ROOT/scripts/llm.sh" model-path kimi)" "$HOME/models/kimi-linear/moonshotai_Kimi-Linear-48B-A3B-Instruct-Q4_K_M.gguf"
assert_eq "$(llm model-path qwen)" "$LLM_MODELS_DIR/qwen4/Qwen4-35B-A3B-Q6_K.gguf"
assert_eq "$(llm model-path kimi)" "$LLM_MODELS_DIR/kimi-linear/moonshotai_Kimi-Linear-48B-A3B-Instruct-Q4_K_M.gguf"
assert_eq "$(QWEN_GGUF="$TMP/custom-qwen.gguf" llm model-path qwen)" "$TMP/custom-qwen.gguf"
assert_eq "$(KIMI_GGUF="$TMP/custom-kimi.gguf" llm model-path kimi)" "$TMP/custom-kimi.gguf"
pass 'default model directories, model root and explicit overrides'
printf 'kimi-linear' > "$TMP/18081"
assert_eq "$(llm choose kimi)" kimi-local/kimi-linear
[[ ! -e "$TMP/cloud-called" ]]
pass 'local Linear wins without cloud contact'
printf 'kimi-k3-pro' > "$TMP/18082"
assert_eq "$(llm choose kimi)" kimi-pro-local/kimi-k3-pro
[[ ! -e "$TMP/cloud-called" ]]
pass 'self-hosted Pro wins over Linear'
rm "$TMP/18082" "$TMP/18081"
assert_eq "$(llm choose kimi)" nvidia/moonshotai/kimi-k3.1-pro
[[ -e "$TMP/cloud-called" ]]
pass 'unavailable local endpoints trigger NVIDIA probe'
rm "$TMP/cloud-called"
reject env LLM_OFFLINE=1 "$ROOT/scripts/llm.sh" choose kimi
[[ ! -e "$TMP/cloud-called" ]]
pass 'offline mode blocks cloud probe'
reject env -u NVIDIA_API_KEY "$ROOT/scripts/llm.sh" choose kimi
[[ ! -e "$TMP/cloud-called" ]]
pass 'missing API key fails before network call'
touch "$TMP/cloud-fail"
reject llm choose kimi
pass 'NVIDIA API failure is surfaced'
rm "$TMP/cloud-fail"
touch "$TMP/cloud-malformed"
reject llm choose kimi
rm "$TMP/cloud-malformed"
touch "$TMP/cloud-fail"
pass 'malformed NVIDIA response cannot select cloud'
rm "$TMP/cloud-fail" "$TMP/cloud-called"
printf 'wrong-model' > "$TMP/18081"
reject llm choose kimi-local
assert_eq "$(llm choose kimi)" nvidia/moonshotai/kimi-k3.1-pro
pass 'health alone cannot select wrong local model'
rm "$TMP/cloud-called"
printf kimi-linear > "$TMP/18081"
touch "$TMP/unhealthy-18081"
reject llm choose kimi-local
rm "$TMP/unhealthy-18081" "$TMP/18081"
printf '%s\n' "$$" > "$LLM_STATE_DIR/kimi.pid"
printf 'wrong fingerprint\n' > "$LLM_STATE_DIR/kimi.identity"
reject llm choose kimi
[[ ! -e "$TMP/cloud-called" ]]
rm "$LLM_STATE_DIR/kimi.pid" "$LLM_STATE_DIR/kimi.identity"
mkdir "$LLM_STATE_DIR/lock"
reject llm choose kimi
[[ ! -e "$TMP/cloud-called" ]]
rmdir "$LLM_STATE_DIR/lock"
pass 'unhealthy response, ambiguous PID and in-progress lifecycle fail closed'
printf 'qwen4-q6' > "$TMP/18080"
llm code qwen run 'hello world'
assert_eq "$(cat "$TMP/opencode-args")" "$(printf '%s\n' run --standalone --model llamacpp/qwen4-q6 'hello world')"
[[ ! -e "$TMP/cloud-called" ]]
reject llm code qwen --model nvidia/other
pass 'OpenCode V2 run uses subcommand before model flag and rejects model override'
llm code qwen
assert_eq "$(cat "$TMP/opencode-args")" "$(printf '%s\n' mini --standalone --model llamacpp/qwen4-q6)"
llm code qwen mini --prompt 'hello world'
assert_eq "$(cat "$TMP/opencode-args")" "$(printf '%s\n' mini --standalone --model llamacpp/qwen4-q6 --prompt 'hello world')"
reject llm code qwen --server https://example.invalid
pass 'default and explicit interactive mini launch with private server'
printf 131072 > "$TMP/context-18080"
llm smoke qwen
reject llm smoke qwen tools
touch "$TMP/tool-response"
llm smoke qwen tools
rm "$TMP/tool-response"
touch "$TMP/bad-response"
reject llm smoke qwen
rm "$TMP/bad-response"
printf 32768 > "$TMP/context-18080"
reject llm smoke qwen
LLM_CONTEXT_SIZE=32768 llm smoke qwen
reject env LLM_CONTEXT_SIZE=999 "$ROOT/scripts/llm.sh" smoke qwen
pass 'smoke validates actual context, generated text and structured tool arguments'
touch "$TMP/http-error"
reject env LLM_CONTEXT_SIZE=32768 "$ROOT/scripts/llm.sh" smoke qwen
grep -F 'HTTP 500' "$TMP/reject.out" >/dev/null
grep -F 'simulated backend failure' "$TMP/reject.out" >/dev/null
grep -F 'qwen.log' "$TMP/reject.out" >/dev/null
rm "$TMP/http-error"
pass 'smoke preserves the actual local HTTP error and log location'
printf '%s\n' "$$" > "$LLM_STATE_DIR/qwen.pid"
printf 'wrong fingerprint\n' > "$LLM_STATE_DIR/qwen.identity"
reject llm stop qwen
kill -0 "$$"
pass 'stale PID cannot kill unrelated process'
rm "$LLM_STATE_DIR/qwen.pid" "$LLM_STATE_DIR/qwen.identity"
reject llm stop qwen
pass 'externally started server is not stopped'
"$ROOT/scripts/setup.sh" --config-only
jq -e '.model == "llamacpp/qwen4-q6" and (.providers | length == 4)' "$OPENCODE_CONFIG_DIR/opencode.json" >/dev/null
jq -e '.providers.llamacpp.settings.baseURL == "http://127.0.0.1:18080/v1" and .providers["kimi-local"].settings.baseURL == "http://127.0.0.1:18081/v1" and .providers["kimi-pro-local"].settings.baseURL == "http://127.0.0.1:18082/v1"' "$OPENCODE_CONFIG_DIR/opencode.json" >/dev/null
pass 'fresh configuration installed with all three new ports'
jq '.model="other/model" | .providers.other={"name":"Existing"} | .custom="preserved"' "$OPENCODE_CONFIG_DIR/opencode.json" > "$TMP/new"
mv "$TMP/new" "$OPENCODE_CONFIG_DIR/opencode.json"
"$ROOT/scripts/setup.sh" --config-only
jq -e '.model == "other/model" and .providers.other.name == "Existing" and .custom == "preserved" and (.providers | length == 5)' "$OPENCODE_CONFIG_DIR/opencode.json" >/dev/null
compgen -G "$OPENCODE_CONFIG_DIR/opencode.json.backup.*" >/dev/null
pass 'existing settings preserved and backup created'
jq '.providers.llamacpp.name="different"' "$OPENCODE_CONFIG_DIR/opencode.json" > "$TMP/new"
mv "$TMP/new" "$OPENCODE_CONFIG_DIR/opencode.json"
cp "$OPENCODE_CONFIG_DIR/opencode.json" "$TMP/before"
reject "$ROOT/scripts/setup.sh" --config-only
cmp "$TMP/before" "$OPENCODE_CONFIG_DIR/opencode.json"
pass 'conflicting provider rejected without modification'
"$ROOT/scripts/setup.sh" --config-only --replace-managed
jq -e '.providers.llamacpp.name == "Qwen 4 Q6 - 51 GB - Local" and .providers.other.name == "Existing" and .model == "other/model"' "$OPENCODE_CONFIG_DIR/opencode.json" >/dev/null
pass 'explicit managed replacement preserves unrelated settings'
LLM_CONTEXT_SIZE=32768 "$ROOT/scripts/setup.sh" --config-only --replace-managed
jq -e '.providers.llamacpp.models["qwen4-q6"].limit.context == 32768 and .providers["kimi-local"].models["kimi-linear"].limit.context == 32768 and .providers.nvidia.models["moonshotai/kimi-k3.1-pro"].limit.context == 131072' "$OPENCODE_CONFIG_DIR/opencode.json" >/dev/null
LLM_CONTEXT_SIZE=8192 "$ROOT/scripts/setup.sh" --config-only --replace-managed
jq -e '.providers.llamacpp.models["qwen4-q6"].limit.output == 4096' "$OPENCODE_CONFIG_DIR/opencode.json" >/dev/null
reject env LLM_CONTEXT_SIZE=0008192 "$ROOT/scripts/setup.sh" --config-only --replace-managed
"$ROOT/scripts/setup.sh" --config-only --replace-managed
pass 'context profiles synchronize both local providers while cloud stays unchanged'
cp "$OPENCODE_CONFIG_DIR/opencode.json" "$TMP/before"
mkdir "$OPENCODE_CONFIG_DIR/.local-llm-config.lock"
reject "$ROOT/scripts/setup.sh" --config-only --replace-managed
rmdir "$OPENCODE_CONFIG_DIR/.local-llm-config.lock"
cmp "$TMP/before" "$OPENCODE_CONFIG_DIR/opencode.json"
printf '{}\n{}\n' > "$OPENCODE_CONFIG_DIR/opencode.json"
reject "$ROOT/scripts/setup.sh" --config-only --replace-managed
assert_eq "$(cat "$OPENCODE_CONFIG_DIR/opencode.json")" "$(printf '{}\n{}')"
cp "$TMP/before" "$OPENCODE_CONFIG_DIR/opencode.json"
pass 'concurrent config writes and multi-document JSON refused'
rm -f "$TMP/18080"
cat > "$TMP/bin/lsof" <<'MOCK'
#!/usr/bin/env bash
for arg in "$@"; do
  case "$arg" in
    -iTCP:*) port=${arg#-iTCP:}
      if [[ -f "$MOCK_DIR/listener-$port" ]]; then
        printf '1234\n'; exit 0
      fi ;;
  esac
done
exit 1
MOCK
cat > "$TMP/bin/llama-server" <<'MOCK'
#!/usr/bin/env bash
set -eu
trap 'exit 0' TERM
[[ -z ${LLAMA_ARG_HF_REPO+x} && -z ${LLAMA_ARG_HOST+x} && -z ${HF_TOKEN+x} && -z ${NVIDIA_API_KEY+x} ]] || exit 77
printf '%s\n' "$@" > "$MOCK_DIR/llama-args"
while :; do sleep 0.2; done
MOCK
chmod +x "$TMP/bin/lsof" "$TMP/bin/llama-server"
reject llm server-bin
reject llm start qwen
[[ ! -e "$LLM_STATE_DIR/qwen.pid" ]]
pass 'missing source binary refuses PATH fallback'
cp "$TMP/bin/llama-server" "$LLAMA_CPP_DIR/build/bin/llama-server"
assert_eq "$(llm server-bin)" "$LLAMA_CPP_DIR/build/bin/llama-server"
assert_eq "$(LLAMA_SERVER_BIN="$TMP/bin/llama-server" llm server-bin)" "$TMP/bin/llama-server"
reject env LLAMA_SERVER_BIN=relative/llama-server "$ROOT/scripts/llm.sh" server-bin
pass 'source path and explicit absolute binary override'
touch "$TMP/listener-18080"
reject llm start qwen
grep -F 'qwen port 18080 is occupied' "$TMP/reject.out" >/dev/null
reject llm logs qwen
grep -F 'no log for qwen yet' "$TMP/reject.out" >/dev/null
[[ ! -e "$LLM_STATE_DIR/qwen.pid" ]]
rm "$TMP/listener-18080"
pass 'new port conflict diagnosed without launching or killing anything'
touch "$TMP/listener-8080" "$TMP/listener-8081"
reject llm start qwen
grep -F 'download qwen first' "$TMP/reject.out" >/dev/null
[[ ! -e "$LLM_STATE_DIR/qwen.pid" ]]
pass 'startup requires weights and never downloads implicitly'
cat > "$TMP/bin/hf" <<'MOCK'
#!/usr/bin/env bash
set -eu
[[ $# == 5 && $1 == download && $4 == --local-dir ]] || exit 1
printf '%s/%s\n' "$2" "$3" >> "$MOCK_DIR/hf-downloads"
[[ ! -e "$MOCK_DIR/hf-fail" ]] || exit 1
printf 'GGUFmock' > "$5/$3"
MOCK
chmod +x "$TMP/bin/hf"
touch "$TMP/hf-fail"
reject env LLM_DOWNLOAD_BACKEND=hf "$ROOT/scripts/llm.sh" download qwen
[[ ! -e "$(llm model-path qwen)" ]]
rm "$TMP/hf-fail" "$TMP/hf-downloads"
LLM_DOWNLOAD_BACKEND=hf llm download all
assert_eq "$(cat "$TMP/hf-downloads")" "$(printf '%s\n' 'lmstudio-community/Qwen4-35B-A3B-GGUF/Qwen4-35B-A3B-Q6_K.gguf' 'bartowski/moonshotai_Kimi-Linear-48B-A3B-Instruct-GGUF/moonshotai_Kimi-Linear-48B-A3B-Instruct-Q4_K_M.gguf')"
[[ ! -e "$LLM_STATE_DIR/qwen.pid" && ! -e "$LLM_STATE_DIR/kimi.pid" ]]
llm download all
assert_eq "$(wc -l < "$TMP/hf-downloads" | tr -d ' ')" 2
pass 'exact downloads are independent, retryable and idempotent'
digest=$(printf GGUFmock | shasum -a 256 | cut -d ' ' -f 1)
llm verify qwen "$digest"
reject llm verify qwen
reject llm verify qwen invalid
cp "$(llm model-path qwen)" "$TMP/custom.gguf"
QWEN_GGUF="$TMP/custom.gguf" llm verify qwen "$digest"
reject env QWEN_GGUF="$TMP/custom.gguf" "$ROOT/scripts/llm.sh" verify qwen
printf changed >> "$TMP/custom.gguf"
reject env QWEN_GGUF="$TMP/custom.gguf" "$ROOT/scripts/llm.sh" verify qwen "$digest"
pass 'full-file hash verifies bytes and rejects tampering and unidentified overrides'
# Check a file spanning multiple read chunks, including a short final chunk.
python3 - "$TMP/progress.gguf" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"GGUF")
    f.write(b"\x9a" * (17 * 1024 * 1024 + 13))
PY
expected_progress=$(shasum -a 256 < "$TMP/progress.gguf" | cut -d ' ' -f 1)
actual_progress=$(python3 "$ROOT/scripts/sha256-progress.py" "$TMP/progress.gguf" 2>"$TMP/progress.log")
assert_eq "$actual_progress" "$expected_progress"
grep -F '0.00%' "$TMP/progress.log" >/dev/null
grep -F '100.00%' "$TMP/progress.log" >/dev/null
grep -F 'MB/s' "$TMP/progress.log" >/dev/null
grep -F 'ETA' "$TMP/progress.log" >/dev/null
QWEN_GGUF="$TMP/progress.gguf" llm verify qwen "$expected_progress" >"$TMP/progress.out" 2>"$TMP/progress.log"
grep -F 'SHA256 verified:' "$TMP/progress.out" >/dev/null
grep -F '100.00%' "$TMP/progress.log" >/dev/null
reject python3 "$ROOT/scripts/sha256-progress.py" "$TMP/does-not-exist"
touch "$TMP/empty.gguf"
reject python3 "$ROOT/scripts/sha256-progress.py" "$TMP/empty.gguf"
pass 'streaming SHA256 progress is separate from digest and covers all chunks'
# Native backend uses the exact repository/file and links to its returned cache.
cat > "$LLAMA_CPP_DIR/build/bin/llama" <<'MOCK'
#!/usr/bin/env bash
set -eu
[[ $# == 6 && $1 == download && $2 == -hf && $4 == -hff && $6 == --no-mmproj ]]
[[ -z ${LLAMA_ARG_HF_REPO+x} && -z ${NVIDIA_API_KEY+x} ]] || exit 77
printf '%s/%s\n' "$3" "$5" >> "$MOCK_DIR/native-downloads"
[[ ! -e "$MOCK_DIR/native-fail" ]] || exit 1
mkdir -p "$MOCK_DIR/cache"
printf GGUFmock > "$MOCK_DIR/cache/$5"
printf '%s\n' "$MOCK_DIR/cache/$5"
MOCK
chmod +x "$LLAMA_CPP_DIR/build/bin/llama"
mkdir -p "$TMP/native-models"
touch "$TMP/native-fail"
reject env LLM_MODELS_DIR="$TMP/native-models" "$ROOT/scripts/llm.sh" download qwen
[[ ! -e "$TMP/native-models/qwen4/Qwen4-35B-A3B-Q6_K.gguf" ]]
rm "$TMP/native-fail" "$TMP/native-downloads"
LLAMA_ARG_HF_REPO=wrong/repo LLM_MODELS_DIR="$TMP/native-models" llm download all
LLM_MODELS_DIR="$TMP/native-models" llm download qwen-uncensored
assert_eq "$(cat "$TMP/native-downloads")" "$(printf '%s\n' 'lmstudio-community/Qwen4-35B-A3B-GGUF/Qwen4-35B-A3B-Q6_K.gguf' 'bartowski/moonshotai_Kimi-Linear-48B-A3B-Instruct-GGUF/moonshotai_Kimi-Linear-48B-A3B-Instruct-Q4_K_M.gguf' 'OpenUncensored/Qwen4-35B-A3B-Uncensored-GGUF/Qwen4-35B-A3B-Uncensored-Q6_K.gguf')"
for variant in qwen kimi qwen-uncensored; do
  path=$(LLM_MODELS_DIR="$TMP/native-models" llm model-path "$variant")
  [[ -L $path && $(head -c 4 "$path") == GGUF ]]
done
LLM_MODELS_DIR="$TMP/native-models" llm download all
assert_eq "$(wc -l < "$TMP/native-downloads" | tr -d ' ')" 3
[[ ! -e "$LLM_STATE_DIR/qwen.pid" && ! -e "$LLM_STATE_DIR/kimi.pid" ]]
pass 'native download uses exact file, reuses cache via links and keeps variants separate'
mkdir -p "$TMP/blocked-models/qwen4"
blocked="$TMP/blocked-models/qwen4/Qwen4-35B-A3B-Q6_K.gguf"
mkdir "$blocked.download-lock"
reject env LLM_MODELS_DIR="$TMP/blocked-models" "$ROOT/scripts/llm.sh" download qwen
rmdir "$blocked.download-lock"
ln -s "$TMP/missing-cache" "$blocked"
reject env LLM_MODELS_DIR="$TMP/blocked-models" "$ROOT/scripts/llm.sh" download qwen
[[ -L $blocked && ! -e $blocked ]]
rm "$blocked"
reject env LLM_OFFLINE=1 LLM_MODELS_DIR="$TMP/blocked-models" "$ROOT/scripts/llm.sh" download qwen
[[ ! -e "$blocked.download-lock" && ! -e $blocked ]]
assert_eq "$(wc -l < "$TMP/native-downloads" | tr -d ' ')" 3
pass 'download lock, broken links and offline mode prevent unintended writes or network'
# Simulate a previously exited process without signalling any process.
printf '99999999\n' > "$LLM_STATE_DIR/qwen.pid"
printf 'previous process\n' > "$LLM_STATE_DIR/qwen.identity"
LLAMA_ARG_HF_REPO=wrong/repo LLAMA_ARG_HOST=0.0.0.0 HF_TOKEN=test-only llm start qwen
[[ -s "$LLM_STATE_DIR/qwen.pid" ]]
grep -F "$LLAMA_CPP_DIR/build/bin/llama-server" "$LLM_STATE_DIR/qwen.identity" >/dev/null
assert_eq "$(grep -A1 '^--ctx-size$' "$TMP/llama-args" | tail -1)" 131072
assert_eq "$(grep -A1 '^-m$' "$TMP/llama-args" | tail -1)" "$(llm model-path qwen)"
if grep -Fx -- '-hf' "$TMP/llama-args"; then exit 1; fi
assert_eq "$(grep -A1 '^--host$' "$TMP/llama-args" | tail -1)" 127.0.0.1
assert_eq "$(grep -A1 '^--port$' "$TMP/llama-args" | tail -1)" 18080
pass 'managed server launched on new port despite occupied legacy ports'
qpid=$(cat "$LLM_STATE_DIR/qwen.pid")
printf 'old remote model error\n' > "$LLM_STATE_DIR/kimi.log"
llm start kimi
kpid=$(cat "$LLM_STATE_DIR/kimi.pid")
[[ $qpid != "$kpid" ]]
kill -0 "$qpid" "$kpid"
assert_eq "$(grep -A1 '^-m$' "$TMP/llama-args" | tail -1)" "$(llm model-path kimi)"
assert_eq "$(grep -A1 '^--port$' "$TMP/llama-args" | tail -1)" 18081
grep -F "Local GGUF: $(llm model-path kimi)" "$LLM_STATE_DIR/kimi.log" >/dev/null
if grep -F 'old remote model error' "$LLM_STATE_DIR/kimi.log"; then exit 1; fi
grep -F 'old remote model error' "$LLM_STATE_DIR"/kimi.log.previous.* >/dev/null
pass 'both managed models run independently with exact local files and fresh logs'
llm stop qwen
[[ ! -e "$LLM_STATE_DIR/qwen.pid" ]]
kill -0 "$kpid"
pass 'stopping Qwen leaves Kimi running'
# Reproduce starting Qwen while Kimi is already managed.
llm start qwen
assert_eq "$(grep -A1 '^-m$' "$TMP/llama-args" | tail -1)" "$(llm model-path qwen)"
assert_eq "$(grep -A1 '^--port$' "$TMP/llama-args" | tail -1)" 18080
grep -F "Local GGUF: $(llm model-path qwen)" "$LLM_STATE_DIR/qwen.log" >/dev/null
kill -0 "$kpid"
llm stop qwen
kill -0 "$kpid"
pass 'Qwen can start while Kimi runs, using the verified Qwen directory'
rm -f "$TMP/cloud-called"
reject llm choose kimi
[[ ! -e "$TMP/cloud-called" ]]
llm stop kimi
pass 'managed Kimi loading blocks cloud fallback'
LLM_CONTEXT_SIZE=32768 llm start kimi
assert_eq "$(grep -A1 '^--ctx-size$' "$TMP/llama-args" | tail -1)" 32768
llm stop kimi
pass 'context override reaches actual server arguments'
LLM_CONTEXT_SIZE=8192 llm start all
kill -0 "$(cat "$LLM_STATE_DIR/qwen.pid")" "$(cat "$LLM_STATE_DIR/kimi.pid")"
llm stop all
[[ ! -e "$LLM_STATE_DIR/qwen.pid" && ! -e "$LLM_STATE_DIR/kimi.pid" ]]
pass 'start and stop all manage both independent endpoints'
printf '1..%s\n' "$count"
