# Local LLM models for OpenCode

A local-first coding environment for an Apple Silicon MacBook Pro (M5 Pro, 48 GB unified memory), with llama.cpp, Qwen 4 and Kimi. OpenCode stays in your project directory; heavyweight inference runs in separate loopback-only servers. All models are configured for a **128K (131,072-token) total context** with up to 16,384 output tokens. The 128K fit and tool-calling behavior require testing on the target machine; these are not guaranteed by the configuration alone.

## Architecture

```mermaid
flowchart TD
    OC[OpenCode] --> Q[Qwen 4 Q6_K / localhost:18080]
    OC --> R[Kimi session launcher]
    R -->|first: ready| P[Self-hosted Kimi Pro / localhost:18082]
    R -->|second: ready| L[Kimi Linear / localhost:18081]
    R -->|neither ready| N[NVIDIA NIM / remote API]
    Q --> M[Mac Metal + SSD]
    L --> M
    P --> S[Dedicated GPU server via SSH]
```

| Model | Approx. weight disk size | Endpoint | Inference fees |
|---|---:|---|---|
| Qwen4-35B-A3B Q6_K | 51 GB | `127.0.0.1:18080` | None |
| Kimi Linear 48B A3B Q4_K_M | 30 GB | `127.0.0.1:18081` | None |
| Kimi K3.1 Pro IQ1_S | 593 GB | `127.0.0.1:18082` (SSH tunnel) | None to provider; server costs apply |
| Kimi K3.1 Pro NVIDIA | No local weights | NVIDIA NIM | Account quota/pricing; not guaranteed free or available |

**Run only one heavyweight model on the Mac at a time.** The Qwen publisher describes lazy SSD loading of embedding weights, reducing resident model weight memory. KV cache, Metal buffers, macOS and your build tools consume additional memory. Even Qwen alone at 128K may exceed usable memory. Full Kimi Pro does not fit on this laptop.

## Quick start (macOS)

Install [Homebrew](https://brew.sh/) if needed, then:

```bash
git clone https://github.com/ORESoftware/local-llm-models.git
cd local-llm-models
./scripts/setup.sh
./scripts/llm.sh download all
./scripts/llm.sh start qwen
./scripts/llm.sh logs qwen   # Ctrl-C exits the log viewer, not the server
# In another terminal, from this checkout:
./scripts/llm.sh wait qwen
./scripts/llm.sh code qwen
```

If using the supplied ZIP before repository publication, unzip and run the same commands from the extracted `local-llm-models` directory instead of cloning.

Setup installs missing `cmake`, `git`, `openssl@3`, `opencode`, and `jq` via Homebrew and builds upstream llama.cpp from source in `~/src/llama.cpp-qwen4`. It does not download model weights; run the explicit download command before starting a server. `curl`, `lsof`, `ps` and Bash are included with macOS. Reserve approximately 100 GB free SSD space for both local models plus cache/headroom. The launcher uses the source-built binary, not the older Homebrew binary. Check upstream help for the model's lazy-loading flags. No need for Ollama or a cloud subscription to use local models.

The config uses OpenCode **V2**. Setup writes or merges `~/.config/opencode/opencode.json` (honoring `OPENCODE_CONFIG_DIR` and `XDG_CONFIG_HOME`); existing strict V2 JSON is backed up. Existing unrelated providers and default model are preserved. Conflicting provider IDs, legacy `provider` config, and JSONC files are refused rather than silently overwritten. If your existing V2 config contains earlier versions of these four provider entries, opt in to replacing only those entries:

```bash
./scripts/setup.sh --config-only --replace-managed
```

For JSONC or V1, merge `config/opencode.json` manually after migrating to V2. The wrapper explicitly selects its requested model, regardless of your existing default. OpenCode V2 does not accept --model on the bare root command. The launcher defaults to `opencode mini --standalone --model <provider/model>` (minimal interactive UI), and uses `opencode run --standalone --model <provider/model>` for explicit `run` requests. Standalone mode ensures the private server inherits the current environment. For the full-screen interface use `opencode --standalone` and select the model manually with `/models`; do not pass --model to the root command. Project-specific configuration can still override provider settings; inspect it before using the wrapper with confidential data.

## llama.cpp source build and updates (Apple Silicon)

The checkout is `~/src/llama.cpp-qwen4`; the binary is `~/src/llama.cpp-qwen4/build/bin/llama-server`. Setup invokes the source build helper automatically. If necessary install Xcode command line tools first.

```bash
xcode-select --install
brew install cmake git openssl@3
./scripts/build-llama.sh
./scripts/llm.sh server-bin
"$(./scripts/llm.sh server-bin)" --version
```

Equivalent manual build (clone only if absent):

```bash
mkdir -p ~/src
cd ~/src
git clone https://github.com/ggml-org/llama.cpp.git llama.cpp-qwen4
cd llama.cpp-qwen4
cmake -B build -DCMAKE_BUILD_TYPE=Release -DGGML_METAL=ON -DLLAMA_BUILD_SERVER=ON -DLLAMA_OPENSSL=ON
cmake --build build --config Release -j "$(sysctl -n hw.logicalcpu)"
```

Stop local inference servers before rebuilding. Run `./scripts/build-llama.sh` again to fetch upstream master and rebuild incrementally. It refuses dirty, divergent, non-master or unrelated checkouts. It does not install over Homebrew or modify PATH. The build prints the exact commit and version. Set `LLAMA_BUILD_JOBS=8` for fewer compiler jobs, `LLAMA_CPP_DIR` for another absolute checkout path, or `LLAMA_SERVER_BIN` to explicitly select an absolute executable. Otherwise the launcher fails if the source-built binary is missing, with no PATH fallback. The dedicated Kimi Pro server helper still uses that server's own llama-server on PATH.

Already built manually at the default path? Use `./scripts/setup.sh --config-only --replace-managed`, then `./scripts/llm.sh start qwen`. Download the weights explicitly before starting; model quantizations and 128K context are unchanged.

## Run from any project

Use an absolute path to the launcher, or create a shell alias (replace the example path with your checkout):

```bash
alias llm="$HOME/src/local-llm-models/scripts/llm.sh"
cd ~/path/to/your/project
llm code qwen
llm code kimi
```

`llm code kimi` selects once at session start: healthy self-hosted Kimi Pro first, then healthy Mac-hosted Kimi Linear, then NVIDIA if the local endpoints are unavailable. It requires `/health` and the expected exact ID in `/v1/models`; it does not merely check whether a port is open. A managed Linear process still loading or unhealthy blocks automatic cloud fallback, so you can inspect it rather than inadvertently sending data off-machine. It never retries failed local prompts remotely mid-session. If NVIDIA is selected, it first performs a tiny public completion probe; this may use quota or cost money. The launcher fails if the API key is missing or the probe fails. For explicit choice, use `llm code kimi-local`, `llm code kimi-pro-local`, or `llm code kimi-cloud`.

```bash
llm choose kimi                         # show selected model; may probe NVIDIA
LLM_OFFLINE=1 llm code kimi             # local-only Kimi routing; fail if absent
llm code qwen run 'Explain this repo'   # non-interactive OpenCode run
```

`LLM_OFFLINE=1` disables cloud selection/probes **in this launcher**, not all OpenCode networking, MCP tools, plugins or manual model switching. For fully offline inference, use already-downloaded model files and disconnect networking as appropriate. Do not manually switch to cloud for confidential code. A cloud selection can send prompts, file contents and tool context to the provider. Review its terms first.

## Local server control

Ports 18080 (Qwen), 18081 (Kimi Linear), and 18082 (Kimi Pro) are dedicated to this environment. Older versions used 8080–8082, which can conflict with unrelated services. After pulling this update, run `./scripts/setup.sh --config-only --replace-managed` to migrate the four managed OpenCode providers. Stop any old managed inference servers before starting the new ones; external processes are never terminated by these scripts. If you use an SSH tunnel for Kimi Pro, update both tunnel endpoints to 18082 (or explicitly map the new local port to your old server port).

```bash
lsof -nP -iTCP:18080 -iTCP:18081 -iTCP:18082 -sTCP:LISTEN
```


```bash
llm status
llm start qwen
llm wait qwen
llm logs qwen
llm stop qwen
llm start kimi
llm wait kimi
llm code kimi
llm stop kimi
```

Server defaults: one parallel session, text-only, Metal auto-selection, 128K context. Qwen additionally uses memory-mapped weights, lazy loading, flash attention, Q8 KV caches and a 1 GiB prompt cache limit. Both local servers bind only to `127.0.0.1`. Server lifecycle is serialized with a directory lock. The script never kills externally launched processes; it verifies PID and process identity before sending TERM, and never escalates automatically to KILL. If an unrelated server occupies a model port, stop it yourself. A stale PID record or lock requires inspection before manually removing it; don't remove a live server's record/lock. State and logs default to `~/.local/state/local-llm-models/` (or `LLM_STATE_DIR`). `wait` allows roughly five minutes for initialization. Download progress is separate. An exited recorded PID is cleared without signalling any process; ambiguous or live PID records are refused.

## Download models without inference

```bash
./scripts/llm.sh download qwen
./scripts/llm.sh download kimi
# Or download both:
./scripts/llm.sh download all
```

The current ggml-org listing returned by llama.cpp omitted Q6_K. Use the explicitly named 51.3 GB LM Studio community quantization instead (same base model and Q6_K quantization, different publisher). Kimi uses the 30.1 GB Bartowski Q4_K_M. The default downloader uses the source-built `llama download` subcommand (present in upstream commit 16daf82ee) with an exact filename via `-hff`. It never launches inference. It links the resolved native HF cache file into the requested model directory without duplicating the weights. Keep the cache intact; deleting the backing cache file breaks the link. Download speed depends on the CDN and network, not just the client.

```bash
# Same native downloader as llama-server -hf, without loading weights:
~/src/llama.cpp-qwen4/build/bin/llama download \
  -hf OpenUncensored/Qwen4-35B-A3B-Uncensored-GGUF \
  -hff Qwen4-35B-A3B-Uncensored-Q6_K.gguf --no-mmproj

# Explicit alternate variant; do not replace the standard model:
./scripts/llm.sh download qwen-uncensored
QWEN_GGUF="$(./scripts/llm.sh model-path qwen-uncensored)" ./scripts/llm.sh start qwen
```

The alternate model is saved at `~/models/qwen4/Qwen4-35B-A3B-Uncensored-Q6_K.gguf`. The original Qwen default remains unchanged. If the native downloader is unavailable, explicitly select the HF CLI backend (install it first with `brew install uv; uv tool install huggingface_hub`):

```bash
LLM_DOWNLOAD_BACKEND=hf ./scripts/llm.sh download all
```

```bash
hf download lmstudio-community/Qwen4-35B-A3B-GGUF Qwen4-35B-A3B-Q6_K.gguf --local-dir ~/models/qwen4
hf download bartowski/moonshotai_Kimi-Linear-48B-A3B-Instruct-GGUF moonshotai_Kimi-Linear-48B-A3B-Instruct-Q4_K_M.gguf --local-dir ~/models/kimi-linear
```

The built-in paths (no exports required) are:

- Qwen: `~/models/qwen4/Qwen4-35B-A3B-Q6_K.gguf`
- Kimi Linear: `~/models/kimi-linear/moonshotai_Kimi-Linear-48B-A3B-Instruct-Q4_K_M.gguf`
- Full Kimi K3.1 Pro: `~/models/kimi3.1/` on a dedicated server only.

These match files downloaded manually (including with aria2); finish the download and rename any `.part` file before starting. If you already downloaded Kimi Linear to the previous `~/models/kimi/` directory, move the completed file to the new directory or set `KIMI_GGUF` explicitly. No model is moved or deleted automatically.

Use `llm model-path qwen` or `llm model-path kimi` to locate weights. Startup always uses `-m` with a local file and checks its GGUF signature; no automatic remote lookup or substitution. The signature is not a full integrity check. Hugging Face manages download integrity and resume metadata; preserve publisher checksums and revisions for reproducibility. Set `LLM_MODELS_DIR` to another absolute model root or `QWEN_GGUF` / `KIMI_GGUF` to an explicitly downloaded absolute path. A custom path is never overwritten by the downloader.

## NVIDIA fallback

Obtain a key from [NVIDIA's Kimi model page](https://build.nvidia.com/moonshotai/kimi-k3_1-pro) if the API is available for your account. As of December 4, 2026, the catalog page says API access is not yet available; a catalog listing is not evidence of a working endpoint. The configuration is prepared for access if/when available. It does not automatically switch to a different paid provider. Do not assume free or unlimited access.

```bash
read -r -s -p 'NVIDIA API key: ' NVIDIA_API_KEY; echo
export NVIDIA_API_KEY
llm cloud-check
llm code kimi-cloud
```

The token is read without echo and never stored in the repo or printed by these scripts. Use a secret manager for persistent storage; avoid shell tracing (`set -x`). The cloud probe sends only a tiny fixed public prompt, and does not display response bodies. The model is `moonshotai/kimi-k3.1-pro` with base URL `https://integrate.api.nvidia.com/v1`. Provider-specific context, tool calls, quotas and billing are not verified by a simple completion probe.

## Full Kimi Pro on a dedicated machine (optional)

This is an explicit separate deployment; do not download 593 GB or try to run it on the 48 GB Mac. Plan for enough aggregate GPU/CPU memory and storage for weights, caches and runtime buffers. The community quantizer reports testing on an 8×H100 system; this does not guarantee performance on other hardware. Install a supported llama.cpp build and Hugging Face CLI on the GPU server. For example:

```bash
hf download KarLexAI/Kimi-K3.1-Pro-GGUF \
  --include 'KLX-IQ1_S/*' --local-dir ~/models/kimi3.1
./scripts/kimi-pro-server.sh --confirm-dedicated-server \
  ~/models/kimi3.1/KLX-IQ1_S/Kimi-K3.1-Pro-KLX-IQ1_S-00001-of-00014.gguf
```

On the Mac, in a separate terminal, forward the server's loopback endpoint (replace `gpu-host`):

```bash
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:18082:127.0.0.1:18082 gpu-host
llm wait kimi-pro   # run in a different terminal
llm code kimi-pro-local
```

The tunnel is self-hosted inference but sends your source to your GPU machine, not to NVIDIA. Keep it under your control. Do not bind unauthenticated llama.cpp endpoints to a public interface. The helper refuses small-memory macOS machines and requires a local shard path; GPU memory on Linux must be verified by the operator.

## Diagnostics

```bash
llm status
curl -fsS http://127.0.0.1:18080/health
curl -fsS http://127.0.0.1:18080/v1/models
curl -fsS http://127.0.0.1:18080/props
memory_pressure
sysctl vm.swapusage
df -h ~
```

Check `/props` and server logs to verify the actual context allocation; a configured limit is not proof it fits. If allocation fails, stop the server and adjust both `--ctx-size` in `scripts/llm.sh` and the corresponding `limit.context` in `config/opencode.json`, then reapply with `--replace-managed`. A 64K or 32K context is a reasonable fallback. If using a smaller cache quantization, verify model quality and backend support. The scripts do not automatically change your chosen quantization or context. Test real OpenCode tool calls on a disposable repository before allowing autonomous edits.

## Tests

```bash
./tests/test.sh
```

Tests use local shell mocks (no downloads, NVIDIA credentials, or real inference). They cover exact model identity, preference order, cloud failure, offline policy, argument preservation, PID safety, and non-destructive config installation. Real Metal inference, 128K allocation, OpenCode integration and NVIDIA entitlement still require validation on your own hardware/account.

## References

- [Qwen 4 GGUF](https://huggingface.co/ggml-org/Qwen4-35B-A3B-GGUF) and [launch guide](https://huggingface.co/blog/qwen4)
- [llama.cpp](https://github.com/ggml-org/llama.cpp)
- [Kimi Linear GGUF](https://huggingface.co/bartowski/moonshotai_Kimi-Linear-48B-A3B-Instruct-GGUF)
- [Kimi K3.1 Pro quantizations](https://huggingface.co/KarLexAI/Kimi-K3.1-Pro-GGUF)
- [OpenCode providers](https://opencode.ai/docs/providers) and [configuration](https://opencode.ai/docs/config)
- [NVIDIA API reference](https://docs.api.nvidia.com/nim/reference/moonshotai-kimi-k3_1-pro)
