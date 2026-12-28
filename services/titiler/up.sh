#!/bin/bash
set -eo pipefail

kubectl create namespace titiler --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f service.yaml
kubectl apply -f ingress.yaml

kubectl create configmap titiler-colormaps-bucket -n titiler \
  --from-file=colormaps_bucket.py --dry-run=client -o yaml | kubectl apply -f -
# The file's checksum goes on the pod template, so the pods restart when it changes
sum=$(sha256sum colormaps_bucket.py | cut -d' ' -f1)
kubectl patch --local -f deployment.yaml -o yaml -p \
  "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"checksum/colormaps-bucket\":\"$sum\"}}}}}" \
  | kubectl apply -f -

kubectl rollout status deployment/titiler -n titiler
kubectl get pods -n titiler
