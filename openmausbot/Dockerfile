#============================#
#  OpenMausBot HA Add-on     #
#  Based on alexbelgium      #
#  hassio-addons templates   #
#============================#

ARG BUILD_FROM="ghcr.io/milind-soni/openmausbot:v0.1.213"
FROM ${BUILD_FROM}

##################
# 1 Modify Image #
##################

USER root
WORKDIR /

# Add rootfs overlay
COPY rootfs/ /
RUN find /etc/cont-init.d /etc/services.d -type f \( -name "*.sh" -o -name "run" \) -exec chmod +x {} \; && \
    chmod 0755 /usr/local/bin/openmausbot-wrapper && \
    ln -sf /usr/local/bin/openmausbot-wrapper /usr/local/bin/openmausbot && \
    usermod -d /config/home maus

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
ENV PACKAGES="nginx gosu dos2unix yamllint"
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_autoapps.sh" "/ha_autoapps.sh"
RUN chmod 744 /ha_autoapps.sh && /ha_autoapps.sh "$PACKAGES" && rm /ha_autoapps.sh

################
# 3 Entrypoint #
################

ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_entrypoint.sh" "/ha_entrypoint.sh"
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/bashio-standalone.sh" "/usr/local/lib/bashio-standalone.sh"
RUN chmod 0755 /ha_entrypoint.sh /usr/local/lib/bashio-standalone.sh

ENV HOME=/config/home \
    OMB_DATA_DIR=/config/.openmausbot \
    OMB_STATIC_DIR=/app/dist \
    OMB_DUCKDB_DIR=/app/duckdb \
    OMB_SERVER_IMAGE=1 \
    OMB_CLI_PREFIX=openmausbot \
    AGENT_BROWSER_EXECUTABLE_PATH=/opt/openmausbot-browser/chrome \
    NODE_ENV=production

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
ENV BUILD_VERSION="${BUILD_VERSION:-0.1.213}"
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
    org.opencontainers.image.licenses="Apache-2.0" \
    org.opencontainers.image.url="https://github.com/Edevige/hassio-addons2" \
    org.opencontainers.image.source="https://github.com/${BUILD_REPOSITORY}" \
    org.opencontainers.image.documentation="https://github.com/${BUILD_REPOSITORY}/blob/main/openmausbot/README.md" \
    org.opencontainers.image.created="${BUILD_DATE}" \
    org.opencontainers.image.revision="${BUILD_REF}" \
    org.opencontainers.image.version="${BUILD_VERSION}"

#################
# 5 Healthcheck #
#################

HEALTHCHECK --interval=30s --timeout=5s --start-period=45s --retries=3 \
    CMD sh -c 'if [ -r /run/openmausbot-env/cli.env ]; then . /run/openmausbot-env/cli.env; fi; curl -sf "http://127.0.0.1:${OMB_PORT:-8799}/api/health" | grep -q openmausbot' || exit 1
