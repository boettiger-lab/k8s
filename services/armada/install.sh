#!/bin/bash
# Deploy Armada batch job scheduler and all dependencies on this k3s cluster.
# Run from this directory: bash install.sh

set -euo pipefail

NAMESPACE=armada
JOBS_NAMESPACE=armada-jobs

# ---------------------------------------------------------------------------
# 1. Helm repos
# ---------------------------------------------------------------------------
echo "==> Adding Helm repos..."
helm repo add gresearch https://g-research.github.io/charts
helm repo add bitnami   https://charts.bitnami.com/bitnami
helm repo add apache    https://pulsar.apache.org/charts
helm repo update

# ---------------------------------------------------------------------------
# 2. Namespace + secrets
# ---------------------------------------------------------------------------
echo "==> Creating namespaces..."
kubectl create namespace "$NAMESPACE"      --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace "$JOBS_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

# Postgres password — generate once and store as a secret
if ! kubectl get secret armada-postgres-secret -n "$NAMESPACE" &>/dev/null; then
  PGPASS=$(openssl rand -base64 24)
  kubectl create secret generic armada-postgres-secret \
    --namespace "$NAMESPACE" \
    --from-literal=postgres-password="$PGPASS" \
    --from-literal=password="$PGPASS"
  echo "  Generated postgres password and stored in secret armada-postgres-secret"
fi

PGPASS=$(kubectl get secret armada-postgres-secret -n "$NAMESPACE" \
  -o jsonpath='{.data.password}' | base64 -d)

# Basic-auth password the scheduler uses to read queues from the server
if ! kubectl get secret armada-scheduler-api-secret -n "$NAMESPACE" &>/dev/null; then
  kubectl create secret generic armada-scheduler-api-secret \
    --namespace "$NAMESPACE" \
    --from-literal=password="$(openssl rand -base64 24)"
  echo "  Generated scheduler API password and stored in secret armada-scheduler-api-secret"
fi
SCHEDPASS=$(kubectl get secret armada-scheduler-api-secret -n "$NAMESPACE" \
  -o jsonpath='{.data.password}' | base64 -d)

# ---------------------------------------------------------------------------
# 3. PostgreSQL (Bitnami)
# ---------------------------------------------------------------------------
echo "==> Installing PostgreSQL..."
helm upgrade -i armada-postgresql bitnami/postgresql --version 18.12.18 \
  --namespace "$NAMESPACE" \
  --values postgres-values.yaml \
  --wait --timeout 5m

# Create additional databases needed by Armada components
echo "==> Creating Armada databases..."
PGADMINPASS=$(kubectl get secret armada-postgres-secret -n "$NAMESPACE" \
  -o jsonpath='{.data.postgres-password}' | base64 -d)
for DB in scheduler lookout; do
  kubectl exec -n "$NAMESPACE" armada-postgresql-0 -- \
    env PGPASSWORD="$PGADMINPASS" psql -U postgres \
    -c "CREATE DATABASE $DB;" 2>/dev/null || true
  kubectl exec -n "$NAMESPACE" armada-postgresql-0 -- \
    env PGPASSWORD="$PGADMINPASS" psql -U postgres \
    -c "GRANT ALL PRIVILEGES ON DATABASE $DB TO armada;" 2>/dev/null || true
  kubectl exec -n "$NAMESPACE" armada-postgresql-0 -- \
    env PGPASSWORD="$PGADMINPASS" psql -U postgres -d "$DB" \
    -c "GRANT ALL ON SCHEMA public TO armada;" 2>/dev/null || true
done

# ---------------------------------------------------------------------------
# 4. Redis (Bitnami)
# ---------------------------------------------------------------------------
echo "==> Installing Redis..."
helm upgrade -i armada-redis bitnami/redis \
  --namespace "$NAMESPACE" \
  --values redis-values.yaml \
  --wait --timeout 5m

# ---------------------------------------------------------------------------
# 5. Apache Pulsar (single-pod standalone mode, see pulsar-values.yaml)
# ---------------------------------------------------------------------------
kubectl apply -f limitrange.yaml   # default CPU limit for containers that set none

echo "==> Installing Pulsar..."
helm upgrade -i armada-pulsar apache/pulsar \
  --version 4.8.0 \
  --namespace "$NAMESPACE" \
  --values pulsar-values.yaml \
  --wait --timeout 6m

# ---------------------------------------------------------------------------
# 6. Kubernetes PriorityClasses required by Armada
# ---------------------------------------------------------------------------
# Armada is backfill: it runs on whatever is idle and gives way to everything
# else. Negative values put its pods below every pod without a class (notebooks,
# services: priority 0, preemptionPolicy PreemptLowerPriority by default) and
# far below models (llm-serving 100000), so kube-scheduler evicts Armada pods
# to place a notebook or model. The executor tags those evictions and the
# backfill retry policy requeues the job (executor-values.yaml,
# retry-policy-backfill.yaml).
# preemptionPolicy: Never: Armada jobs wait for free capacity and never evict
# anything themselves.
# value and preemptionPolicy are immutable, so recreate any class that differs.
# Running pods keep the priority they were created with.
echo "==> Creating Armada PriorityClasses..."
declare -A PC_VALUE=([armada-default]=-1000 [armada-preemptible]=-1100 [armada-resilient]=-900)
for pc in "${!PC_VALUE[@]}"; do
  current=$(kubectl get priorityclass "$pc" -o jsonpath='{.value}/{.preemptionPolicy}' 2>/dev/null || true)
  if [ -n "$current" ] && [ "$current" != "${PC_VALUE[$pc]}/Never" ]; then
    kubectl delete priorityclass "$pc"
  fi
done
kubectl apply -f - <<'YAML'
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: armada-default
value: -1000
globalDefault: false
preemptionPolicy: Never
description: "Armada backfill jobs: evicted by notebooks, services and models"
---
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: armada-preemptible
value: -1100
globalDefault: false
preemptionPolicy: Never
description: "Armada backfill jobs: evicted by notebooks, services and models"
---
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: armada-resilient
value: -900
globalDefault: false
preemptionPolicy: Never
description: "Armada backfill jobs: evicted by notebooks, services and models"
YAML

# ---------------------------------------------------------------------------
# 7. Armada Operator
# ---------------------------------------------------------------------------
echo "==> Installing Armada Operator..."
# Chart 0.8.1, but the manager runs our rebuild of the same release tag with
# current Go and deps (operator-image/, k8s#263); upstream's 0.8.1 image carries
# two criticals. 0.8.x serves its metrics itself, so the kube-rbac-proxy sidecar
# is gone. Pull policy IfNotPresent: a rebuild gets a new tag (REVISION in
# armada-operator-images.yml); the digest pin makes a reused tag fail loudly.
#
# Helm installs a chart's crds/ only on first install and never upgrades them,
# so apply them first. 0.8.x adds migrationDbWaitImage to the Scheduler and
# Lookout CRDs, which armada-scheduler.yaml and armada-lookout.yaml set.
OPERATOR_CHART_VERSION=0.8.1
OPERATOR_IMAGE_TAG='0.8.1-go.1@sha256:8aea4841fee8352670f3dcb6f1b99af175188892e67b197a3d38d4b4674947c5'
CHART_TMP=$(mktemp -d)
helm pull gresearch/armada-operator --version "$OPERATOR_CHART_VERSION" --untar --untardir "$CHART_TMP"
kubectl apply --server-side --force-conflicts -f "$CHART_TMP/armada-operator/crds/"
rm -rf "$CHART_TMP"
helm upgrade -i armada-operator gresearch/armada-operator \
  --version "$OPERATOR_CHART_VERSION" \
  --namespace "$NAMESPACE" \
  --set-string 'controllerManager.nodeSelector.kubernetes\.io/hostname=cirrus' \
  --set-string 'controllerManager.manager.image.repository=ghcr.io/boettiger-lab/armada-operator' \
  --set-string "controllerManager.manager.image.tag=$OPERATOR_IMAGE_TAG" \
  --wait --timeout 5m

# ---------------------------------------------------------------------------
# 8. Armada components (Server, Scheduler, ingesters, Lookout via the operator;
#    Executor via its own chart; see executor-values.yaml)
# ---------------------------------------------------------------------------
echo "==> Applying Armada component CRs..."
export ARMADA_POSTGRES_PASSWORD="$PGPASS" ARMADA_SCHEDULER_API_PASSWORD="$SCHEDPASS"
SUBST='$ARMADA_POSTGRES_PASSWORD $ARMADA_SCHEDULER_API_PASSWORD'
envsubst "$SUBST" < armada-server.yaml            | kubectl apply -f -
envsubst "$SUBST" < armada-scheduler.yaml         | kubectl apply -f -
envsubst "$SUBST" < armada-scheduleringester.yaml | kubectl apply -f -
envsubst "$SUBST" < armada-lookout.yaml           | kubectl apply -f -
envsubst "$SUBST" < armada-lookoutingester.yaml   | kubectl apply -f -
kubectl apply -f armada-eventingester.yaml
# External gRPC route. The operator's Ingress puts serverScheme on the Ingress,
# where Traefik ignores it, so it speaks HTTP/1.1 to the gRPC port (HTTP 500).
kubectl apply -f armada-server-ingressroute.yaml

echo "==> Installing Armada Executor..."
helm upgrade -i armada-executor gresearch/armada-executor \
  --version 0.22.16 \
  --namespace "$NAMESPACE" \
  --values executor-values.yaml \
  --wait --timeout 5m

# ---------------------------------------------------------------------------
# 9. Fix Lookout secret key (operator uses old 'lookoutapiPort' key;
#    latest image requires 'apiPort').
# ---------------------------------------------------------------------------
echo "==> Patching Lookout config secret..."
sleep 10  # give operator time to create the secret
NEW_CONFIG=$(printf 'apiPort: 8080\npostgres:\n  connection:\n    dbname: lookout\n    host: armada-postgresql.armada.svc.cluster.local\n    password: %s\n    port: 5432\n    sslmode: disable\n    user: armada\nuiConfig:\n  armadaApiBaseUrl: http://armada-server.armada.svc.cluster.local:8080\n' "$PGPASS")
kubectl patch secret armada-lookout -n "$NAMESPACE" \
  --type='json' \
  -p="[{\"op\":\"replace\",\"path\":\"/data/armada-lookout-config.yaml\",\"value\":\"$(echo "$NEW_CONFIG" | base64 -w0)\"}]" 2>/dev/null || true

echo ""
echo "==> Waiting for Armada pods to be ready..."
for dep in armada-server armada-scheduler armada-scheduleringester armada-eventingester armada-lookout armada-lookoutingester armada-executor; do
  kubectl rollout status deployment/$dep -n "$NAMESPACE" --timeout=3m 2>/dev/null || true
done

echo ""
echo "Done! Check pod status with:"
echo "  kubectl get pods -n $NAMESPACE"
echo ""
echo "Lookout UI:  kubectl -n armada port-forward svc/armada-lookout 8080:8080  (private)"
echo "gRPC API:    armada-api.carlboettiger.info:443"
