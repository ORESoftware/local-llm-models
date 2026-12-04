# Local LLM models for OpenCode

A local-first coding environment for an Apple Silicon MacBook Pro (M5 Pro, 48 GB unified memory), with llama.cpp, Qwen 4 and Kimi. OpenCode stays in your project directory; heavyweight inference runs in separate loopback-only servers. All models are configured for a **128K (131,072-token) total context** with up to 16,384 output tokens. The 128K fit and tool-calling behavior require testing on the target machine; these are not guaranteed by the configuration alone.

## Strategy: two local models, three inference options

Use **Qwen 4 locally**, **Kimi Linear locally**, and **Kimi K3.1 Pro through NVIDIA**. The two local models use the same source-built llama.cpp engine with Apple Metal. NVIDIA supplies the larger remote model without downloading its weights to the Mac.

| Role | Model | Where inference runs | Model storage | OpenCode command |
|---|---|---|---|---|
| Local default | Qwen4-35B-A3B Q6_K | Mac, port 18080 | ~51 GB | `llm code qwen` |
| Local Kimi | Kimi Linear 48B A3B Q4_K_M | Mac, port 18081 | ~30 GB | `llm code kimi-local` |
| Remote Kimi | Kimi K3.1 Pro | NVIDIA API | No local weights | `llm code kimi-cloud` |

Use `llm code kimi` for automatic local-first Kimi selection: ready local Kimi Linear wins over NVIDIA. If no local Kimi is available, the launcher checks NVIDIA and selects Kimi Pro if the API is usable. A managed Kimi Linear process that is still loading or unhealthy, any unresolved Kimi PID record, or a lifecycle operation in progress blocks automatic cloud fallback. Inspect with `status` and clear verified exited state with `stop kimi`; use `code kimi-cloud` only to explicitly select the remote endpoint. An optional self-hosted Kimi Pro tunnel (port 18082) takes precedence when configured and healthy; it is not required for the normal three-model strategy.

Qwen is an explicit local choice, not part of the automatic Kimi fallback chain. Routing happens at session startup, never by replaying failed prompts to the cloud.

```mermaid
flowchart TD
    OC[OpenCode launcher] -->|code qwen| Q[Qwen 4 Q6_K]
    OC -->|code kimi| R{Kimi route}
    OC -->|code kimi-local| L[Kimi Linear Q4_K_M]
    OC -->|code kimi-cloud| N[NVIDIA Kimi K3.1 Pro]
    R -->|optional tunnel ready| P[Self-hosted Kimi Pro]
    R -->|local ready| L
    R -->|local starting or unhealthy| B[Stop and inspect]
    R -->|no local Kimi available| N
    Q --> M[Mac Metal / local GGUF]
    L --> M
    P --> S[Optional dedicated GPU server]
    N --> A[Remote HTTPS API / NVIDIA_API_KEY]
```

**Both local servers can be launched and managed independently.** The models occupy ~81 GB on disk; combined inference on a 48 GB Mac is experimental and may exhaust memory even at a reduced context. Prefer one model for sustained inference if memory pressure is high. Lazy loading and memory mapping may reduce resident weight memory, but context caches and runtime buffers still need memory. The configured 128K context is a target, not a demonstrated fit. Full Kimi Pro is not a laptop download. NVIDIA quotas, access and charges depend on the account.

### Daily commands

From the repository checkout (or use the `llm` alias described below):

```bash
# Qwen: local coding
./scripts/llm.sh download qwen
./scripts/llm.sh start qwen
./scripts/llm.sh wait qwen
./scripts/llm.sh code qwen

# After exiting OpenCode, switch to local Kimi Linear
./scripts/llm.sh stop qwen
./scripts/llm.sh download kimi
./scripts/llm.sh start kimi
./scripts/llm.sh wait kimi
./scripts/llm.sh code kimi-local

# After exiting OpenCode, use the NVIDIA Kimi Pro route (no model download)
./scripts/llm.sh stop kimi
read -r -s -p 'NVIDIA API key: ' NVIDIA_API_KEY; echo
export NVIDIA_API_KEY
./scripts/llm.sh cloud-check
./scripts/llm.sh code kimi-cloud
```

For automatic local-first selection, run `./scripts/llm.sh code kimi` instead of forcing a provider. For local-only Kimi routing use `LLM_OFFLINE=1 ./scripts/llm.sh code kimi`. Cloud selection may send source code, prompts and tool context to NVIDIA; do not use it for work that must stay local.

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

The config uses OpenCode **V2**. Setup writes or merges `~/.config/opencode/opencode.json` (honoring `OPENCODE_CONFIG_DIR` and `XDG_CONFIG_HOME`); existing strict V2 JSON is backed up. Existing unrelated providers and default model are preserved. The installer rejects multiple JSON documents and serializes its own config writes; after an interrupted installation inspect any stale `.local-llm-config.lock` directory before removing it. Conflicting provider IDs, legacy `provider` config, and JSONC files are refused rather than silently overwritten. If your existing V2 config contains earlier versions of these four provider entries, opt in to replacing only those entries:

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

`LLM_OFFLINE=1` disables cloud selection/probes and missing-weight downloads **in this launcher**, not all OpenCode networking, MCP tools, plugins or manual model switching. For fully offline inference, use already-downloaded model files and disconnect networking as appropriate. Do not manually switch to cloud for confidential code. A cloud selection can send prompts, file contents and tool context to the provider. Review its terms first.

## Local server control

Start both verified local models without changing their directories or downloading again:

```bash
./scripts/llm.sh model-path qwen
./scripts/llm.sh model-path kimi
./scripts/llm.sh start all
./scripts/llm.sh status
```

Or start just Qwen while Kimi is already running with `./scripts/llm.sh start qwen`. Stop one or both with `stop qwen`, `stop kimi`, or `stop all`. Both endpoints are allowed; neither start command stops the other. The launcher prints the exact local GGUF path and rotates each old log before a new launch, preserving it as `MODEL.log.previous.*`. A blocked start does not produce a new server log. If a running server was launched with different settings, stop and restart that model to apply changes. Consider a reduced context profile and monitor memory pressure when running both.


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

The current ggml-org listing returned by llama.cpp omitted Q6_K. Use the explicitly named 51.3 GB LM Studio community quantization instead (same base model and Q6_K quantization, different publisher). Kimi uses the 30.1 GB Bartowski Q4_K_M. The default downloader uses the source-built `llama download` subcommand (present in upstream commit 16daf82ee) with an exact filename via `-hff`. It never launches inference. A per-destination directory lock prevents concurrent launcher downloads. Broken links and existing invalid files are refused rather than overwritten; inspect and repair them manually. `LLM_OFFLINE=1` refuses missing-weight downloads (already-downloaded files can be reused). It links the resolved native HF cache file into the requested model directory without duplicating the weights. Keep the cache intact; deleting the backing cache file breaks the link. Download speed depends on the CDN and network, not just the client.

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

Use `llm model-path qwen` or `llm model-path kimi` to locate weights. Startup always uses `-m` with a local file and checks its GGUF signature; no automatic remote lookup or substitution. The signature is not a full integrity check. Only download trusted weights; retain checksums/revisions. Native download and inference ignore inherited `LLAMA_ARG_*` overrides to preserve explicit model and binding parameters. Local inference strips NVIDIA and Hugging Face API credentials from its child environment; OpenCode itself still needs its configured credentials. Hugging Face manages download integrity and resume metadata; preserve publisher checksums and revisions for reproducibility. Set `LLM_MODELS_DIR` to another absolute model root or `QWEN_GGUF` / `KIMI_GGUF` to an explicitly downloaded absolute path. A custom path is never overwritten by the downloader.

## NVIDIA Kimi Pro: remote third option and automatic fallback

Obtain a key from [NVIDIA's Kimi model page](https://build.nvidia.com/moonshotai/kimi-k3_1-pro) if the API is available for your account. A catalog listing or possession of an API key alone does not establish working access. Run the live completion probe below to verify your account's entitlement. It does not automatically switch to a different paid provider. Do not assume free or unlimited access.

```bash
read -r -s -p 'NVIDIA API key: ' NVIDIA_API_KEY; echo
export NVIDIA_API_KEY
llm cloud-check
llm code kimi-cloud
```

The token is read without echo and never stored in the repo or printed by these scripts. Use a secret manager for persistent storage; avoid shell tracing (`set -x`). The cloud probe sends only a tiny fixed public prompt, and does not display response bodies. The model is `moonshotai/kimi-k3.1-pro` with base URL `https://integrate.api.nvidia.com/v1`. Provider-specific context, tool calls, quotas and billing are not verified by a simple completion probe.

## Optional fourth endpoint: self-hosted Kimi Pro on a dedicated machine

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

## Weight integrity and live inference verification

Run these after downloads. Verification reads the full GGUF locally and compares its SHA-256 against the recorded publisher digest; it never downloads weights or contacts NVIDIA. The Python 3 standard-library verifier uses native SHA-256 with 8 MiB chunks and displays bytes read, percentage, MB/s and ETA (live bar on a terminal, periodic lines in redirected logs). No pip dependencies. If Python 3 is missing, run `brew install python`. Ctrl-C safely cancels verification; rerunning starts the hash from the beginning. Verification time depends on disk and CPU speed.

```bash
./scripts/llm.sh verify qwen
./scripts/llm.sh verify kimi
```

Pinned digests are from the [Qwen Q6_K file](https://huggingface.co/lmstudio-community/Qwen4-35B-A3B-GGUF/blob/main/Qwen4-35B-A3B-Q6_K.gguf) and [Kimi Q4_K_M file](https://huggingface.co/bartowski/moonshotai_Kimi-Linear-48B-A3B-Instruct-GGUF/blob/main/moonshotai_Kimi-Linear-48B-A3B-Instruct-Q4_K_M.gguf), recorded December 4, 2026. Other variants/custom paths require an explicit trusted SHA256: `llm verify qwen-uncensored SHA256` or `QWEN_GGUF=/absolute/path.gguf llm verify qwen SHA256`. A hash computed from your own unknown file is not independent verification. The digest is not automatically recomputed during each start/download; run verification before first use and after any change.

### Context profiles and real inference

Keep the default 128K or select a lower profile (8192, 16384, 32768, 65536, 131072) without editing source. Stop the running server first. Export the setting in the same shell before both setup and start; setup updates both local OpenCode provider limits and leaves NVIDIA and the optional tunnel unchanged.

```bash
export LLM_CONTEXT_SIZE=32768
./scripts/setup.sh --config-only --replace-managed
./scripts/llm.sh start qwen
./scripts/llm.sh wait qwen
./scripts/llm.sh smoke qwen
./scripts/llm.sh smoke qwen tools
./scripts/llm.sh stop qwen
./scripts/llm.sh start kimi
./scripts/llm.sh wait kimi
./scripts/llm.sh smoke kimi
./scripts/llm.sh smoke kimi tools
./scripts/llm.sh stop kimi
```

Repeat with 65536 and 131072 only if the lower profile works. Smoke checks actual reported slot context, completion text, and (when requested) a structured tool call with an exact argument. It never executes a tool or contacts a cloud service. A short smoke test does not prove full-context throughput, long-context correctness or OpenCode agent reliability. Use `memory_pressure` and `sysctl vm.swapusage` during real workloads. For NVIDIA separately, use `llm cloud-check` with your own key.

## Diagnostics

If a model reports healthy with the expected context but `smoke` fails, inspect the HTTP error printed by the launcher and the current log (`llm logs qwen` or `llm logs kimi`). A healthy endpoint does not prove token generation works. Test each model independently before concluding that simultaneous inference fits in memory. HTTP 500 alone does not distinguish memory allocation, chat template, or backend execution failures.


```bash
llm status
curl -fsS http://127.0.0.1:18080/health
curl -fsS http://127.0.0.1:18080/v1/models
curl -fsS http://127.0.0.1:18080/props
memory_pressure
sysctl vm.swapusage
df -h ~
```

Check `/props` and server logs to verify the actual context allocation; a configured limit is not proof it fits. If allocation fails, stop the server, export a smaller `LLM_CONTEXT_SIZE`, and reapply setup with `--replace-managed` as above. A 64K or 32K context is a reasonable fallback. If using a smaller cache quantization, verify model quality and backend support. The scripts do not automatically change your chosen quantization or context. Test real OpenCode tool calls on a disposable repository before allowing autonomous edits.

## Tests

The separate [real llama.cpp smoke workflow](.github/workflows/native-smoke.yml) builds the pinned upstream revision `16daf82ee2e909d2432a1fecbe294f9d764991e3`, downloads the public 19 MB `stories15M-q4_0.gguf` fixture, verifies its publisher SHA-256, checks cache path reuse, starts a real CPU server and requests actual generated tokens. It requires no credentials or large weights. This tests the native engine's plumbing, not Qwen/Kimi model quality, Metal acceleration or OpenCode tool calling. Run locally with `bash tests/native-smoke.sh "$HOME/src/llama.cpp-qwen4/build/bin"` if port 19090 is free.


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
