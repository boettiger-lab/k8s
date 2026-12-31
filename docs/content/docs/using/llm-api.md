---
title: "LLM and speech APIs"
weight: 4
---

# LLM and speech APIs

All endpoints are OpenAI-compatible. Your API key is a JupyterHub API token:

- **Inside JupyterHub** it is already set as `JUPYTERHUB_API_TOKEN`:

  ```bash
  export API_KEY=$JUPYTERHUB_API_TOKEN
  ```

- **Anywhere else**, make a token at
  [jupyterhub.cirrus.carlboettiger.info/hub/token](https://jupyterhub.cirrus.carlboettiger.info/hub/token)
  and export it as `API_KEY`. Give it a note saying where it's used. Revoke it on the
  same page when you no longer need it.

A token works for as long as it is valid and you are a hub user, so leaving the lab
ends access.

## LLMs

Two general models are normally available:

| Model | Endpoint | Use it for |
|---|---|---|
| DeepSeek-V4.1-Flash | `https://vllm-nimbus2.carlboettiger.info/v1` | The stronger option, for hard problems. It runs across a pair of GB10s. |
| Qwen4-35B-A3B | `https://vllm-nimbus.carlboettiger.info/v1` | The faster option, for everyday and high-volume work. It runs on one GB10. |

Other models run [on request](#model-availability). To label or screen many items, see
[decision models]({{< relref "decision-models" >}}).

Each model runs on its own GPU machine, and its endpoint is named after the
machine, not the model:

```
https://vllm-<machine>.carlboettiger.info/v1
```

for example `https://vllm-nimbus.carlboettiger.info/v1`. A machine runs one
model at a time, and which model that is changes over time. Ask the endpoint:

```bash
curl -s -H "Authorization: Bearer $API_KEY" https://vllm-nimbus.carlboettiger.info/v1/models
```

A `503` means that machine isn't serving a model right now.

```python
from openai import OpenAI
client = OpenAI(base_url="https://vllm-nimbus.carlboettiger.info/v1", api_key=API_KEY)
model = client.models.list().data[0].id
reply = client.chat.completions.create(
    model=model, messages=[{"role": "user", "content": "Hello"}])
```

Use the model id that `/v1/models` returns; don't hard-code one.

### Reasoning controls

Both models think before they answer unless you turn that off with `reasoning_effort`:

| `reasoning_effort` | DeepSeek-V4.1-Flash | Qwen4-35B-A3B |
|---|---|---|
| not set | thinking on, at `high` | thinking on, at `high` |
| `"none"` | thinking off | thinking off |
| `"low"`, `"high"`, `"xhigh"` | thinking on | thinking on |

A higher level asks for more thinking, but the amount also depends on the question.
Avoid `"minimal"`, which turns thinking off on Qwen4 and leaves it on for DeepSeek.

```python
reply = client.chat.completions.create(
    model=model, reasoning_effort="none",
    messages=[{"role": "user", "content": "Hello"}])
```

Turn thinking off for short, simple requests where speed matters. Leave it on for
analysis, code and multi-step questions. Thinking counts toward `max_tokens`, so a low limit
can cut a reply off before the answer starts. The thinking text comes back separately, in
`reasoning_content`.

### Model availability

- **Always on:** DeepSeek-V4.1-Flash, Qwen4-35B-A3B and Nemotron 3.5 Decision 8B, a
  [decision model]({{< relref "decision-models" >}}).
- **On request:** Nemotron 3.5 Super, Mistral 5 Nano, MiMo-V2.6-Flash and GLM-5.3-Flash. We have a tested setup for each and can start one when
  a GB10 is free. To request one, open a
  [GitHub issue](https://github.com/boettiger-lab/k8s/issues).
- **Deprecated:** Kev, laya, Qwen3.8-Flash-Next, Qwen3.6-35B-A3B, Inkling-2-Mini and
  DeepSeek-V4-Flash-0731. Better models have replaced these, and we no longer offer them.

We keep testing new models as they come out, so these lists change. Any model, including the
always-on ones, may be scaled down at times to free GB10s for other compute tasks. Its
endpoint then returns `503`.

### opencode and Kilo on the hub

On JupyterHub, opencode and Kilo already list whichever lab models are serving, as providers named `lab-<machine>` (for example
`lab-nimbus2/<model-id>`). Pick one with `/models` in opencode or the model picker in
Kilo. Your own providers and your default model are left as they are. The list
is refreshed every 10 minutes; restart opencode or Kilo to see a change. If you set a
lab model as your default, update it when the model id changes.

Elsewhere, add an OpenAI-compatible provider with the endpoint above as the base URL,
your token as the key, and the model id from `/v1/models`.

## Speech-to-text

There are two endpoints, both OpenAI's audio transcription API.

`https://transcribe-cirrus.carlboettiger.info/v1` serves Cohere Transcribe. Start here for
Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish,
Portuguese, Spanish or Vietnamese. It takes recordings of about an hour and can return
word timestamps.

```bash
curl -s -H "Authorization: Bearer $API_KEY" \
  -F file=@talk.mp3 -F model=cohere-transcribe-2.0 \
  https://transcribe-cirrus.carlboettiger.info/v1/audio/transcriptions
```

Use the second endpoint for other languages, or for subtitles (`srt` or `vtt`) with Whisper.

`https://whisper-cirrus.carlboettiger.info/v1` serves OpenAI's audio
transcription API. Despite the hostname, it serves several speech-recognition
model families (Whisper and Parakeet). You pick one per request.

```bash
curl -s -H "Authorization: Bearer $API_KEY" \
  -F file=@talk.mp3 -F model=<model-id> \
  https://whisper-cirrus.carlboettiger.info/v1/audio/transcriptions
```

`GET /v1/models` lists the models available.
