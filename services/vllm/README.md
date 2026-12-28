# vLLM — OpenAI-compatible LLM inference

Each GPU node, or TP2 pair of nodes, serves one model at a time at a fixed URL:

| Endpoint | Node(s) | Hardware |
|---|---|---|
| <https://vllm-nimbus.carlboettiger.info> | nimbus | DGX Spark GB10 |
| <https://vllm-nimbus2.carlboettiger.info> | nimbus2 + nimbus4 (TP2), or nimbus2 alone | 2× Dell Pro Max GB10 |
| <https://vllm-nimbus3.carlboettiger.info> | nimbus3 | Dell Pro Max GB10 |
| <https://whisper-cirrus.carlboettiger.info> | cirrus | **speech-to-text**, several models; 2× Quadro RTX 8000 (48 GB each) |
| <https://transcribe-cirrus.carlboettiger.info> | cirrus | **speech-to-text**, Cohere Transcribe 2.0 |
| <https://vllm-cirrus.carlboettiger.info> | cirrus | no LLM: cirrus serves speech-to-text, so this returns 503 |

Which model is up on each is cluster state, not something this file records:
`./status.sh` lists the active set below with the replicas of each model, and
`curl .../v1/models` on an endpoint gives the model id it is serving.

**cirrus is an ASR node.** Turing cards are not competitive with the GB10s for LLM
inference but are excellent at speech recognition — see
[Speech-to-text on cirrus](#speech-to-text-on-cirrus). The `vllm-cirrus` Service, Ingress
and certificate are kept so that scaling `qwen3-8` back to 1 restores it with no DNS or
cert churn.

All endpoints are OpenAI-compatible and require an API key:

```bash
API_KEY=$(kubectl get secret vllm-api-key -n vllm -o jsonpath='{.data.api-key}' | base64 -d)
curl -s https://vllm-nimbus.carlboettiger.info/v1/models -H "Authorization: Bearer $API_KEY"
```

## Active set

The models we serve, one recipe each: the best configuration we have measured for that model
on that hardware. A model at `replicas: 0` is still in the set; GB10s rotate through these as
memory is needed for other work, and scaling one up or down needs no PR. Decode is single
stream (`bench-decode.py`), mean of its five workloads, then after a long prompt. Quality
results live on the glen dashboard, not here.

| Model (id) | Recipe | Node(s) | Engine | Context | Decode tok/s |
|---|---|---|---|---:|---|
| Qwen4-35B-A3B (`qwen4-35b-a3b`) | `qwen4-35b-a3b-nimbus.yaml` | nimbus | Basalt | 1M | 147; 101 after 120K |
| Inkling-2-Mini (`inkling-2-mini`) | `inkling2-mini-nimbus3.yaml` | nimbus3 | Basalt | 262K | 66; 40 after 132K |
| Mistral 5 Nano (`mistral-5-nano`) | `mistral5-nano-nimbus3.yaml` | nimbus3 | Basalt | 1M | 55; 50 after 126K |
| Qwen3.8-Flash-Next (`qwen3.8`) | `qwen38-flashnext-nimbus3.yaml` | nimbus3 | Basalt | 196K | 74; 61 after 120K |
| Nemotron 3.5 Super (`nemotron-3.5-super`) | `nemotron35-super-nimbus2.yaml` | nimbus2 | vLLM 0.32 | 1M | 33–46 |
| DeepSeek-V4.1-Flash-1214 (`deepseek-v41-flash-1214`) | `tensorfold-dsv41-1214-nimbus24.yaml` | nimbus2 + nimbus4 | TensorFold | 1M | 79.0; 61.5 after 114K |
| MiMo-V2.6-Flash (`mimo-v2.6-flash`) | `mimo-v26-flash-nimbuspair.yaml` | nimbus2 + nimbus4 | vLLM 0.34 | 262K | 47.9; 27.8 after 126K |
| GLM-5.3-Flash (`glm-5.3-flash`) | `glm53-flash-nimbus24.yaml` | nimbus2 + nimbus4 | vLLM, b12x + patches | 262K | 37.6; 33.1 after 126K |
| Qwen3-8 | `qwen3-8-cirrus.yaml` | cirrus | vLLM | | |
| Gemma 4 E2B | `gemma4-cirrus.yaml` | cirrus | vLLM | | |
| speech-to-text (parakeet, whisper) | `stt-cirrus.yaml` | cirrus | speaches | | |
| Cohere Transcribe 2.0 (`cohere-transcribe-2.0`) | `transcribe-cirrus.yaml` | cirrus | vLLM | | |

**Keeping this set current.** When a new recipe beats the one in the table (a better engine,
config or checkpoint for the same model), it takes over that model's file and the old one is
deleted in the same PR. The recipe's header keeps the current configuration and its numbers,
plus one line naming what it replaced and the commit to `git show` for it; git history holds
the rest. Files are named for the model and node, not the engine. A model that leaves the set
for good loses its row and its file. Build, fetch and copy jobs stay only while a recipe in
the set needs them.

### Per-user keys (`llm-auth/`, #91)

An endpoint whose Ingress carries
`traefik.ingress.kubernetes.io/router.middlewares: vllm-llm-auth@kubernetescrd` also
accepts a **JupyterHub API token**: one made at `/hub/token`, or `JUPYTERHUB_API_TOKEN`
inside a user server. Traefik asks `llm-auth` first; it looks the token up at the hub's
`/hub/api/user` (through `proxy-public`, so no hub settings change) and, if valid,
swaps in `vllm-api-key` before forwarding. vLLM still sees only its one key. Revoking a
token at `/hub/token`, or removing the user from the hub, cuts access within a minute.

`kubectl -n vllm logs -l app=llm-auth` names the caller of each request. The shared
key is still accepted and logs as `shared-key`; set `ACCEPT_SHARED_KEY=false` in
`llm-auth/llm-auth.yaml` once nothing uses it. Deploy with `kubectl apply -k llm-auth/`.
If the hub is down, tokens seen in the last minute keep working and others get a 503.

## Layout

Besides the recipes in the active set:

| File | What |
|---|---|
| `endpoints.yaml` | The Services, Ingresses and Traefik `ServersTransport` — the *stable* half |
| `status.sh` | The active set with each model's replicas: which one is up on each node |
| `build-basalt-qwen4-nimbus.yaml` | Builds Basalt v0.10.0 for sm_121 on nimbus and downloads the published Qwen4 pack |
| `build-basalt-qwen4-nimbus3.yaml` | The `qwen4exp` build on nimbus3 (Flash-Next), beside the Inkling build |
| `build-basalt-mistral5-nimbus3.yaml` | Builds Basalt v0.10.0 (mistral5) on nimbus3 and downloads the published Mistral 5 Nano pack |
| `build-basalt-inkling2-nimbus3.yaml` | Builds Basalt v0.7.0 (inkling2) on nimbus3 and downloads the published Inkling pack |
| `fetch-basalt-flashnext-nimbus.yaml`, `copy-basalt-flashnext-lan.yaml` | Download Basalt's Flash-Next pack (131.7 GB) onto nimbus, then copy it to nimbus3 over the 10G LAN |
| `fetch-dsv41-1214-mia25.yaml`, `build-`/`import-`/`prepare-tensorfold-dsv41-1214.yaml`, `copy-dsv41-1214-fabric.yaml` | The DeepSeek 1214 prerequisites, in that order (see the recipe's header) |
| `fetch-mimo-v26-nimbuspair.yaml`, `copy-mimo-v26-flash-lan.yaml` | MiMo checkpoint download, and copy between GB10s over the 10G LAN |
| `fetch-glm53-flash.yaml`, `copy-glm53-flash-lan.yaml` | GLM checkpoint download, and copy between GB10s over the 10G LAN |
| `vllm-pagecache-drop.yaml` | Page-cache drop and the DiffKV backport used by the vLLM pair recipes |
| `drop-caches-nimbus.yaml` | Drops a node's page cache before a very large model load |
| `basalt-output-cap.yaml` | The output-token cap wrapper the Basalt recipes run under |
| `priorityclass.yaml` | `llm-serving`: models evict notebooks on the GB10s |
| `dgx-spark-memory.md` | The full unified-memory analysis: measurements, KV-cache arithmetic, and why the cgroup limit is not a limit |
| `Dockerfile.gemma4`, `dspark-image/`, `speaches-image/` | Image builds |
| `up.sh` / `down.sh` | Apply the endpoints plus one model / remove models but keep the endpoints |
| `llm-auth/` | Traefik ForwardAuth that accepts JupyterHub API tokens as per-user keys |
| `secrets.sh` | Creates `vllm-api-key` and the HF token secret. **Git-ignored — holds real credentials** |

## Switching models

The URL belongs to the node, not the model. Every model Deployment carries the pod
label `vllm-endpoint: <node>` (`cirrus`, `nimbus`, `nimbus2`, `nimbus3`), which is what the
Service selects, so a switch is two scales and no ingress/DNS/cert churn. Scale the old one
to 0 and let its pod go before scaling the new one up:

```bash
kubectl -n vllm scale deploy/basalt-flashnext --replicas=0
kubectl -n vllm wait --for=delete pod -l k8s-app=basalt-nimbus3-flashnext
kubectl -n vllm scale deploy/basalt-inkling2  --replicas=1
```

Deployment names are older than the file names (the Basalt Deployments are `basalt-*`); the
recipe's header and `./status.sh` give each. TP2 pairs start rank 1 (the worker) first; the
recipe headers say how.

This applies to the LLM endpoints. The speech-to-text server on cirrus works the other
way round — one Deployment, many models, chosen per request — see
[Speech-to-text on cirrus](#speech-to-text-on-cirrus). Scaling an LLM back up on cirrus
means sharing the cards with `stt`, which is fine for a small model (`stt` holds ~7 GB
of a 48 GB card while a model is resident) but not for `qwen3-8`, which asks for 95 %
of both. Scale `stt` to 0 first in that case.

Don't run two models on one node at once — they would split traffic. GPU memory
usually prevents it anyway. Model Deployments use `strategy: Recreate`: a rolling
update deadlocks waiting for GPU the outgoing pod still holds.

## Speech-to-text on cirrus

`stt-cirrus.yaml` runs [speaches](https://speaches.ai/) — an OpenAI-compatible
`/v1/audio/transcriptions` server — behind
<https://whisper-cirrus.carlboettiger.info>. Unlike the vLLM endpoints, **one server
holds several models and the model is a per-request argument**, because speaches loads
a model on first use and unloads it after `STT_MODEL_TTL` (3600 s here) idle. There is
no "current model" to scale between.

```bash
API_KEY=$(kubectl get secret vllm-api-key -n vllm -o jsonpath='{.data.api-key}' | base64 -d)
curl -s https://whisper-cirrus.carlboettiger.info/v1/audio/transcriptions \
  -H "Authorization: Bearer $API_KEY" \
  -F file=@recording.wav \
  -F model=istupakov/parakeet-tdt-0.6b-v3-onnx \
  -F response_format=text
```

`GET /v1/models` lists the models available. Each is pinned to a commit in
`stt-cirrus.yaml` and the server runs offline, so `GET /v1/registry` and
`POST /v1/models/{id}` do not work here: add a model to the init container instead.

### How one endpoint serves several models

**speaches is a multi-model engine. vLLM and SGLang are not.** That one difference is
the whole architecture, and it is easy to miss if those two are the only inference
servers you have run.

A vLLM process builds its engine around a single checkpoint at startup and pins the card
for its lifetime. Serving several models therefore *requires* several processes — so on
Kubernetes it means several Deployments, several GPU claims, and something model-aware
in front of them: LiteLLM or a similar proxy. That is the shape to reach for with vLLM,
and roughly what the LLM side here does, except that routing is by hostname (one model
scaled up per node) rather than by a proxy. There is no LiteLLM in this cluster.

speaches is built the other way round. It describes itself as "Ollama, but for TTS/STT":
holding several models, loading them lazily and unloading them when idle is its *native*
mode, not something layered on top of it. So there is no router and no fleet. Everything
behind `whisper-cirrus` is:

```
Ingress ─→ Service ─→ Deployment `stt` (1 replica) ─→ 1 pod ─→ 1 container (speaches)
```

That is the same object count as the whisper-only Deployment it replaced: going from one
model to three added no Kubernetes resources at all. Nothing in the cluster is
model-aware — Traefik just forwards to the one Service. The multiplexing lives inside
the process, where the model id is a form field on the request (the OpenAI schema
already has one; vLLM simply ignores its value) and the server dispatches on it:

```
POST /v1/audio/transcriptions   model=istupakov/parakeet-tdt-0.6b-v3-onnx
  │
  ├─ read the HF model card for that id out of the local cache
  ├─ find_executor_for_model_or_raise(...) over the transcription executors
  │     whisper   ← HfModelFilter: Systran/faster-whisper*, task=automatic-speech-recognition
  │     parakeet  ← HfModelFilter: istupakov/parakeet-tdt*,  task=automatic-speech-recognition
  ├─ Silero VAD runs first, always, whichever executor won
  └─ executor.model_manager.handle_transcription_request(...)
```

Four pieces make that work:

- **An `Executor` per model family** — `(name, model_manager, model_registry, task)`.
  `ExecutorRegistry.transcription` is just `(whisper, parakeet)`; TTS, VAD, diarization
  and speaker embedding are sibling tuples. Adding a family is adding an `Executor`,
  not editing the router.
- **Dispatch by model-card metadata, not a hardcoded table.** Each executor owns an
  `HfModelFilter` (repo-name prefix plus HF task tag) and the router asks which filter
  the requested id passes.
- **A common handler protocol.** Both executors implement
  `handle_transcription_request`, so the router never learns that whisper is CTranslate2
  and parakeet is ONNX Runtime. Both runtimes live in one process and share one
  `nvidia.com/gpu: 1` claim — ~7.4 GB of a 48 GB card with models resident.
- **Refcounted lazy loading with an idle timer.** `BaseModelManager` keeps an
  `OrderedDict[model_id, SelfDisposingModel]`. `SelfDisposingModel` is a context
  manager: entering loads the weights if absent and increments a refcount, exiting
  decrements it, and at zero it arms a `threading.Timer(ttl, unload)` that the next
  request cancels. `STT_MODEL_TTL` is that ttl — 3600 here; `0` unloads immediately
  after each request and `-1` never unloads.

**What this buys and what it costs.** No second Deployment, Service, Ingress, DNS record
or certificate per model, and no proxy to run and keep in sync; switching is a changed
form field rather than two `kubectl scale`s; several models stay resident at once, which
suits ASR — these are 0.6–1.5 B checkpoints of 2–3 GB against an
LLM that wants the whole card pinned forever. Against that:

- **No isolation between models.** One process, one cgroup, one GPU claim, one shared
  VRAM pool. A crash or a leak in one family takes every model down with it, and there
  are no per-model limits, quotas or metrics.
- **The endpoint's capabilities are the union, not the intersection.** `srt` works on
  whisper and 500s on parakeet; streaming is whisper-only; the ~6 minute ceiling applies
  to one of the two. `GET /v1/models` does not express any of this, so clients have to
  know which model they picked. This is the real tax for the design, and it is why the
  table below exists.
- **Cold start becomes request latency, not deploy latency.** Measured here: 8.2 s for
  the first request after a restart against 0.67 s warm. `STT_MODEL_TTL` is the dial
  between holding VRAM and paying that again.

### Cohere Transcribe

`transcribe-cirrus.yaml` serves Cohere Transcribe 2.0 on vLLM, as a separate Deployment
with its own host because speaches cannot run it. It uses GPU 1; `stt` normally lands on
GPU 0. The request is the same with `-F model=cohere-transcribe-2.0`. For word timestamps
add `-F response_format=verbose_json -F 'timestamp_granularities[]=word'`.

### Which model

| Model | Use it for | Don't |
|---|---|---|
| `cohere-transcribe-2.0` (on `transcribe-cirrus`) | the default for its 14 languages (ar de el en es fr it ja ko nl pl pt vi zh), including long recordings and word timestamps | other languages, `srt`/`vtt` |
| `istupakov/parakeet-tdt-0.6b-v3-onnx` | the 25 European languages Cohere lacks | audio over ~6 min, `srt`/`vtt`/`verbose_json`, streaming |
| `Systran/faster-whisper-large-v3` | long recordings, the other 74 languages, translation, timestamps, subtitles, streaming | nothing — it is the safe fallback, just slower |
| `istupakov/parakeet-tdt-0.6b-v2-onnx` | English-only work where WER matters most | anything non-English |

The init container fetches these three and `deepdml/faster-whisper-large-v3-turbo-ct2`.

### Measured on cirrus, 2026-12-24

WER % on 150 random LibriSpeech **test-other** utterances, 20 FLEURS test sentences in each
of de/es/fr/it/nl, and 13.2 min of concatenated LibriSpeech in one request. Whisper's text
normalisers were used, so these do not compare directly with the September table below.

| Model | English | de/es/fr/it/nl | 13.2 min English |
|---|---:|---:|---:|
| `cohere-transcribe-2.0` | **2.81** | **3.70** | **3.37** |
| `parakeet-tdt-0.6b-v2` | 3.28 | — | — |
| `parakeet-tdt-0.6b-v3` | 3.68 | 5.89 | over its limit |
| `faster-whisper-large-v3` | 3.75 | 5.73 | 4.11 |

Cohere's lead over parakeet v3 and whisper is outside the bootstrap 95 % interval on both
clip sets; its lead over parakeet v2 is not. Cohere transcribed the 13.2 min in 2–3 s and
a 53 min recording in 9 s, and answered 150 clips at 32 concurrent requests in 4.8 s.

### Measured on cirrus, 2026-09-21

150 randomly chosen LibriSpeech **test-other** utterances (2,805 reference words),
scored with a light normaliser (uppercase, strip punctuation, spell out digits), so
these are comparable to each other but not to published leaderboard numbers:

| Model | WER | Notes |
|---|---:|---|
| `parakeet-tdt-0.6b-v2` | **2.89 %** | English only |
| `parakeet-tdt-0.6b-v3` | **3.17 %** | 25 languages |
| `faster-whisper-large-v3` | 4.14 % | 99 languages |
| `faster-whisper-large-v3-turbo` | 4.74 % | fastest whisper |

Long-form throughput, 12.7 min of concatenated LibriSpeech, one request, warm model:

| Model | wall | real-time factor |
|---|---:|---:|
| `parakeet-tdt-0.6b-v3` | 9.0 s | **~85×** |
| `faster-whisper-large-v3-turbo` | 10.2 s | ~75× |
| `faster-whisper-large-v3` | 16.8 s | ~45× |

Warm latency on an 11 s clip is ~0.7 s for either family, over the public endpoint —
so for short clips the choice is accuracy, not speed.

**Parakeet is not uniformly better.** On 20 short de/es/fr/it/nl sentences (Tatoeba,
with reference text) whisper-large-v3 scored 3.8 % against parakeet-v3's 8.7 %. That is
a small sample of single sentences with no surrounding context, so treat it as a
direction rather than a number — but it is enough to say: parakeet wins on English,
whisper is the safer choice everywhere else.

### Things that are easy to get wrong

- **`speaches:latest-cuda` cannot serve parakeet.** That tag is still 0.8.3, which
  predates the `onnx-asr` executor; the container has no `onnx_asr` module and no
  parakeet entries in its registry. The 0.9.0 line exists only as release candidates,
  so the manifest pins `0.9.0-rc.3-cuda-12.6.3`, the newest image published.
- **An unpinned parakeet breaks when upstream pushes.** `onnx-asr` re-resolves the
  repo's latest commit each time it loads the model and fetches it without the
  `README.md` speaches needs, so the next request is a 500. The init container pins each
  commit and writes the cache's `refs/main`, and `HF_HUB_OFFLINE=1` keeps the server on
  it. The istupakov repos also rewrite history, so a pinned commit can disappear; the
  init container then uses the cached copy.
- **speaches' own download endpoint produces a broken parakeet.** It derives
  `allow_patterns` from the model's file list and omits `encoder-model.onnx.data` —
  a "successful" download is 110 MB of ONNX graph with 2.4 GB of weights missing
  ([#657](https://github.com/speaches-ai/speaches/issues/657); PR #670 unmerged). The
  init container calls `huggingface_hub.snapshot_download` with explicit patterns
  instead. Don't replace it with `PRELOAD_MODELS`, which goes through the broken path.
- **Parakeet has a hard ~6 minute ceiling, and it fails with a 500.** The ONNX export
  bakes a 4558-frame cap into the encoder's relative-position attention — at 80 ms per
  frame, ~365 s of *speech*. Silero VAD trims silence first, so wall-clock duration is
  not the limit: a 400 s clip passed here and a 480 s one did not. Over the line you get
  `right operand cannot broadcast on dim 3 LeftShape: {1,8,9558,9558}`. speaches
  computes VAD speech segments but the parakeet executor does not yet consume them
  (`TODO: Use request.speech_segments`), so nothing chunks around it. Split long audio
  client-side, or send it to whisper.
- **Parakeet only speaks `text` and `json`.** Ask it for `srt`, `vtt` or
  `verbose_json` and you get a 500, not a 400. Streaming is `NotImplementedError`.
  Subtitles and word timestamps mean whisper.
- **The old `WHISPER__MODEL` / `WHISPER__MODELS_DIR` env vars did nothing.** They were
  never fields in speaches' settings model, so pydantic ignored them — the deployment
  that looked pinned to `faster-whisper-large-v3` was in fact serving whatever each
  request asked for. They are gone.
- **`whisper-cirrus` is a historical name.** The endpoint serves parakeet too. Renaming
  the host would cost a DNS record and a fresh Let's Encrypt issuance, so it stays.

## The two nodes are not interchangeable

**cirrus** — two discrete 48 GB cards, Turing (cc 7.5). Requesting `nvidia.com/gpu: 2`
gets two *distinct* physical GPUs, and cgroup `memory:` is a genuine limit on host RAM,
with VRAM tracked separately. Since 2026-09-21 it runs speech-to-text rather than an
LLM; the notes below are what the LLM deployments here learned, kept because
`qwen3-8-cirrus.yaml` is still the rollback. TP=2 was measured on 2026-08-18 and is a
net loss for a 27B model here; keep TP=1 (the reasoning is in the manifest).

**nimbus** — one GB10 with no discrete VRAM: CPU and GPU share a single ~122 GiB
LPDDR5X pool. Two consequences that repeatedly surprise people:

1. **`memory:` is scheduler accounting, not a limit.** CUDA allocations are invisible
   to the cgroup memory controller (verified: a pod capped at `memory: 32Gi`
   cheerfully reserved 36 GiB of KV cache and kept running). So the request must
   reflect *actual* unified-memory use — weights + KV cache + CPU overhead — or the
   scheduler will co-schedule something that OOMs the host for real.

   **Whether `--gpu-memory-utilization` is a cap depends on the model and the build.**
   On NGC 26.05 (vLLM 0.21) serving Qwen3.8-27B it was advisory: the profiler took all
   free memory regardless (`dgx-spark-memory.md`). On the Flash-Next image (vLLM
   `0.1.dev20073`) it is a genuine cap — it handed out exactly `0.82 × 121.69` and
   stayed inside it. Do not assume either behaviour: set the flag, load once, and read
   the numbers back out of the log before trusting them.

   `--kv-cache-memory` (config field `kv_cache_memory_bytes`) is the absolute cap. Note
   it *replaces* rather than supplements the fraction — vLLM skips profiling entirely
   and logs "This does not respect the gpu_memory_utilization config".
2. **`nvidia.com/gpu: 8` is 8 time-slices of one GPU**, not 8 GPUs, and the slices
   share both compute and the memory pool. A slice is a co-tenancy slot, not a memory
   partition, so claiming slices frees no memory — it is how you tell the scheduler to
   put nothing else on the GPU. Every GB10 model claims all 8 for exactly that reason
   (`priorityclass.yaml` explains how notebooks fit around them).
   See [`../../platform/nvidia/`](../../platform/nvidia/).

Images differ too: the GB10s are **aarch64**, so every image a recipe pins must publish a
`linux/arm64` child (`vllm/vllm-openai` does for its recent tags), and the Basalt recipes run
an engine built on the node from a plain CUDA image.
Weights live in a hostPath HF cache (~340 GB) rather than a PVC, because nimbus runs no
storage plugin.

## Operational notes worth keeping

- **Long-running completions need the `ServersTransport`.** A big prefill exceeds
  Traefik's default timeouts, and Cloudflare's proxy cuts off any response that takes
  more than ~100 s to first byte (a 524). Both endpoints therefore set
  `cloudflare-proxied: "false"` (DNS-only, grey cloud) and a 600 s transport. TLS is
  unaffected — the origin serves its own Let's Encrypt cert.
- **Pin sampling defaults.** Checkpoints ship their own `generation_config.json`;
  Qwen's `temperature: 1.0` made borderline prompts flip between answering directly
  and calling a tool, run to run. `--override-generation-config` makes server
  behaviour reproducible for clients that send no sampling params.
- **Malformed tool-call JSON is usually truncation, not a parser bug.** When reasoning
  eats the token budget, the arguments string is cut mid-stream — and vLLM reports
  `finish_reason: "tool_calls"` rather than `"length"`, so clients can't tell. Raise
  `max_tokens` before suspecting the parser.
- **A long readiness probe is deliberate.** Loading a 27B checkpoint takes minutes; a
  default probe restarts the pod mid-load, forever.

## Metrics

vLLM's `/metrics` is unauthenticated and scraped by Prometheus via the
`prometheus.io/*` annotations on the *endpoint* Services — so scraping survives a
model switch and nothing double-scrapes. Dashboards:
[`../../platform/monitoring/`](../../platform/monitoring/).
