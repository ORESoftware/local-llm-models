#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$ROOT/llama-env.sh"
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
[[ $# == 0 ]] || die 'Usage: scripts/build-llama.sh'
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || die 'This build helper targets Apple Silicon macOS.'
for tool in git cmake xcode-select sysctl; do
  command -v "$tool" >/dev/null || die "missing $tool; install Xcode command line tools and brew install cmake git openssl@3"
done
xcode-select -p >/dev/null 2>&1 || die 'Install Xcode command line tools with xcode-select --install'
src=$(llama_source_dir)
[[ $src == /* ]] || die 'LLAMA_CPP_DIR must be an absolute path'
jobs=${LLAMA_BUILD_JOBS:-$(sysctl -n hw.logicalcpu)}
[[ $jobs =~ ^[1-9][0-9]*$ ]] || die 'LLAMA_BUILD_JOBS must be a positive integer'
upstream=https://github.com/ggml-org/llama.cpp.git
if [[ ! -e $src ]]; then
  mkdir -p "$(dirname "$src")"
  git clone "$upstream" "$src"
else
  [[ -d $src ]] || die "$src is not a directory"
  top=$(git -C "$src" rev-parse --show-toplevel) || die "$src is not a Git checkout"
  [[ $(cd "$top" && pwd -P) == "$(cd "$src" && pwd -P)" ]] || die 'Source directory is not the checkout root'
  origin=$(git -C "$src" remote get-url origin)
  case "$origin" in
    https://github.com/ggml-org/llama.cpp.git|https://github.com/ggml-org/llama.cpp|git@github.com:ggml-org/llama.cpp.git|ssh://git@github.com/ggml-org/llama.cpp.git) ;;
    *) die "unexpected origin: $origin (will not modify checkout)" ;;
  esac
  [[ $(git -C "$src" symbolic-ref --short HEAD) == master ]] || die 'Switch to a clean upstream master checkout first.'
  [[ -z $(git -C "$src" status --porcelain) ]] || die 'Source checkout has local changes; commit or stash them yourself.'
  git -C "$src" fetch origin master
  git -C "$src" merge-base --is-ancestor HEAD FETCH_HEAD || die 'Local master contains divergent or ahead commits; refusing to change it.'
  git -C "$src" merge --ff-only FETCH_HEAD
fi
args=(-DCMAKE_BUILD_TYPE=Release -DGGML_METAL=ON -DLLAMA_BUILD_SERVER=ON -DLLAMA_OPENSSL=ON)
if [[ -n ${OPENSSL_ROOT_DIR:-} ]]; then
  args+=("-DOPENSSL_ROOT_DIR=$OPENSSL_ROOT_DIR")
elif command -v brew >/dev/null 2>&1 && openssl=$(brew --prefix openssl@3 2>/dev/null) && [[ -d $openssl ]]; then
  args+=("-DOPENSSL_ROOT_DIR=$openssl")
fi
printf 'Building %s using %s jobs. Stop inference servers before rebuilding.\n' "$src" "$jobs" >&2
cmake -S "$src" -B "$src/build" "${args[@]}"
cmake --build "$src/build" --config Release -j "$jobs"
bin=$src/build/bin/llama-server
[[ -x $bin ]] || die "build finished without $bin"
"$bin" --version
git -C "$src" log -1 --oneline
printf 'Source-built server: %s\n' "$bin"
