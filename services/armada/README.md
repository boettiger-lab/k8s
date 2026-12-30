# Armada Batch Scheduler

User-facing guide: [Batch jobs](../../docs/content/docs/using/batch-jobs.md) on
the docs site. This README covers installing and operating it.

[Armada](https://armadaproject.io/) is a CNCF sandbox project for high-throughput batch job scheduling across Kubernetes clusters. It provides fair-share queuing, gang scheduling, and a web UI (Lookout) for job monitoring.

## Architecture

```
armada namespace
├── armada-server            — gRPC API server (job submission)
├── armada-scheduler         — Batch job scheduler (owns scheduler DB schema)
├── armada-scheduleringester — Ingests Pulsar events → Scheduler DB
├── armada-eventingester     — Ingests Pulsar events → Redis streams (required for armadactl watch)
├── armada-executor          — Watches this k3s cluster; submits jobs as pods (own Helm chart)
├── armada-lookout           — Web UI dashboard (private: owners port-forward, see below)
├── armada-lookoutingester   — Ingests Pulsar events → lookout DB (what the UI lists)
├── armada-postgresql        — Job state storage: databases scheduler, lookout (server uses lookout DB)
├── armada-redis             — Queue caching
└── armada-pulsar-standalone — Message broker / event streaming (Apache chart, standalone mode)

armada-jobs namespace        — where batch jobs run as pods
```

## Prerequisites

All already present on this cluster:
- cert-manager (`letsencrypt-production` ClusterIssuer)
- Traefik ingress controller
- `openebs-zfs` storage class (Pulsar, Postgres, Redis volumes on cirrus `tank`)

## Install

```bash
cd armada/
bash install.sh
```

The script installs dependencies in order, then applies all component CRs.

## Endpoints

| Service | URL |
|---------|-----|
| Lookout UI | private: `kubectl -n armada port-forward svc/armada-lookout 8080:8080`, then http://localhost:8080 (owners only) |
| gRPC API | `armada-api.carlboettiger.info:443` |

## Setting up armadactl

Install `armadactl`:
```bash
# Download from https://github.com/armadaproject/armada/releases
go install github.com/armadaproject/armada/cmd/armadactl@latest
```

**In lab JupyterHub notebooks** (the CPU and GPU images) this is already set up:
the images ship `armadactl`, `armada-dex-token` and `armada-config-merge`, and the
hub runs `armada-config-merge` at every server start. That adds a `cirrus` context to
your `~/.armadactl.yaml` and leaves NRP's `main` context and your `currentContext`
alone. NRP stays the default; the lab cluster is `armadactl -c cirrus ...`. Log in
with `armada-dex-token > /dev/null`; the login is kept in your home and lasts until
7 days unused or 30 days total.

**Elsewhere** (a laptop, cirrus over SSH): install the login helper [`armada-dex-token`](armada-dex-token) (Python 3, standard
library only) somewhere on your `PATH`, then configure `~/.armadactl.yaml`. Login is
OIDC via Dex: GitHub, membership in `boettiger-lab:owners` or
`boettiger-lab:current-members`.
```bash
install -m 0755 armada-dex-token ~/.local/bin/
```
```yaml
currentContext: cirrus
contexts:
  cirrus:
    armadaUrl: armada-api.carlboettiger.info:443
    execAuth:
      cmd: armada-dex-token
```

Log in once by running `armada-dex-token > /dev/null` on its own: it prints a Dex link;
open it and approve with GitHub. Do this before the first `armadactl` command:
armadactl gives every call a fixed 10 s deadline that includes the login, so a
login started from inside `armadactl` fails that command with `DeadlineExceeded`.
The login still succeeds and is saved, and re-running the command works. The helper keeps the 1h ID token and the refresh token in
`~/.config/armada/dex-token.json` (directory 0700, file 0600) and renews silently.
You log in again only after 7 days unused or 30 days total (`platform/dex/values.yaml`).
`armada-dex-token --logout` deletes the cache.

**One login per client.** Dex keeps one refresh token per user per client, and a
new login replaces it. Notebooks log in as the client `armadactl-jupyter` (the hub
sets `ARMADA_DEX_CLIENT_ID`), and every other machine as `armadactl`. So a notebook
and a laptop stay logged in side by side, but logging in on a second laptop or host
signs out the first. armada-server accepts both clients: `armadactl` lists
`armadactl-jupyter` in `trustedPeers` (`platform/dex/values.yaml`), and the helper
asks Dex to put `armadactl` in the token's audience. Either way you are the same
user, with the same queue.

Why not armadactl's own `openIdDeviceAuth` + `cacheRefreshToken`? That caches in the
OS keyring (Secret Service), which is locked or absent on headless machines (SSH
sessions, JupyterHub containers). There the save fails silently and *every*
command asks for a new device login. It is fine on a desktop with an unlocked
keyring.

## Cirrus Cluster Notes

Key constraints discovered through testing:

- **Namespace:** `armada-jobs` (jobs must specify this explicitly)
- **Queues:** one per user, named after their GitHub login, created by an owner with `./add-user.sh <github-login>`. Only that user (and lab owners) can submit to, cancel in or watch it. There is no per-queue cap; fair share decides which queue's job starts next (see [Backfill](#backfill-armada-fills-idle-hardware-and-gives-way-to-everything-else)). `test` is an owners-only smoke-test queue. `add-user.sh` also creates the user's bucket `armada-<queue>` and its key in Secret `rustfs-armada-<queue>` (`user-storage.sh`); the key can also write the user's folder `<queue>/` in the shared bucket `public-armada`, which anyone can read and list. `remove-user.sh` removes the queue and key and keeps the bucket and the public folder.
- **Minimum resources:** `cpu: 1, memory: 1Gi` — smaller requests (e.g. cpu: 100m) are not scheduled
- **No opportunistic priority class** — only `armada-default`, `armada-preemptible`, `armada-resilient`
- **No pool annotation needed** — the default pool works without explicit annotation
- **`armadactl watch` requires `eventsApiRedis` configured** — the base config defaults to `redis:6379` (wrong hostname); fixed in `armada-server.yaml` and the patched secret

## Submitting Jobs

Get a queue (one-time; an owner runs this from this directory):
```bash
./add-user.sh <github-login>      # queue name = login, lowercased
```

Submit a job (replace `test` with your queue):
```bash
cat > job.yaml <<EOF
queue: test
jobSetId: my-first-jobs
jobs:
  - priority: 1
    namespace: armada-jobs
    podSpec:
      containers:
        - name: hello
          image: alpine:3
          command: ["echo", "hello from Armada"]
          resources:
            requests: { cpu: "1", memory: "1Gi" }
            limits:   { cpu: "1", memory: "1Gi" }
EOF
armadactl submit job.yaml
```

Watch job events (streams until job completes):
```bash
armadactl watch test my-first-jobs
```

Or ask the scheduler why one job is (not) running:
```bash
armadactl get job-report <job-id>
```

Lookout is not public: it has no per-user view, so it would show every user's job
specs, env vars included. Owners can port-forward to it (see Endpoints).

## Component Image Tags

Every Armada component, the executor included, is pinned to the same release
tag (`0.22.16`). `:latest` follows each release, and a node can hold a stale
cached `:latest`, which once crashlooped the executor. Upgrade all of them
together. The operator runs chart 0.8.1 with our rebuild of the
v0.8.1 tag (`operator-image/`: current Go and deps, tag `0.8.1-go.N`, pinned by
digest in `install.sh`); upstream's image carries two criticals (k8s#263).
`install.sh` applies the chart's CRDs before `helm upgrade`, since Helm never
upgrades `crds/`. The migration Jobs' init container uses `db-wait-image/`
(Alpine + psql + nc) via `migrationDbWaitImage` on the Scheduler and Lookout
CRs. The Bitnami postgres/redis images are still on `:latest`.

None of the components runs upstream's image as published. Upstream's Alpine
base (3.21.3, still the base of 0.22.19) carries an OpenSSL with a critical CVE.
The scheduler is built from source with a patch (`scheduler-image/`, tag
`0.22.16-nonarmada.N`). The other six (server, executor, the three ingesters,
lookout) are upstream's image plus `apk upgrade` (`component-images/`, tag
`0.22.16-apk.N`, built by `.github/workflows/armada-component-images.yml`). To
upgrade Armada, bump the version in both workflows, both Dockerfiles, every CR,
`executor-values.yaml` and the executor chart in `install.sh`, and reset both
revisions to 1. Drop `component-images/` once an upstream release ships a fixed
base.

## Known Workarounds

### Executor: installed from its own chart, not the operator

armada-operator v0.7.0 renders an invalid executor Deployment
(`ports[2].containerPort: Required value`) and keeps reconciling, so a
hand-made Deployment with the same name gets replaced. The executor is
therefore installed from the `gresearch/armada-executor` chart (pinned in
`install.sh`, values in `executor-values.yaml`) and there is no `Executor` CR.
The chart's `priorityClasses` are disabled because `install.sh` creates them.

### Scheduler → server auth (basic auth service account)

The server accepts OIDC (people, via Dex) and basic auth for one service
account, `armada-scheduler`, which the scheduler uses to read queues. Without
it the scheduler logs `Unauthenticated` and `no queues available` every cycle.
The password lives in secret `armada-scheduler-api-secret` (generated once by
`install.sh`) and is substituted into both CRs. Anonymous auth stays off: the
server API is published through Traefik.

### Lookout: `apiPort` vs `lookoutapiPort` key rename

The `latest` Lookout image renamed the config key `lookoutapiPort` → `apiPort`,
but the operator still writes `lookoutapiPort` to the secret. This causes the
Lookout to start on port 10000 (gRPC) while the liveness probe checks port 8080.

Fix: patch the operator-generated secret to use `apiPort`:
```bash
# Re-run whenever the operator reconciles and reverts the secret
PGPASS=$(kubectl get secret armada-postgres-secret -n armada \
  -o jsonpath='{.data.password}' | base64 -d)
kubectl patch secret armada-lookout -n armada --type='json' -p="[{
  \"op\":\"replace\",
  \"path\":\"/data/armada-lookout-config.yaml\",
  \"value\":\"$(cat <<EOF | base64 -w0
apiPort: 8080
postgres:
  connection:
    dbname: lookout
    host: armada-postgresql.armada.svc.cluster.local
    password: ${PGPASS}
    port: 5432
    sslmode: disable
    user: armada
uiConfig:
  armadaApiBaseUrl: http://armada-server.armada.svc.cluster.local:8080
EOF
)\"
}]"
kubectl rollout restart deployment/armada-lookout -n armada
```

### Server postgres DB: use `lookout` not `armada`

The armada-server's queue repository (`internal/server/queue`) is part of the
lookout DB schema (migrated by armada-lookout on startup). The server must
point its postgres connection at `dbname: lookout`, not a separate `armada` DB.
This is already set correctly in `armada-server.yaml`.

### Scheduler gRPC port conflict

The armada-operator v0.7.0 creates a `armada-scheduler` Service with port 50051
labeled as `grpc`. However, the scheduler binary defaults to binding its executor
API (the gRPC endpoint the executor uses) on port **50052** while its internal
API binds on 50051. To avoid needing to patch the service, we override
`grpc.port: 50051` in the scheduler config so it binds all gRPC on 50051 (matching
the service). The executor's `executorApiConnection.armadaUrl` points to port 50051.

### pulsarInit Job gets stuck (operator v0.7.0 bug)

When `pulsarInit: true` is set in the ArmadaServer CR, the operator creates a
`wait-for-pulsar` Job with empty `PULSARHOST` and `PULSARPORT=0` (operator fails
to parse the Pulsar URL). This Job loops forever and blocks the operator reconcile
loop (2-minute timeout per cycle).

Fix: use `pulsarInit: false` (already set in `armada-server.yaml`). Pulsar topics
are initialized on the server's first connection regardless.

If you see the operator reconcile timing out:
```bash
kubectl delete job wait-for-pulsar -n armada
```

### Backfill: Armada fills idle hardware and gives way to everything else

Armada's default config requires three Kubernetes PriorityClasses:
`armada-default`, `armada-preemptible`, and `armada-resilient`, created by
`install.sh`. They have negative values (-1100 to -900) and
`preemptionPolicy: Never`:

- Armada jobs never evict anything. They wait for free capacity.
- Anything else evicts them. Notebooks and services run at priority 0 and models
  at `llm-serving` 100000, all with the default `PreemptLowerPriority`. If one
  can't fit, kube-scheduler evicts Armada pods to make room.
- Evicted jobs go back in the queue. The executor tags a scheduler preemption
  (`Preempted` pod event) as `k8s-preemption` and a kubelet eviction as
  `node-pressure`, and deletes the failed pod (`executor-values.yaml`). The
  scheduler's default retry policy `backfill` (`retry-policy-backfill.yaml`)
  requeues those jobs, up to 20 times. Other failures fail at once.
- No per-queue cap. Fair share decides which queue's job starts next.
  `armada-default` stays `preemptible: false` because Armada does not retry runs
  it preempts itself, so rebalancing between queues would lose work.
- The server adds a `dedicated=gb10` toleration to every job, so idle GB10s
  (arm64) take jobs too, and the executor lists `dedicated` in
  `kubernetes.toleratedTaints`: without it the executor reports a tainted node
  as unschedulable and the scheduler leaves it out of the pool. Jobs need a
  multi-arch image to run there. A GB10 model's CUDA memory is not charged to
  its pod, so models request the whole node (`services/vllm`, ~0.9Gi left) and
  the server rejects jobs under 1Gi (`minJobResources`). Jobs therefore land
  only on GB10s without a model, and on nimbus3 beside Nemotron 3.5 Decision, which
  claims 2 slices and 16Gi.
- Jobs wait for nodes that models are using. Armada's submit check rejects a job
  at once if it fits on no node, and upstream counts pods it does not manage
  (the GB10 models) as permanent capacity loss, so a job that selects
  `kubernetes.io/arch: arm64` was rejected whenever both GB10s ran a model. The
  scheduler image (`scheduler-image/`) patches the check to treat those
  resources as available; the scheduling cycle still subtracts them, so the job
  queues until a GB10 is free (#188).
- A job can pick nodes with a `nodeSelector` on `kubernetes.io/hostname`,
  `kubernetes.io/arch` (`amd64`, or `arm64` for the GB10s) or
  `nvidia.com/gpu.product`. These are the executor's `trackedNodeLabels`; a
  selector on any other label never matches, and the job stays queued. A job
  with an amd64-only image must select `kubernetes.io/arch: amd64`.

`value` and `preemptionPolicy` are immutable, so `install.sh` recreates any class
that differs. Running pods keep the priority they started with.

The retry policy is an API object, not config. After install, an owner with
armadactl >= 0.22 runs
`armadactl create retry-policy -f retry-policy-backfill.yaml` (`update` after
edits). Until it exists, every queue keeps the old behaviour: an evicted job
fails.

### Watch events: `eventsApiRedis` key (not `redis`)

`armadactl watch` relies on the server's `GetJobSetEvents` streaming RPC, which
reads from Redis. The base config (`/app/config/server/config.yaml`) defaults to
`eventsApiRedis.addrs: [redis:6379]` — the wrong hostname. Override with:

```yaml
eventsApiRedis:
  addrs:
    - armada-redis-master.armada.svc.cluster.local:6379
  password: ""
  db: 1
```

Already set in `armada-server.yaml` and the `armada-server` secret.

### Auth permissions (`permissionGroupMapping`)

Anonymous users (when `auth.anonymousAuth: true`) are automatically members of
the `"everyone"` group. Queue/job operations require explicit grants in
`auth.permissionGroupMapping` — NOT the `permissions` array format. This must
be set on both `armada-server` and `armada-scheduler` CRs.

On the server the `*_any_*`, `create_queue` and `delete_queue` grants go to
`boettiger-lab:owners` only. Members get rights per queue through the queue's
own `permissions` (verbs `submit`, `cancel`, `reprioritize`, `watch`), which name
the user's Dex `sub`. `add-user.sh` computes the `sub` from the GitHub id, so a
queue can be granted before the user's first login.

### Pulsar: standalone mode

Pulsar is installed from `apache/pulsar` chart **4.8.0** in standalone mode:
one Deployment running ZooKeeper, BookKeeper and the broker in one process.
The three-StatefulSet layout is unnecessary for Armada on one node. Three
problems with the chart, all handled in `pulsar-values.yaml`:

- **Unwanted monitoring stack.** Unless `victoria-metrics-k8s-stack.enabled: false`
  is set, the chart installs a VictoriaMetrics operator, 23 CRDs, Grafana and a
  node-exporter DaemonSet on every node. (The old `monitoring.*` and
  `autoRecovery.enabled` keys are ignored; autorecovery is `components.autorecovery`.)
- **`helm uninstall` hangs.** That stack's cleanup hook pulls
  `rancher/kubectl:<cluster k8s version>`, a tag that does not exist. If the
  stack is ever installed, tear down in this order: delete the `operator.victoriametrics.com`
  CRs while the operator still runs, then `helm uninstall --no-hooks`, then the CRDs.
  Deleting the operator first leaves CRs and RBAC stuck on
  `apps.victoriametrics.com/finalizer`.
- **Standalone volume permissions.** The chart sets `fsGroup: 0` for zookeeper
  and bookkeeper but not for standalone, so Pulsar gets `AccessDeniedException:
  /pulsar/data/standalone` on an `openebs-zfs` volume. `local-path` hides this
  because its directories are world-writable.

## Traefik + gRPC Notes

The Armada gRPC API requires HTTP/2 to the backend. The operator's
`armada-server-grpc` Ingress carries `service.serverScheme: h2c`, but Traefik
reads that annotation only from a Service, so through that Ingress every call
gets **HTTP 500** and never reaches the server. `armada-server-ingressroute.yaml`
(applied by `install.sh`) routes the whole `armada-api.carlboettiger.info` host
to port 50051 with `scheme: h2c` and a ServersTransport with no response
timeout, so `armadactl watch` streams stay open. It shadows the operator's
external REST path on that host; Lookout reaches the server in-cluster.

Check: a bare request should be a gRPC `Unauthenticated`, not a 500:
```bash
curl -s -D - -o /dev/null --http2 -X POST -H 'content-type: application/grpc' \
  https://armada-api.carlboettiger.info/api.Submit/GetQueues | grep -i grpc-status   # 16
```

## Tear Down

```bash
kubectl delete -f armada-server.yaml -f armada-scheduler.yaml \
  -f armada-scheduleringester.yaml -f armada-eventingester.yaml \
  -f armada-lookout.yaml
helm uninstall armada-executor armada-operator armada-pulsar armada-redis armada-postgresql -n armada
kubectl delete namespace armada armada-jobs
kubectl delete priorityclass armada-default armada-preemptible armada-resilient
```
