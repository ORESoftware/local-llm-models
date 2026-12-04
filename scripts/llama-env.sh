#!/usr/bin/env bash
llama_source_dir() {
  printf '%s\n' "${LLAMA_CPP_DIR:-$HOME/src/llama.cpp-qwen4}"
}
llama_server_bin() {
  local src bin
  src=$(llama_source_dir)
  bin=${LLAMA_SERVER_BIN:-$src/build/bin/llama-server}
  if [[ $bin != /* || ! -f $bin || ! -x $bin ]]; then
    printf 'error: executable llama-server not found at %s\nRun scripts/build-llama.sh, or set LLAMA_SERVER_BIN to an absolute executable path.\n' "$bin" >&2
    return 1
  fi
  printf '%s\n' "$bin"
}
