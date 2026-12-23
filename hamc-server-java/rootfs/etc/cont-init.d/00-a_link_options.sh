#!/usr/bin/env bash
set -euo pipefail
umask 077

mkdir -p /data

# Link existing /hassio_data/options.json to /data/options.json to ensure HA configuration options are picked up
if [ -f /hassio_data/options.json ] && [ ! -L /hassio_data/options.json ]; then
    chown root:root /hassio_data/options.json 2>/dev/null || true
    chmod 0600 /hassio_data/options.json 2>/dev/null || true
    if [ -d /data/options.json ] && [ ! -L /data/options.json ]; then
        rm -rf /data/options.json
    fi
    ln -sfn /hassio_data/options.json /data/options.json
fi
