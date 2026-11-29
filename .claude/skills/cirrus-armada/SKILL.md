---
name: cirrus-armada
description: Running batch jobs on the lab's cirrus cluster through its Armada queue (armadactl context `cirrus`). Use before submitting, watching or cancelling cirrus Armada jobs, sizing their memory or GPU requests, choosing nodes, or moving data in and out of them, and when deciding between cirrus and NRP for a batch job.
metadata:
  author: boettiger-lab
  version: "2.0"
---

# Batch jobs on cirrus Armada

Read the user docs first: `docs/content/docs/using/batch-jobs.md` (job spec, requests, node
labels, GPUs, login) and `services/armada/README.md` (backfill, eviction and retry, fair
share). This skill adds what an agent needs on top.

## Which cluster

`~/.armadactl.yaml` has two contexts, and a bare `armadactl` goes to NRP (`main`). Always
write `armadactl -c cirrus ...`, and name the cluster in every message about Armada.

- **cirrus:** Carl's own machines; namespace `armada-jobs`, queue `cboettig`. Use it for
  long single jobs that cannot meet NRP's usage policy.
- **NRP (`main`):** shared, with NRP's usage policy and a 6-hour pod limit. Use it for large
  fan-outs of short units; see the `nrp-kubernetes` skill.

## Access

- The Jupyter pod has no kubectl access to cirrus. Carl applies cirrus kubectl himself,
  including secrets in `armada-jobs`.
- Login is `armada-dex-token`. Its link does not display inside Claude Code, so Carl runs
  it in another shell when the cached login lapses (7 days unused or 30 days in total).
- Problems with the cluster itself go to Carl or his armada agent. Do not work around them.

## Jobs

- Generate specs from a task list with a script. hexplanner's `scripts/armada_cirrus.py`
  is a worked example: one job per TSV line, source uploaded to MinIO, results uploaded at
  the end.
- Pin image tags, never `:latest`, and size memory from measured peaks: requests equal
  limits, at least 1Gi. Oversized requests make jobs wait longer for room.
- The server adds the `dedicated=gb10` toleration itself, so jobs need none.
- GB10 nodes are arm64, and an amd64-only image must select `kubernetes.io/arch: amd64`.
  A GB10 core is about 2 to 2.5 times faster than a Threadripper core, so record
  `NODE_NAME` and `/proc/cpuinfo` in each job's output and compare timings only within one
  CPU type.
- GPU jobs need `runtimeClassName: nvidia`. A slice shares the whole card with other pods,
  so ask for one; more slices do not buy exclusive use.
- Evicted jobs return to the queue and start over, so long jobs checkpoint to MinIO. An
  out-of-memory kill or non-zero exit fails without retry.

## Data and logs

- Pod logs are not retrievable after a job ends. Write every log and result to MinIO
  (https://minio.carlboettiger.info) before exiting, including on failure (`trap`).
- Each project uses a bucket-scoped key that Carl puts in a Secret in `armada-jobs`; jobs
  read it with `secretKeyRef`. Never print a key or put one in a job spec or repo.
- rclone needs no config file: set `RCLONE_CONFIG_S3_TYPE=s3`,
  `RCLONE_CONFIG_S3_PROVIDER=Minio`, `RCLONE_CONFIG_S3_ENV_AUTH=true`,
  `RCLONE_CONFIG_S3_ENDPOINT=...` and `RCLONE_CONFIG_S3_NO_CHECK_BUCKET=true`.

## Job state

- `armadactl -c cirrus watch cboettig <jobset> --raw` prints the event history as
  `*api.<Type>Event {json}` lines and then waits forever. Run it under `timeout`, strip the
  prefix and parse: `JobSubmittedEvent` has the annotations, `JobRunningEvent` the node,
  `JobFailedEvent` the reason (`OOMKilled` means the memory limit was hit). hexplanner's
  `scripts/armada_status.py` summarizes job sets this way.
- `get queue-report cboettig` shows the last scheduling round; `get job-report <id>`
  explains why one job is waiting.
- Check state with one `watch` run when needed, not a polling loop from the Jupyter pod.
