#============================#
#  HAMC Server Java Add-on   #
#  Based on itzg &           #
#  alexbelgium templates     #
#============================#

ARG BUILD_FROM="itzg/minecraft-server:stable"
FROM ${BUILD_FROM}

##################
# 1 Modify Image #
##################

USER root
WORKDIR /data
ENV HOME=/root

##################
# 2 Install apps #
##################

# Add rootfs overlay
COPY rootfs/ /

# Uses /bin for compatibility purposes
# hadolint ignore=DL4005
RUN if [ ! -f /bin/sh ] && [ -f /usr/bin/sh ]; then ln -s /usr/bin/sh /bin/sh; fi && \
    if [ ! -f /bin/bash ] && [ -f /usr/bin/bash ]; then ln -s /usr/bin/bash /bin/bash; fi

# alexbelgium startup modules (ha_automodules.sh appends banner, custom_script, config_yaml, global_var automatically)
ARG MODULES=""
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_automodules.sh" "/ha_automodules.sh"
RUN chmod 0744 /ha_automodules.sh && \
    /ha_automodules.sh "$MODULES" && \
    rm /ha_automodules.sh /etc/cont-init.d/01-config_yaml.sh /etc/cont-init.d/01-custom_script.sh

# Install bashio v0.19.0 (required by alexbelgium templates calling bashio::app.*)
ARG BASHIO_VERSION="v0.19.0"
ARG BASHIO_SHA256="558abc46e7d5671273649171b4c702a9c200c4cc4850070a329d6f267fa8879e"
ADD "https://codeload.github.com/hassio-addons/bashio/tar.gz/refs/tags/${BASHIO_VERSION}" "/tmp/bashio.tar.gz"
RUN mkdir -p /tmp/bashio && \
    echo "${BASHIO_SHA256}  /tmp/bashio.tar.gz" | sha256sum -c - && \
    tar -xzf /tmp/bashio.tar.gz --strip-components=1 -C /tmp/bashio && \
    rm -rf /usr/lib/bashio /tmp/bashio.tar.gz && \
    mv /tmp/bashio/lib /usr/lib/bashio && \
    ln -sf /usr/lib/bashio/bashio /usr/bin/bashio && \
    rm -rf /tmp/bashio

# Manual packages + bashio dependencies (ARG keeps PACKAGES out of runtime ENV)
ARG PACKAGES="jq dos2unix"
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_autoapps.sh" "/ha_autoapps.sh"
RUN chmod 0744 /ha_autoapps.sh && /ha_autoapps.sh "$PACKAGES" && rm /ha_autoapps.sh && \
    rm -rf /var/lib/apt/lists/*

################
# 3 Entrypoint #
################

# Add entrypoint and standalone bashio helper
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_entrypoint.sh" "/ha_entrypoint.sh"
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/ha_entrypoint_modif.sh" "/ha_entrypoint_modif.sh"
ADD "https://raw.githubusercontent.com/alexbelgium/hassio-addons/master/.templates/bashio-standalone.sh" "/usr/local/lib/bashio-standalone.sh"
RUN chmod 0755 /ha_entrypoint.sh /ha_entrypoint_modif.sh /usr/local/lib/bashio-standalone.sh && \
    chmod 0644 /usr/local/lib/hamc-common.sh && \
    /ha_entrypoint_modif.sh && \
    rm /ha_entrypoint_modif.sh && \
    chown -R root:root /etc/cont-init.d /etc/services.d /run/s6 && \
    chmod 0700 /etc/cont-init.d /etc/services.d /etc/services.d/minecraft /run/s6 /run/s6/container_environment && \
    chmod 0700 /etc/cont-init.d/*.sh /etc/services.d/minecraft/run

ENTRYPOINT [ "/ha_entrypoint.sh" ]
CMD []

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
ENV BUILD_VERSION="${BUILD_VERSION:-2.0.0}"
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
    org.opencontainers.image.documentation="https://github.com/${BUILD_REPOSITORY}/blob/main/hamc-server-java/README.md" \
    org.opencontainers.image.created="${BUILD_DATE}" \
    org.opencontainers.image.revision="${BUILD_REF}" \
    org.opencontainers.image.version="${BUILD_VERSION}"

#################
# 5 Healthcheck #
#################

HEALTHCHECK --start-period=2m --retries=3 --interval=30s --timeout=10s \
    CMD bash -c 'if [ -r /run/hamc-env/health.env ]; then set -a; . /run/hamc-env/health.env; set +a; fi; exec mc-health'
