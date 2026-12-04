#!/usr/bin/env bash
# Explicit opt-in on a suitably provisioned dedicated server. Never auto-download.
set -euo pipefail
[[ ${1:-} == --confirm-dedicated-server && $# == 2 ]] || { echo 'Usage: kimi-pro-server.sh --confirm-dedicated-server /path/to/first-shard.gguf' >&2; exit 2; }
[[ -f $2 ]] || { echo 'First GGUF shard not found' >&2; exit 1; }
if [[ $(uname -s) == Darwin ]]; then
  bytes=$(sysctl -n hw.memsize)
  (( bytes >= 640000000000 )) || { echo 'Insufficient unified memory for this model; refusing launch.' >&2; exit 1; }
fi
exec llama-server -m "$2" --alias kimi-k3-pro --ctx-size 131072 --n-gpu-layers 999 --parallel 1 --jinja --no-mmproj --host 127.0.0.1 --port 18082
