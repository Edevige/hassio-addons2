#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
set -euo pipefail

# ==============================================================================
# Generate Nginx edge configuration for OpenMausBot:
# - Port 8080: Full reverse proxy (/hooks/* -> hooks.sock, / -> http.sock)
# - Port 8801: Webhook-only server (/hooks/* and /health -> hooks.sock)
# - Optional SSL/TLS from /ssl
# - Strict X-Forwarded-For / X-Forwarded-Proto trust rules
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

mkdir -p /etc/nginx/servers /var/log/nginx /var/lib/nginx/body /var/lib/nginx/proxy /var/lib/nginx/fastcgi /var/lib/nginx/uwsgi /var/lib/nginx/scgi
chown -hR maus:maus /var/lib/nginx
CONF_FILE="/etc/nginx/servers/openmausbot.conf"
rm -f "$CONF_FILE"

# ------------------------------------------------------------------------------
# SSL / TLS configuration
# ------------------------------------------------------------------------------
SSL_ENABLED=false
SSL_LISTEN_OPTS=""
SSL_BLOCK=""

if opt_bool "ssl"; then
    SSL_ENABLED=true
    omb_v_certfile="fullchain.pem"
    omb_v_keyfile="privkey.pem"
    if opt_has_value "certfile"; then omb_v_certfile="$(opt_get "certfile")"; fi
    if opt_has_value "keyfile"; then omb_v_keyfile="$(opt_get "keyfile")"; fi

    for ssl_pair in "certfile:${omb_v_certfile}" "keyfile:${omb_v_keyfile}"; do
        ssl_name="${ssl_pair%%:*}"
        ssl_val="${ssl_pair#*:}"
        if [[ ! "$ssl_val" =~ ^[A-Za-z0-9._/-]+$ ]] || [[ "$ssl_val" == *".."* ]]; then
            bashio::exit.nok "${ssl_name} contains invalid characters or path traversal: '${ssl_val}'"
        fi
    done

    CERT_PATH="$(realpath -e -- "/ssl/${omb_v_certfile}" 2>/dev/null || true)"
    KEY_PATH="$(realpath -e -- "/ssl/${omb_v_keyfile}" 2>/dev/null || true)"
    case "$CERT_PATH" in
        /ssl/*) ;;
        *) bashio::exit.nok "SSL enabled, but certfile '${omb_v_certfile}' does not resolve to an existing file inside /ssl" ;;
    esac
    case "$KEY_PATH" in
        /ssl/*) ;;
        *) bashio::exit.nok "SSL enabled, but keyfile '${omb_v_keyfile}' does not resolve to an existing file inside /ssl" ;;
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
    bashio::log.info "Nginx SSL/TLS enabled using ${CERT_PATH}"
fi

# ------------------------------------------------------------------------------
# Trusted reverse proxy handling (realip + geo + X-Forwarded-Proto map)
# ------------------------------------------------------------------------------
PROXY_GLOBALS=""
REALIP_DIRECTIVES=""
FWD_PROTO_EXPR='$scheme'

omb_v_https_host=""
if opt_has_value "https_host"; then
    omb_v_https_host="$(opt_get "https_host")"
    omb_v_https_host="${omb_v_https_host,,}"
    if [[ ! "$omb_v_https_host" =~ ^[a-z0-9.-]+$ ]]; then
        bashio::exit.nok "https_host must be a bare hostname without scheme or path (got '${omb_v_https_host}')"
    fi
fi

if opt_has_value "trusted_proxy_cidrs"; then
    RAW_CIDRS="$(opt_get "trusted_proxy_cidrs")"
    RAW_CIDRS="${RAW_CIDRS//,/ }"
    declare -a CIDRS=()
    for token in $RAW_CIDRS; do
        if [[ ! "$token" =~ ^[0-9a-fA-F:.]+(/[0-9]{1,3})?$ ]]; then
            bashio::exit.nok "Invalid IP/CIDR entry in trusted_proxy_cidrs: '${token}'"
        fi
        CIDRS+=("$token")
    done

    if (( ${#CIDRS[@]} > 0 )); then
        GEO_LINES=""
        REALIP_LINES=""
        for cidr in "${CIDRS[@]}"; do
            GEO_LINES="${GEO_LINES}    ${cidr} 1;"$'\n'
            REALIP_LINES="${REALIP_LINES}set_real_ip_from ${cidr};"$'\n'
        done

        REALIP_DIRECTIVES=$(cat <<EOF
${REALIP_LINES}real_ip_header X-Forwarded-For;
real_ip_recursive on;
EOF
)

        if [[ -n "$omb_v_https_host" ]]; then
            PROXY_GLOBALS=$(cat <<EOF
geo \$realip_remote_addr \$omb_is_trusted_proxy {
    default 0;
${GEO_LINES}}

map \$host \$omb_https_host_ok {
    default 0;
    "${omb_v_https_host}" 1;
}

map "\$omb_is_trusted_proxy:\$omb_https_host_ok:\$http_x_forwarded_proto" \$omb_forwarded_proto {
    ~*^1:1:https\$ https;
    ~*^1:1:http\$  http;
    default       \$scheme;
}
EOF
)
            bashio::log.info "Configured trusted proxy CIDRs (${#CIDRS[@]}) restricted to https_host='${omb_v_https_host}'."
        else
            PROXY_GLOBALS=$(cat <<EOF
geo \$realip_remote_addr \$omb_is_trusted_proxy {
    default 0;
${GEO_LINES}}

map "\$omb_is_trusted_proxy:\$http_x_forwarded_proto" \$omb_forwarded_proto {
    ~*^1:https\$ https;
    ~*^1:http\$  http;
    default     \$scheme;
}
EOF
)
            bashio::log.info "Configured trusted proxy CIDRs (${#CIDRS[@]})."
        fi
        FWD_PROTO_EXPR='$omb_forwarded_proto'
    fi
elif [[ -n "$omb_v_https_host" ]]; then
    bashio::log.warning "https_host is set without trusted_proxy_cidrs; ignoring X-Forwarded-Proto from untrusted peers."
fi

# ------------------------------------------------------------------------------
# Platform admin route block (matches deploy/Caddyfile, hardened for case/subpaths)
# ------------------------------------------------------------------------------
PLATFORM_ADMIN_BLOCK=""
if ! opt_bool "allow_platform_admin"; then
    PLATFORM_ADMIN_BLOCK=$(cat <<'EOF'
    location ~* ^/api/bots/[^/]+/bot-api/platform(/|$) {
        return 404;
    }
EOF
)
else
    bashio::log.warning "allow_platform_admin is enabled: /api/bots/:id/bot-api/platform is reachable through port 8080."
fi

# ------------------------------------------------------------------------------
# Write /etc/nginx/servers/openmausbot.conf
# ------------------------------------------------------------------------------
cat > "$CONF_FILE" <<EOF
# Generated by 30-nginx_config.sh

${PROXY_GLOBALS}
${REALIP_DIRECTIVES}

# Primary edge: Web UI, API, SSE, WebSockets, and /hooks/*
server {
    listen 8080${SSL_LISTEN_OPTS} default_server;
    server_name _;

${SSL_BLOCK}

    client_max_body_size 0;
    proxy_http_version 1.1;
    proxy_buffering off;
    proxy_request_buffering off;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;

    # Preserve real Host and drop untrusted client-supplied X-Forwarded-For.
    # When trusted_proxy_cidrs is configured, realip rewrites \$remote_addr to the real client IP.
    proxy_set_header Host \$http_host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$remote_addr;
    proxy_set_header X-Forwarded-Proto ${FWD_PROTO_EXPR};
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$connection_upgrade;
    proxy_set_header Accept-Encoding "";

    # Webhook ingress (secret-authenticated, no session cookie needed)
    location ^~ /hooks/ {
        proxy_pass http://unix:/run/openmausbot/hooks.sock;
    }

${PLATFORM_ADMIN_BLOCK}

    location / {
        proxy_pass http://unix:/run/openmausbot/http.sock;
    }
}

# Dedicated webhook-only edge (opt-in host port mapping; never collides with internal webhook_port)
server {
    listen 8801${SSL_LISTEN_OPTS} default_server;
    server_name _;

${SSL_BLOCK}

    client_max_body_size 1m;
    proxy_http_version 1.1;
    proxy_buffering off;
    proxy_read_timeout 60s;
    proxy_send_timeout 60s;

    proxy_set_header Host \$http_host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$remote_addr;
    proxy_set_header X-Forwarded-Proto ${FWD_PROTO_EXPR};

    location ^~ /hooks/ {
        proxy_pass http://unix:/run/openmausbot/hooks.sock;
    }

    location = /health {
        proxy_pass http://unix:/run/openmausbot/hooks.sock;
    }

    location / {
        return 404;
    }
}
EOF

# Fail fast if Nginx config is invalid
nginx -t
bashio::log.info "Nginx configuration validated (SSL=${SSL_ENABLED})."
