#!/bin/bash
# Bring up the vllm namespace, the endpoints, and ONE model.
#
# Each GPU node serves a single model at a time behind a fixed URL (endpoints.yaml).
# Pass a model manifest to pick which one; defaults to the current cirrus model.
#
#   ./up.sh                              # cirrus: speech-to-text (parakeet + whisper)
#   ./up.sh qwen4-35b-a3b-nimbus.yaml    # nimbus: Qwen4-35B-A3B (Basalt)
#   ./up.sh mistral5-nano-nimbus3.yaml   # nimbus3: Mistral 5 Nano (Basalt; run gb10-preload.sh first)
#   ./up.sh tensorfold-dsv41-1214-nimbus24.yaml # nimbus2+4: DeepSeek-V4.1-Flash-1214 TP2 (start r1 first)
#   ./up.sh qwen3-8-cirrus.yaml          # cirrus: Qwen3.8-27B -- see the note below
#   ./up.sh gemma4-cirrus.yaml           # cirrus: Gemma 4
#
# cirrus serves speech-to-text rather than an LLM since 2026-09-21, so that is the
# default here. qwen3-8 asks for 95% of both cards: scale `stt` to 0 before bringing
# it back, or neither will get memory.
#
# nimbus is a tainted worker in this same cluster, so its models deploy against the
# cirrus control plane like everything else -- there is no separate nimbus kubeconfig.
set -euo pipefail

MODEL_MANIFEST="${1:-stt-cirrus.yaml}"

kubectl create namespace vllm --dry-run=client -o yaml | kubectl apply -f -

# Secrets. VLLM_API_KEY is the bearer token clients present; the HF token is only
# needed for gated checkpoints. The NGC pull secret (`ngc-pull`, for nimbus's arm64
# image) is created out of band -- see ../../cluster/nodes/nimbus/README.md.
./secrets.sh -n vllm

if [ -n "${HF_TOKEN:-}" ]; then
  kubectl -n vllm create secret generic huggingface-token \
    --from-literal=token="$HF_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f -
fi

kubectl apply -f endpoints.yaml
kubectl apply -f "$MODEL_MANIFEST"

kubectl -n vllm get pods -o wide
echo
echo "cirrus (speech-to-text): https://whisper-cirrus.carlboettiger.info/v1/models"
echo "nimbus:                   https://vllm-nimbus.carlboettiger.info/v1/models"
echo "nimbus2+4 (TP2):          https://vllm-nimbus2.carlboettiger.info/v1/models"
echo "nimbus3:                  https://vllm-nimbus3.carlboettiger.info/v1/models"
