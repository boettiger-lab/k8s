# RustFS Deployment

Deploy RustFS (S3-compatible object storage) on Kubernetes with OpenEBS ZFS storage.

> **Two instances, kept separate** (plan: cluster-ops `object-store-migration.md`):
>
> | file | instance | pool | role |
> |---|---|---|---|
> | `cirrus.yaml` | `rustfs` (pilot) | `tank` | JuiceFS homes' chunk store at `rustfs.rustfs.svc:9000`, in-cluster only |
> | `s3.yaml` | `rustfs-s3` | `nvme` | the lab's S3 store at `s3.carlboettiger.info`; replaces MinIO |
> | `s3-cutover-ingress.yaml` | `rustfs-s3` | | `minio.` (alias) and `data.` (console), applied only at the cutover |
> | `minio-alias-log.yaml` | `rustfs-s3` | | temporary nginx that logs who still uses `minio.` (k8s#204) |
> | `s3-cutover-certs.yaml` | `rustfs-s3` | | certificates for `minio.` and `data.`, issued before the cutover |
> | `cutover.sh` | `rustfs-s3` | | the cutover (done 2026-11-18). History only: the rollback window closed when MinIO was removed, and `minio-svc` is gone |
> | `copy-bucket-settings.sh` | `rustfs-s3` | | anonymous policies, lifecycle, versioning, quota from MinIO; re-run at the cutover |
> | `users-space.sh`, `policy-current-members.json` | `rustfs-s3` | | bucket `users` and policy `boettiger-lab:current-members`: each member's folder `users/<login>/`, reached with temporary keys from a Dex login (STS) |
> | `sts-check.sh` | `rustfs-s3` | | Dex → STS check: GitHub device login, temporary keys, allow/deny tests on `users/` |
>
> `rustfs-s3` pushes its metrics to Prometheus (OTLP; env in `s3.yaml`); dashboard and
> alerts are in `../monitoring/` (`grafana-dashboard-rustfs.yaml`, group `object-store`).
>
> Homes stay on the pilot: independent of the public endpoint, and off the nvme pool's
> QLC drives. Both run the same pinned release.
>
> The rest of this page describes the pilot (`cirrus.yaml`, pool `tank`). The old nimbus
> deployment at `s3.nimbus.carlboettiger.info` was retired when nimbus joined the
> cirrus cluster as a compute-only worker — see [`../../cluster/nodes/nimbus/join/`](../../cluster/nodes/nimbus/join/).
> Its 1 Ti PVC held 276 KiB; nothing was migrated.

## Components

*   **Namespace**: `rustfs`
*   **Purpose**: the object backend for JuiceFS homes (bucket `juicefs-homes`); see
    [`../juicefs/`](../juicefs/). Infrastructure, not a user-facing S3 service.
*   **Storage**: 4Ti PVC on `openebs-zfs` (cirrus `tank`). The class is thin, so the
    size is a ceiling, not a reservation. ZFS is the redundancy layer; RustFS runs
    single-node without erasure coding.
*   **Access**:
    *   S3 API: **in-cluster only**, `http://rustfs.rustfs.svc:9000`, path-style. No
        Ingress, so the JuiceFS data path never touches Traefik or TLS.
    *   Console: `https://rustfs.cirrus.carlboettiger.info` (port 9001), for browsing
        only; removing that Ingress does not affect storage.
*   **Security**: Runs as non-root user `10001` (fsGroup handled by storage class/deployment).

## Deployment

1.  Run the setup script:
    ```bash
    chmod +x setup-rustfs.sh
    ./setup-rustfs.sh
    ```
    This will prompt you to set the S3 Access Key and Secret Key.

2.  Or apply manually:
    *   Create the `rustfs-secrets` Secret (see `../juicefs/credentials.example.yaml`).
    *   `kubectl apply -f cirrus.yaml`

## Configuration

*   **Environment Variables**: Defined in `cirrus.yaml`, referencing `rustfs-secrets`.
*   **`RUSTFS_SERVER_DOMAINS` must stay unset.** It switches RustFS to
    virtual-hosted-style bucket parsing from the `Host` header, which breaks the
    path-style access JuiceFS and `mc` use (`InvalidBucketName`).

## Verification

```bash
kubectl get pods -n rustfs
kubectl get ingress -n rustfs
```

From outside the cluster, reach the S3 API with
`kubectl port-forward -n rustfs service/rustfs 9000:9000`.

## Partner uploads (FTPS)

For outside partners who can only use an FTP client. rustfs-s3 runs RustFS's built-in
FTPS front end (`s3.yaml`, TLS required, same IAM as S3); it is reachable from the
internet only while `ftps-public.yaml` is applied.

```bash
bash platform/rustfs/guest-upload.sh add NAME           # bucket incoming-NAME, user guest-NAME
kubectl apply -f platform/rustfs/ftps-public.yaml        # open port 21 + passive 40000-40019
# ... partner uploads with ~/tmp/guest-NAME-ftps.txt ...
bash platform/rustfs/guest-upload.sh remove NAME         # bucket and data kept
kubectl delete -f platform/rustfs/ftps-public.yaml       # close
```

No resume: an interrupted file restarts from zero, so many medium files beat one huge one.
