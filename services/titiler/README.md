# TiTiler

Dynamic tile server for Cloud-Optimized GeoTIFFs. Clients pass a COG URL as a
query parameter and TiTiler renders XYZ tiles from it on the fly with ranged
GETs — no pre-rendering, no state.

| | NRP Nautilus | cirrus (here) |
|---|---|---|
| Manifests | [SchmidtDSE/titiler-nrp](https://github.com/SchmidtDSE/titiler-nrp) | `services/titiler/` |
| URL | https://titiler.nrp-nautilus.io | https://titiler.carlboettiger.info |
| Namespace | `espm-157` | `titiler` |
| Replicas | 3 | 2 |
| Requests | 6 CPU / 24Gi | 500m / 1Gi |
| Limits | 12 CPU / 40Gi | 4 CPU / 8Gi |
| Workers | 4 | 2 |
| Ingress | HAProxy annotations | Traefik CRDs + cert-manager + external-dns |

The cirrus copy is deliberately small in its **requests**: memory requests on the
cirrus node are already ~84% committed (shared with vllm, duckdb-mcp, gpu-mcp and
JupyterHub), so a 24Gi request simply would not schedule. Burst headroom lives in
the limits instead. `GDAL_CACHEMAX` drops to 512 MB/worker to match.

## Deploy

```bash
cd services/titiler && ./up.sh
```

## Usage

```bash
# Metadata for a COG
curl 'https://titiler.carlboettiger.info/cog/info?url=<COG_URL>'

# XYZ tile template
curl 'https://titiler.carlboettiger.info/cog/WebMercatorQuad/tilejson.json?url=<COG_URL>'
```

Note that TiTiler fetches the COG from whatever URL the *client* supplies, so a
COG on the in-cluster object store is still fetched over its public
`s3.carlboettiger.info` address (hairpinning out through Traefik and back).

## Named colormaps

`colormap_name` accepts TiTiler's built-in names and any colormap stored as
`<name>.json` in the public bucket at `TITILER_COLORMAP_URL`, the same files that
NRP's server uses. A new colormap needs only an upload, with no restart. Give a
changed colormap a new name, because each worker keeps a fetched file for an hour.

`colormaps_bucket.py` adds this to the image's app. `up.sh` mounts it from a
ConfigMap and restarts the pods when the file changes. The copy in
SchmidtDSE/titiler-nrp imports `httpx`, which this image does not include, so it
cannot be used here as is.

The bucket is on NRP's object store. If that store cannot be reached, the colormaps
are read from the copy at `TITILER_COLORMAP_BACKUP_URL` on `s3.carlboettiger.info`.
The weekly `mirror-sync` job in glen-ops makes that copy, so a colormap added since
the last run is missing from it.

## Consumers

- [`glen`](https://github.com/SchmidtDSE/glen) uses the cirrus instance as the
  backup for apps on `titiler.nrp-nautilus.io`.
- [`bosl-high-seas`](https://github.com/boettiger-lab/bosl-high-seas) —
  `layers-input.cirrus.json` sets `titiler_url` to the cirrus instance.
