#!/bin/bash
# The active set (README.md) with each model's replicas: which model is up on each node.
# Reads every recipe in this directory that defines a Deployment and prints its served
# model, file, Deployment(s), node(s) and live replicas.
#
#   ./status.sh
set -euo pipefail
cd "$(dirname "$0")"
live=$(kubectl -n vllm get deploy -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.replicas}{"\n"}{end}')
printf '%-38s %-32s %-8s %s\n' RECIPE DEPLOYMENT REPLICAS NODE
for f in *.yaml; do
  python3 - "$f" <<'PY' || true
import sys, yaml
for d in yaml.safe_load_all(open(sys.argv[1])):
    if not d or d.get('kind') != 'Deployment' or d['metadata'].get('namespace', 'vllm') != 'vllm':
        continue
    spec = d['spec']['template']['spec']
    sel = (spec.get('nodeSelector') or {}).get('kubernetes.io/hostname', '')
    if not sel:
        for t in (((spec.get('affinity') or {}).get('nodeAffinity') or {})
                  .get('requiredDuringSchedulingIgnoredDuringExecution') or {}).get('nodeSelectorTerms', []):
            for e in t.get('matchExpressions', []):
                if e.get('key') == 'kubernetes.io/hostname':
                    sel = ','.join(e.get('values', []))
    if not sel:
        sel = ','.join(f'{k}={v}' for k, v in (spec.get('nodeSelector') or {}).items())
    print(sys.argv[1], d['metadata']['name'], sel or '-')
PY
done | while read -r file dep node; do
  r=$(awk -v d="$dep" '$1==d {print $2}' <<<"$live")
  printf '%-38s %-32s %-8s %s\n' "$file" "$dep" "${r:-absent}" "$node"
done
