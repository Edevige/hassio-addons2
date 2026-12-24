#============================#
#  Bob HA Add-on             #
#  Based on alexbelgium      #
#  hassio-addons templates   #
#============================#

FROM docker.io/library/debian:bookworm-slim

##################
# 1 Modify Image #
##################

USER root
WORKDIR /

# Create non-root bob user (UID/GID 1000) before configuring rootfs/nginx
RUN groupadd --gid 1000 bob && \
    useradd --uid 1000 --gid 1000 --home-dir /config/home --shell /bin/bash --no-create-home bob

# Add rootfs overlay (must precede ha_autoapps.sh so /etc/nginx is preserved)
COPY rootfs/ /
RUN find /etc/cont-init.d /etc/services.d -type f \( -name "*.sh" -o -name "run" \) -exec chmod +x {} \; && \
    chmod 0755 /usr/local/lib/bob/bob-mcp-http.py

# Ensure /bin/sh and /bin/bash exist for compatibility
# hadolint ignore=DL4005
RUN if [ ! -f /bin/sh ] && [ -f /usr/bin/sh ]; then ln -s /usr/bin/sh /bin/sh; fi && \
    if [ ! -f /bin/bash ] && [ -f /usr/bin/bash ]; then ln -s /usr/bin/bash /bin/bash; fi

##################
# 2 Install apps #
##################

# alexbelgium startup modules (ha_automodules.sh appends banner, custom_script, config_yaml, global_var automatically)
ARG MODULES=""
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_automodules.sh" "/ha_automodules.sh"
RUN chmod 744 /ha_automodules.sh && /ha_automodules.sh "$MODULES" && rm /ha_automodules.sh

# Install bashio v0.19.0 (required by alexbelgium templates calling bashio::app.*)
ARG BASHIO_VERSION="v0.19.0"
ARG BASHIO_SHA256="558abc46e7d5671273649171b4c702a9c200c4cc4850070a329d6f267fa8879e"
RUN mkdir -p /tmp/bashio && \
    curl -fsSL "https://codeload.github.com/hassio-addons/bashio/tar.gz/refs/tags/${BASHIO_VERSION}" -o /tmp/bashio.tar.gz && \
    echo "${BASHIO_SHA256}  /tmp/bashio.tar.gz" | sha256sum -c - && \
    tar -xzf /tmp/bashio.tar.gz --strip-components=1 -C /tmp/bashio && \
    rm -rf /usr/lib/bashio /tmp/bashio.tar.gz && \
    mv /tmp/bashio/lib /usr/lib/bashio && \
    ln -sf /usr/lib/bashio/bashio /usr/bin/bashio && \
    rm -rf /tmp/bashio

# Manual packages + bashio dependencies
ENV PACKAGES="python3 nginx gosu tini procps dos2unix yamllint"
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_autoapps.sh" "/ha_autoapps.sh"
RUN chmod 744 /ha_autoapps.sh && /ha_autoapps.sh "$PACKAGES" && rm /ha_autoapps.sh && \
    rm -rf /var/lib/apt/lists/*

# Install Bob v1.1.1 binary, MCP server, live preview, helper tools, skills, and examples
ARG BOB_VERSION="v1.1.1"
ARG BOB_BIN_SHA256="ac8e9990103e0cabaada052241586de190082c1b7d0b679f98769a3d685bc47d"
ARG BOB_SRC_SHA256="ac22e4986b9905271f74a30203b0047b2e2b458a6a7dc3e95f0f391bae3d53d3"
ARG INSTALL_QEMU="auto"
RUN set -eu; \
    mkdir -p /usr/local/lib/bob/tools /usr/local/share/bob/skills /usr/local/share/bob/examples /tmp/bob-src; \
    curl -fsSL "https://codeload.github.com/Bndrwe/bob/tar.gz/refs/tags/${BOB_VERSION}" -o /tmp/bob-src.tar.gz; \
    echo "${BOB_SRC_SHA256}  /tmp/bob-src.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/bob-src.tar.gz --strip-components=1 -C /tmp/bob-src; \
    cp /tmp/bob-src/dist/bob-linux-x86_64 /usr/local/lib/bob/bob-linux-x86_64; \
    echo "${BOB_BIN_SHA256}  /usr/local/lib/bob/bob-linux-x86_64" | sha256sum -c -; \
    chmod 0755 /usr/local/lib/bob/bob-linux-x86_64; \
    need_qemu=1; \
    if [ "${INSTALL_QEMU}" != "always" ]; then \
        case "$(uname -m)" in \
            x86_64|amd64) \
                if grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw avx2 && \
                   grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw fma && \
                   grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw bmi2 && \
                   /usr/local/lib/bob/bob-linux-x86_64 version >/dev/null 2>&1; then \
                    need_qemu=0; \
                fi \
                ;; \
        esac; \
    fi; \
    if [ "${need_qemu}" = "1" ]; then \
        apt-get update && \
        apt-get install -yqq --no-install-recommends qemu-user && \
        rm -rf /var/lib/apt/lists/*; \
    fi; \
    printf '%s\n' \
        '#!/bin/sh' \
        'set -eu' \
        'BIN=/usr/local/lib/bob/bob-linux-x86_64' \
        'use_native=0' \
        'if [ "${BOB_FORCE_QEMU:-0}" != "1" ]; then' \
        '    case "$(uname -m)" in' \
        '        x86_64|amd64)' \
        '            if grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw avx2 && \' \
        '               grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw fma && \' \
        '               grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw bmi2; then' \
        '                use_native=1' \
        '            fi' \
        '            ;;' \
        '    esac' \
        'fi' \
        'if [ "$use_native" = "1" ]; then' \
        '    exec "$BIN" "$@"' \
        'fi' \
        'if [ -x /usr/bin/qemu-x86_64 ]; then' \
        '    exec /usr/bin/qemu-x86_64 -cpu max "$BIN" "$@"' \
        'fi' \
        'echo "bob: host CPU lacks AVX2/FMA/BMI2 (x86-64-v3) and qemu-x86_64 is not installed" >&2' \
        'exit 132' \
        > /usr/local/bin/bob; \
    chmod 0755 /usr/local/bin/bob; \
    cp /tmp/bob-src/tools/mcp/bob-mcp.py /usr/local/lib/bob/bob-mcp.py; \
    cp /tmp/bob-src/tools/live/bob-live.py /usr/local/lib/bob/bob-live.py; \
    cp /tmp/bob-src/tools/live/bob-live.html /usr/local/lib/bob/bob-live.html; \
    chmod 0755 /usr/local/lib/bob/bob-mcp.py /usr/local/lib/bob/bob-live.py; \
    chmod 0644 /usr/local/lib/bob/bob-live.html; \
    cp /tmp/bob-src/tools/glb_uv.py /tmp/bob-src/tools/totex.py /tmp/bob-src/tools/bob_cad.py /tmp/bob-src/tools/srgb_convert.py /usr/local/lib/bob/tools/; \
    if [ -f /tmp/bob-src/tools/blender/bob_import.py ]; then \
        mkdir -p /usr/local/lib/bob/tools/blender; \
        cp /tmp/bob-src/tools/blender/bob_import.py /usr/local/lib/bob/tools/blender/; \
    fi; \
    cp -a /tmp/bob-src/skills/bob /usr/local/share/bob/skills/; \
    cp -a /tmp/bob-src/examples/. /usr/local/share/bob/examples/; \
    rm -rf /tmp/bob-src /tmp/bob-src.tar.gz; \
    printf '#!/bin/sh\n[ -n "${BOB:-}" ] || BOB=/usr/local/bin/bob\nexport BOB\nexec /usr/bin/python3 /usr/local/lib/bob/bob-live.py "$@"\n' > /usr/local/bin/bob-live; \
    printf '#!/bin/sh\n[ -n "${BOB:-}" ] || BOB=/usr/local/bin/bob\nexport BOB\nexec /usr/bin/python3 /usr/local/lib/bob/bob-mcp.py "$@"\n' > /usr/local/bin/bob-mcp; \
    chmod 0755 /usr/local/bin/bob-live /usr/local/bin/bob-mcp; \
    /usr/local/bin/bob version

################
# 3 Entrypoint #
################

ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_entrypoint.sh" "/ha_entrypoint.sh"
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/bashio-standalone.sh" "/usr/local/lib/bashio-standalone.sh"
RUN chmod 0755 /ha_entrypoint.sh /usr/local/lib/bashio-standalone.sh

ENV HOME=/root \
    BOB=/usr/local/bin/bob \
    BOB_MCP_DIR=/config/workspace \
    PYTHONUNBUFFERED=1

ENTRYPOINT ["/ha_entrypoint.sh"]

############
# 4 Labels #
############

ARG BUILD_ARCH
ARG BUILD_DATE
ARG BUILD_DESCRIPTION
ARG BUILD_NAME
ARG BUILD_REF
ARG BUILD_REPOSITORY
ARG BUILD_VERSION
ENV BUILD_VERSION="${BUILD_VERSION:-1.1.1.2}"
LABEL \
    io.hass.name="${BUILD_NAME}" \
    io.hass.description="${BUILD_DESCRIPTION}" \
    io.hass.arch="${BUILD_ARCH}" \
    io.hass.type="addon" \
    io.hass.version="${BUILD_VERSION}" \
    maintainer="Edevige (https://github.com/Edevige)" \
    org.opencontainers.image.title="${BUILD_NAME}" \
    org.opencontainers.image.description="${BUILD_DESCRIPTION}" \
    org.opencontainers.image.vendor="Home Assistant Add-ons" \
    org.opencontainers.image.authors="Edevige (https://github.com/Edevige)" \
    org.opencontainers.image.licenses="MIT" \
    org.opencontainers.image.url="https://github.com/Edevige/hassio-addons2" \
    org.opencontainers.image.source="https://github.com/${BUILD_REPOSITORY}" \
    org.opencontainers.image.documentation="https://github.com/${BUILD_REPOSITORY}/blob/main/bob/README.md" \
    org.opencontainers.image.created="${BUILD_DATE}" \
    org.opencontainers.image.revision="${BUILD_REF}" \
    org.opencontainers.image.version="${BUILD_VERSION}"

#################
# 5 Healthcheck #
#################

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD sh -c 'set -eu; pgrep -x nginx >/dev/null; if [ -r /run/bob-env/runtime.env ]; then . /run/bob-env/runtime.env; fi; if [ "${BOB_ENABLE_LIVE_PREVIEW:-true}" = "true" ]; then curl -sf --max-time 2 "http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT:-18420}/state" >/dev/null; fi; if [ "${BOB_ENABLE_MCP:-true}" = "true" ]; then curl -sf --max-time 2 "http://127.0.0.1:${BOB_MCP_INTERNAL_PORT:-18421}/health" | grep -q bob-mcp; fi' || exit 1
