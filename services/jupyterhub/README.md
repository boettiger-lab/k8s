# JupyterHub Setup

## Overview

The lab's multi-user notebook service: <https://jupyterhub.cirrus.carlboettiger.info>
(short URL: <https://cirrus.carlboettiger.info>). One hub for the whole cluster —
Helm release `juypterhelm` in namespace `jupyter`, configured entirely by
`public-config.yaml`.

User homes are `ReadWriteMany` JuiceFS volumes, so a session can start on any node
that has capacity; see [`../../platform/juicefs/`](../../platform/juicefs/). GPU
profiles schedule onto cirrus, thelio, or any GB10 with free slices
via the NVIDIA device plugin ([`../../platform/nvidia/`](../../platform/nvidia/)).

## Deployment Steps

### 1. Secrets Setup

We use Kubernetes Secrets to manage sensitive information (OAuth credentials, Image Registry tokens). **Do not store secrets in plaintext config files.**

Run the interactive setup script to create the necessary secrets:

```bash
./setup-secrets.sh
```

This will prompt for:
- **GitHub OAuth Client ID & Secret**: For user authentication.
- **GitHub Container Registry (GHCR) Username & Token**: For pulling private/custom images.

It creates the following secrets in the `jupyter` namespace:
- `jupyter-oauth-secret`: Contains `GITHUB_CLIENT_ID` and `GITHUB_CLIENT_SECRET`.
- `jupyter-secrets`: Contains `GHCR_USERNAME` and `GHCR_PASSWORD`. User servers get no preset S3 or LLM credentials; users configure their own.
- `ghcr-pull-secret`: Docker registry secret for authenticating with GHCR.

#### Updating a Single Secret Key

To rotate or update one key without recreating all secrets, use the `--update-key` flag:

```bash
./setup-secrets.sh --update-key SECRET_NAME KEY [VALUE]
```

You will be prompted securely if `VALUE` is omitted. Examples:

```bash
# Update GitHub OAuth secret (value from env var):
./setup-secrets.sh --update-key jupyter-oauth-secret GITHUB_CLIENT_SECRET "$GITHUB_CLIENT_SECRET"

# Update GHCR token:
./setup-secrets.sh --update-key jupyter-secrets GHCR_PASSWORD
```

### 2. Deployment

To deploy or upgrade JupyterHub:

```bash
./up.sh
```

This updates the Helm repo and applies `public-config.yaml`. Run `setup-secrets.sh`
first — the config carries no credentials, only references to Secrets.

BinderHub is a separate release (`my-binderhub`); see `binderhub.sh` and
`binderhub-service-config.yaml`.

### Short-URL Redirect

JupyterHub is served at `jupyterhub.cirrus.carlboettiger.info`. The short URL
`cirrus.carlboettiger.info` permanently (301) redirects to it via a standalone
Traefik ingress + middleware (not part of the Helm chart, so the OAuth callback
URL stays unchanged). Apply it once after deploying:

```bash
kubectl apply -n jupyter -f cirrus-redirect.yaml
```

## Configuration

### Secrets Management

`public-config.yaml` references K8s secrets instead of carrying them inline:

1.  **Image Pull Secrets**:
    *   **Root level**: `imagePullSecrets` (for singleuser pods and other hooks).
    *   **Hub image**: `hub.image.pullSecrets` (specifically for the hub pod to pull custom images).
2.  **OAuth Credentials**:
    *   Injected via `hub.extraEnv` using `valueFrom.secretKeyRef`.
    *   Read by JupyterHub in `hub.extraConfig` from environment variables.

### Network Policy

JupyterHub is configured with network policies that enable user pods to access the lab's S3 store (rustfs-s3) and other cluster services via hairpin connections.

The `singleuser.networkPolicy` in `public-config.yaml` allows:
- Access to `s3.carlboettiger.info` (external domain) via hairpin connections.
- Connect to the `rustfs-s3` pods in the `rustfs` namespace.
- Access other private IP ranges for cluster services.
- Maintain DNS resolution capabilities.

### User Environment

User pods get no preset S3 (`AWS_*`, `MINIO_*`) or LLM (`OPENAI_*`) settings, and
nothing is written into homes.

The one exception is the lab's own LLMs in opencode and Kilo. At every server start,
and every 10 minutes after that, the `postStart` hook runs `lab-llm-config.py`
(shipped via `singleuser.extraFiles`), which asks each `vllm-<machine>` endpoint for its current model using the user's hub
token and writes one provider per serving endpoint to `/tmp/lab-llm/config.json`.
`OPENCODE_CONFIG` and `KILO_CONFIG` point both tools at that file. Both merge its
providers with the user's own config; the file sets no `model`, so the user's chosen
model and their own providers are untouched. The key is `{env:JUPYTERHUB_API_TOKEN}`,
so no secret is written to disk. Each model's context size is the one its server
reports (`max_model_len` from vLLM, `meta.n_ctx` from basalt), and each is marked as a
reasoning model so both tools offer their effort setting. A model swapped in later
appears within 10 minutes, once opencode or Kilo is restarted. An endpoint that answers
503 serves no model and is dropped; after any other failure its previous entry is kept.
A default model that a user pinned in their own config still has to be updated by hand
when the model id changes. Endpoint list: `LAB_LLM_ENDPOINTS` (default `nimbus nimbus2 nimbus3`).

#### CPU thread defaults (BLAS / OpenMP / PyTorch)

User pods set `OMP_NUM_THREADS`, `OPENBLAS_NUM_THREADS`, `MKL_NUM_THREADS`, and
`NUMEXPR_NUM_THREADS` to **`1`**. Numeric libraries otherwise spawn one thread per
*visible host core* (128) **per process** — so launching many workers (a grid
search, RL sweep, `multiprocessing`/`joblib`, or `sklearn` with `n_jobs=-1`) would
oversubscribe the CPU and thrash: high load, low useful throughput, and it degrades
the shared node for everyone. With the default of `1`, **total threads = the number
of processes you launch**, so the common "one worker per core" pattern is automatically
safe and can still fill all 128 cores. There is **no CPU limit** on pods — these
defaults exist only to stop accidental thread-thrashing, not to restrict you.

**To parallelize: launch more processes** (each stays single-threaded) — that's the
efficient path and it scales cleanly to the full node.

**To lean on parallel BLAS instead** — i.e. one big *single-process* linear-algebra /
scikit-learn / PyTorch-CPU job that should use many cores — raise it for that job:

```bash
# shell, before launching python:
export OMP_NUM_THREADS=16 OPENBLAS_NUM_THREADS=16 MKL_NUM_THREADS=16
```
```python
# or inside a notebook (PyTorch), before the heavy work:
import torch; torch.set_num_threads(16)
```

(Don't do both at once — many processes *and* high per-process threads is exactly the
oversubscription this default prevents.)

### Node placement

Notebook pods land on **cirrus** or **thelio** (both amd64) by default. thelio is
tainted `hub.jupyter.org/dedicated=user:NoSchedule`, which z2jh user pods already
tolerate, so it takes jupyter user pods and nothing else. The **GB10** choice in the
GPU menu targets any GB10 (`node-class: gb10`, `dedicated=gb10` taint) and claims 4 of
its 8 GPU slices, so two notebooks share a node. It restates the jupyter tolerations
alongside the GB10 one, because a `tolerations` override replaces the spawner's list.
Every GB10 model claims all 8 slices at priority `llm-serving`
([`../vllm/priorityclass.yaml`](../vllm/priorityclass.yaml)), so a notebook never
lands beside a model (except Nemotron 3.5 Decision, which claims 2 and leaves room for
one), and starting a model on a node evicts its notebooks. The lab
images are multi-arch; a custom image must be too to use that choice.

## Notebook images

The profile list pins each image as `repo:TAG@sha256:DIGEST` with
`pullPolicy: IfNotPresent`. CI publishes `:latest` plus an immutable dated tag
(`YYYYMMDD-rN`) for `k8s` and `k8s-gpu`; third-party `ml-spatial` only has
`latest`, so its pin is the digest.

To roll out new builds:

```sh
./bump-images.sh   # newest dated tag (or latest) + digest for each image
./up.sh            # hook pre-puller pulls them onto cirrus and thelio first
```

`helm upgrade` blocks until the hook pre-puller has the new images on every
node it covers, so users never spawn into a cold pull. The GB10s are tainted for
models and not pre-pulled; a GB10 notebook's first spawn after a bump pulls
cold. Custom images (the "Specify an existing docker image" choice) keep
`pullPolicy: Always`.
