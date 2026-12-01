# Laya server image: ghcr.io/boettiger-lab/laya
#
# Replaces the stock pytorch/pytorch runtime image + `pip install` at every
# start. The stock image is months behind on Ubuntu security updates (2.13.0:
# 79 critical / 1290 high CVEs, 2026-11-30, almost all fixable OS packages),
# and a newer upstream tag alone only got that to 64 / 960. apt-get upgrade
# here picks up the fixes, and the weekly CI rebuild keeps picking them up.
#
# amd64 only: pytorch/pytorch publishes no arm64 runtime image.
FROM pytorch/pytorch:2.14.1-cuda12.6-cudnn9-runtime

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get -y upgrade \
 && apt-get clean && rm -rf /var/lib/apt/lists/*

ARG LAYA_VERSION=0.4.6
COPY constraints.txt /tmp/constraints.txt
RUN pip install --no-cache-dir --break-system-packages \
      -c /tmp/constraints.txt "laya[serve]==${LAYA_VERSION}" \
 && rm /tmp/constraints.txt

CMD ["laya-serve"]
