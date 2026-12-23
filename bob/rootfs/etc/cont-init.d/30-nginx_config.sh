#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
set -euo pipefail

# ==============================================================================
# Generate Nginx edge configuration for Bob:
# - Port 8099: Home Assistant Ingress (172.30.32.2 only) -> bob-live
# - Port 8420: Direct Live 3D Preview Web UI (optional SSL) -> bob-live
# - Port 8421: MCP HTTP/SSE server (optional SSL) -> bob-mcp-http
# ==============================================================================

opt_has_value() {
    local key="$1"
    local val=""
    if bashio::config.has_value "$key" 2>/dev/null; then
        val="$(bashio::config "$key" 2>/dev/null || true)"
        [[ -n "$val" && "$val" != "null" ]]
    else
        return 1
    fi
}

opt_get() {
    local key="$1"
    bashio::config "$key" 2>/dev/null || true
}

opt_bool() {
    local key="$1"
    bashio::config.true "$key" 2>/dev/null
}

if [[ ! -r /run/bob-env/runtime.env ]]; then
    bashio::exit.nok "Missing /run/bob-env/runtime.env (20-bob_init.sh did not complete)."
fi
# shellcheck disable=SC1091
. /run/bob-env/runtime.env

mkdir -p /etc/nginx/servers /var/log/nginx /var/lib/nginx/body /var/lib/nginx/proxy /var/lib/nginx/fastcgi /var/lib/nginx/uwsgi /var/lib/nginx/scgi
chown -hR bob:bob /var/lib/nginx

CONF_FILE="/etc/nginx/servers/bob.conf"
rm -f "$CONF_FILE"

# ------------------------------------------------------------------------------
# Optional SSL / TLS termination (ports 8420 and 8421; Ingress 8099 stays HTTP)
# ------------------------------------------------------------------------------
SSL_LISTEN_OPTS=""
SSL_BLOCK=""

if opt_bool "ssl"; then
    v_certfile="fullchain.pem"
    v_keyfile="privkey.pem"
    if opt_has_value "certfile"; then v_certfile="$(opt_get "certfile")"; fi
    if opt_has_value "keyfile"; then v_keyfile="$(opt_get "keyfile")"; fi

    for ssl_pair in "certfile:${v_certfile}" "keyfile:${v_keyfile}"; do
        ssl_name="${ssl_pair%%:*}"
        ssl_val="${ssl_pair#*:}"
        if [[ ! "$ssl_val" =~ ^[A-Za-z0-9._/-]+$ ]] || [[ "$ssl_val" == *".."* ]]; then
            bashio::exit.nok "${ssl_name} contains invalid characters or path traversal: '${ssl_val}'"
        fi
    done

    CERT_PATH="$(realpath -e -- "/ssl/${v_certfile}" 2>/dev/null || true)"
    KEY_PATH="$(realpath -e -- "/ssl/${v_keyfile}" 2>/dev/null || true)"
    case "$CERT_PATH" in
        /ssl/*) ;;
        *) bashio::exit.nok "SSL enabled, but certfile '${v_certfile}' does not resolve to an existing file inside /ssl" ;;
    esac
    case "$KEY_PATH" in
        /ssl/*) ;;
        *) bashio::exit.nok "SSL enabled, but keyfile '${v_keyfile}' does not resolve to an existing file inside /ssl" ;;
    esac
    if [[ ! -f "$CERT_PATH" ]]; then
        bashio::exit.nok "SSL enabled, but certificate file is not a regular file: ${CERT_PATH}"
    fi
    if [[ ! -f "$KEY_PATH" ]]; then
        bashio::exit.nok "SSL enabled, but private key file is not a regular file: ${KEY_PATH}"
    fi

    SSL_LISTEN_OPTS=" ssl http2"
    SSL_BLOCK=$(cat <<EOF
    ssl_certificate     ${CERT_PATH};
    ssl_certificate_key ${KEY_PATH};
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305;
    ssl_prefer_server_ciphers on;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 10m;
EOF
)
    bashio::log.info "Nginx SSL/TLS enabled on ports 8420 and 8421 using ${CERT_PATH}"
fi

# ------------------------------------------------------------------------------
# Location blocks for live preview and MCP
# ------------------------------------------------------------------------------
if [[ "${BOB_ENABLE_LIVE_PREVIEW:-false}" == "true" ]]; then
    LIVE_LOCATIONS=$(cat <<EOF
    location = /events {
        if (\$http_sec_fetch_site = "cross-site") {
            return 403;
        }
        proxy_pass http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host 127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_set_header Origin http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_set_header Sec-Fetch-Site same-origin;
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }

    location = /render {
        if (\$http_sec_fetch_site = "cross-site") {
            return 403;
        }
        proxy_pass http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_http_version 1.1;
        proxy_set_header Host 127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_set_header Origin http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_set_header Sec-Fetch-Site same-origin;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }

    location ~ ^/(state|model\.glb|render\.png)\$ {
        if (\$http_sec_fetch_site = "cross-site") {
            return 403;
        }
        proxy_pass http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_http_version 1.1;
        proxy_set_header Host 127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_set_header Origin http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_set_header Sec-Fetch-Site same-origin;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }

    location / {
        proxy_pass http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_http_version 1.1;
        proxy_set_header Host 127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_set_header Origin http://127.0.0.1:${BOB_LIVE_INTERNAL_PORT};
        proxy_set_header Sec-Fetch-Site same-origin;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }
EOF
)
else
    LIVE_LOCATIONS=$(cat <<'EOF'
    location / {
        default_type text/plain;
        return 503 "Bob Live 3D Preview is disabled in the add-on configuration.\n";
    }
EOF
)
fi

if [[ "${BOB_ENABLE_MCP:-false}" == "true" ]]; then
    MCP_LOCATIONS=$(cat <<EOF
    location / {
        proxy_pass http://127.0.0.1:${BOB_MCP_INTERNAL_PORT};
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
EOF
)
else
    MCP_LOCATIONS=$(cat <<'EOF'
    location / {
        default_type text/plain;
        return 503 "Bob MCP Server is disabled in the add-on configuration.\n";
    }
EOF
)
fi

cat > "$CONF_FILE" <<EOF
# Home Assistant Ingress -> Bob Live 3D Preview (plain HTTP, Supervisor only)
server {
    listen 8099;
    allow 172.30.32.2;
    deny all;

${LIVE_LOCATIONS}
}

# Direct Live 3D Preview Web UI
server {
    listen 8420${SSL_LISTEN_OPTS};
${SSL_BLOCK}

${LIVE_LOCATIONS}
}

# Bob MCP Server (Streamable HTTP /mcp + Legacy HTTP+SSE /sse & /messages)
server {
    listen 8421${SSL_LISTEN_OPTS};
${SSL_BLOCK}

${MCP_LOCATIONS}
}
EOF

nginx -t
bashio::log.info "Nginx configuration validated (ingress=8099, live=8420, mcp=8421)."
