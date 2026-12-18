FROM ghcr.io/rocker-org/ml-spatial

# If XDG_CONFIG_DIR is set only

USER root
COPY install-kubectl-tools.sh /tmp/install-kubectl-tools.sh
RUN bash /tmp/install-kubectl-tools.sh && rm /tmp/install-kubectl-tools.sh

# Ship the nautilus OIDC kubeconfig in the image so a standalone `docker run`
# gets the same cluster access a fresh hub user would. kubectl + kubelogin were
# just installed above. On JupyterHub this file is shadowed by the PVC mounted
# over /home/${NB_USER} and is repopulated separately by the hub, so it only
# takes effect for independent (non-hub) use of the image.
#
# Also drop the base image's leftover installer scripts (install_llms.sh,
# install.r) from the home dir; they were build-time helpers, not runtime files.
COPY config /tmp/kubeconfig
RUN install -d -o "${NB_USER}" -g "${NB_USER}" -m 0700 "${HOME}/.kube" && \
    install -o "${NB_USER}" -g "${NB_USER}" -m 0600 /tmp/kubeconfig "${HOME}/.kube/config" && \
    rm /tmp/kubeconfig && \
    rm -f "${HOME}/install_llms.sh" "${HOME}/install.r"

# armadactl, for the Armada batch queue on NRP. Also installs the D-Bus +
# Secret Service stack it needs to cache its OIDC token; without that it
# re-authenticates on every invocation, and NRP's device codes expire in 60s.
COPY install-armada.sh armada-dex-token armada-config-merge s3-dex-creds /tmp/armada/
RUN bash /tmp/armada/install-armada.sh && rm -rf /tmp/armada

COPY install-claude.sh /tmp/install-claude.sh
RUN bash /tmp/install-claude.sh && rm /tmp/install-claude.sh

# claude's launcher lives at ${HOME}/.local/bin/claude (a path it hardcodes, see
# install-claude.sh) and it warns if that dir is not on PATH. Appended, not
# prepended, so `claude` still resolves to the /usr/local/bin wrapper that sets
# XDG_DATA_HOME and repairs the launcher when a PVC hides it.
ENV PATH="${PATH}:${HOME}/.local/bin"

COPY install-jupyter-ai.sh /tmp/install-jupyter-ai.sh
RUN bash /tmp/install-jupyter-ai.sh && rm /tmp/install-jupyter-ai.sh

# Memory indicator reads the pod's cgroup, not just the server's process tree.
COPY install-cgroup-memory.sh cgroup_memory_usage.py /tmp/cgmem/
RUN bash /tmp/cgmem/install-cgroup-memory.sh /tmp/cgmem/cgroup_memory_usage.py && rm -rf /tmp/cgmem

# VS Code status bar indicator of the same cgroup memory figure.
COPY install-vscode-cgroup-memory.sh /tmp/install-vscode-cgroup-memory.sh
COPY vscode-cgroup-memory /tmp/vscode-cgroup-memory
RUN bash /tmp/install-vscode-cgroup-memory.sh /tmp/vscode-cgroup-memory && \
    rm -rf /tmp/install-vscode-cgroup-memory.sh /tmp/vscode-cgroup-memory

COPY install-themes.sh /tmp/install-themes.sh
RUN bash /tmp/install-themes.sh && rm /tmp/install-themes.sh

# The installers above run as root with HOME=/home/${NB_USER}, so npm and
# jlpm/yarn scatter config + caches through the home dir as root. Delete the
# pure build caches (~76 MB of ~/.npm + ~/.yarn) and then hand every remaining
# root-created file in the home dir back to ${NB_USER}. Nothing root-owned in
# ~/.claude* should survive install-claude.sh (which drops to ${NB_USER}), but
# a root-owned ~/.claude.json mode 0600 is the failure this guards against:
# claude then dies with EACCES for the notebook user.
RUN rm -rf "${HOME}/.npm" "${HOME}/.yarn" "${HOME}/.wget-hsts" && \
    chown -R "${NB_USER}:${NB_USER}" "${HOME}"

USER ${NB_USER}

RUN install2.r rsvg nimble jqr av

