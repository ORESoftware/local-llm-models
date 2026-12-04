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

# Restrict to documented profiles; avoid numeric overflow and leading-zero ambiguity.
llama_context_size() {
  case "${LLM_CONTEXT_SIZE:-131072}" in
    8192|16384|32768|65536|131072) printf '%s\n' "${LLM_CONTEXT_SIZE:-131072}" ;;
    *) printf 'error: LLM_CONTEXT_SIZE must be 8192, 16384, 32768, 65536 or 131072\n' >&2; return 1 ;;
  esac
}
