helm repo add external-dns https://kubernetes-sigs.github.io/external-dns/
helm repo update external-dns

helm upgrade \
  --install external-dns \
  external-dns/external-dns \
  --namespace default \
  --version 1.24.0 \
  --wait --atomic --timeout 3m \
  --values values.yaml
