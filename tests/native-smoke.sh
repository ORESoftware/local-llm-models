#!/usr/bin/env bash
# Real, small-model integration test; does not exercise heavyweight model quality.
set +x
set -euo pipefail
umask 077
[[ $# == 1 && $1 == /* && -x $1/llama && -x $1/llama-server ]] || { echo 'Usage: tests/native-smoke.sh /absolute/llama/build/bin' >&2; exit 2; }
bin=$1
tmp=$(mktemp -d)
child=
cleanup() {
  if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
unset NVIDIA_API_KEY HF_TOKEN HUGGING_FACE_HUB_TOKEN
while IFS= read -r key; do case "$key" in LLAMA_ARG_*) unset "$key";; esac; done < <(compgen -e)
export LLAMA_CACHE="$tmp/cache"
repo=ggml-org/tiny-llamas
filename=stories15M-q4_0.gguf
sha=6151b1929d7f5aa3385d9ddef3393e55587c0a55de661562322bc51dfda93a04
path=$("$bin/llama" download -hf "$repo" -hff "$filename" --no-mmproj)
[[ $path == "$LLAMA_CACHE/"* && ${path##*/} == "$filename" && -f $path ]] || { echo 'Unexpected native download path' >&2; exit 1; }
actual=$(shasum -a 256 < "$path")
[[ ${actual%% *} == "$sha" ]] || { echo 'Fixture SHA256 mismatch' >&2; exit 1; }
printf 'PASS native downloader and complete fixture SHA256\n'
# Repeat uses the same cache. No claim about exact network bytes transferred.
again=$("$bin/llama" download -hf "$repo" -hff "$filename" --no-mmproj)
[[ $again == "$path" ]] || { echo 'Cache path changed' >&2; exit 1; }
port=19090
# CI runner is isolated; reject an occupied port rather than adopt another server.
python3 - "$port" <<'PY'
import socket, sys
with socket.socket() as s:
    s.bind(("127.0.0.1", int(sys.argv[1])))
PY
"$bin/llama-server" -m "$path" --host 127.0.0.1 --port "$port" --alias native-fixture --ctx-size 256 --parallel 1 --n-gpu-layers 0 --no-mmproj >"$tmp/server.log" 2>&1 &
child=$!
url=http://127.0.0.1:$port
ready=0
for ((i=0;i<120;i++)); do
  kill -0 "$child" 2>/dev/null || { cat "$tmp/server.log" >&2; exit 1; }
  if curl -q --noproxy '*' -fsS --max-time 2 "$url/health" 2>/dev/null | jq -e '.status == "ok"' >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
[[ $ready == 1 ]] || { cat "$tmp/server.log" >&2; exit 1; }
curl -q --noproxy '*' -fsS "$url/v1/models" | jq -e 'any(.data[]?; .id == "native-fixture")' >/dev/null
curl -q --noproxy '*' -fsS "$url/props" | jq -e '.default_generation_settings.n_ctx == 256' >/dev/null
curl -q --noproxy '*' -fsS --max-time 60 -H 'Content-Type: application/json' --data '{"prompt":"Once upon a time","n_predict":16,"temperature":0,"stream":false}' "$url/completion" | jq -e '(.content | type == "string" and length > 0) and (.tokens_predicted > 0)' >/dev/null
printf 'PASS actual CPU token generation and server context/model identity\n'
