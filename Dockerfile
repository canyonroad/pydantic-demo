FROM ubuntu:22.04

# ── System deps (including fuse3 + libseccomp2 for agentsh) ──────────────
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        ca-certificates curl bash \
        python3 python3-pip \
        fuse3 libseccomp2 && \
    rm -rf /var/lib/apt/lists/*

# ── Install agentsh from release tarball ─────────────────────────────────
ARG AGENTSH_VERSION=v0.12.0
RUN set -eux; \
    ver="${AGENTSH_VERSION#v}"; \
    url="https://github.com/canyonroad/agentsh/releases/download/${AGENTSH_VERSION}/agentsh_${ver}_linux_amd64.tar.gz"; \
    curl -fsSL -L "${url}" -o /tmp/agentsh.tar.gz; \
    mkdir -p /tmp/agentsh-extract /usr/lib/agentsh; \
    tar -xzf /tmp/agentsh.tar.gz -C /tmp/agentsh-extract; \
    cp /tmp/agentsh-extract/agentsh /usr/bin/agentsh; \
    cp /tmp/agentsh-extract/agentsh-shell-shim /usr/bin/agentsh-shell-shim; \
    cp /tmp/agentsh-extract/agentsh-unixwrap /usr/lib/agentsh/agentsh-unixwrap; \
    cp /tmp/agentsh-extract/packaging/bash_startup.sh /usr/lib/agentsh/bash_startup.sh; \
    chmod +x /usr/bin/agentsh /usr/bin/agentsh-shell-shim /usr/lib/agentsh/agentsh-unixwrap; \
    ln -sf /usr/lib/agentsh/agentsh-unixwrap /usr/bin/agentsh-unixwrap; \
    rm -rf /tmp/agentsh.tar.gz /tmp/agentsh-extract; \
    agentsh --version

# ── agentsh directories ─────────────────────────────────────────────────
RUN mkdir -p /etc/agentsh/policies \
    /var/lib/agentsh/quarantine \
    /var/lib/agentsh/sessions \
    /var/log/agentsh && \
    chmod 755 /etc/agentsh /etc/agentsh/policies \
    /var/lib/agentsh /var/lib/agentsh/quarantine /var/lib/agentsh/sessions \
    /var/log/agentsh

# ── FUSE setup: create fuse group + enable user_allow_other ──────────────
RUN groupadd -f fuse && \
    useradd -m -s /bin/bash -G fuse demo && \
    echo "demo ALL=(ALL) NOPASSWD:ALL" >> /etc/sudoers && \
    echo "user_allow_other" >> /etc/fuse.conf && \
    chown -R demo:demo /var/lib/agentsh /var/log/agentsh

# ── Python deps (before shell shim so pip isn't intercepted) ─────────────
RUN pip3 install \
    pydantic-ai \
    logfire \
    anthropic

# ── Install shell shim LAST — replaces /bin/bash with agentsh interceptor
RUN agentsh shim install-shell \
    --root / \
    --shim /usr/bin/agentsh-shell-shim \
    --bash \
    --i-understand-this-modifies-the-host

# ── App files ────────────────────────────────────────────────────────────
WORKDIR /app

COPY demo.py /app/demo.py
COPY sample.txt /app/sample.txt
COPY .env /app/.env
RUN chown -R demo:demo /app

# ── agentsh config ───────────────────────────────────────────────────────
COPY policy.yaml /etc/agentsh/policies/demo.yaml
COPY server-config.yaml /etc/agentsh/config.yaml

# ── Entrypoint ───────────────────────────────────────────────────────────
COPY entrypoint.sh /app/entrypoint.sh
RUN chmod +x /app/entrypoint.sh

# agentsh env vars
ENV AGENTSH_SERVER=http://127.0.0.1:18080
ENV AGENTSH_SHIM_FORCE=1

USER demo

# Use bash.real (pre-shim) so entrypoint can start agentsh server first
ENTRYPOINT ["/usr/bin/bash.real", "/app/entrypoint.sh"]
