#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
set -euo pipefail

# ==============================================================================
# Initialize Bob add-on workspace, permissions, starter scene, and runtime env
# ==============================================================================
# NOTE: All local shell variables use the `bob_opt_` prefix to avoid colliding
# with bashio-standalone.sh's case-insensitive environment variable lookups
# (for example, `ENABLE_LIVE_PREVIEW` would shadow `enable_live_preview`).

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

is_allowed_subdir() {
    local resolved="$1"
    case "$resolved" in
        /config|/config/|/share|/share/|/media|/media/) return 1 ;;
        /config/*|/share/*|/media/*) return 0 ;;
        *) return 1 ;;
    esac
}

is_allowed_script_path() {
    local resolved="$1"
    case "$resolved" in
        /config/*|/share/*|/media/*) return 0 ;;
        *) return 1 ;;
    esac
}

# ------------------------------------------------------------------------------
# Optional PUID / PGID adjustment for the non-root bob user
# ------------------------------------------------------------------------------
bob_cur_uid="$(id -u bob)"
bob_cur_gid="$(id -g bob)"
bob_target_uid="$bob_cur_uid"
bob_target_gid="$bob_cur_gid"

if opt_has_value "PUID"; then
    bob_opt_puid="$(opt_get "PUID")"
    if [[ ! "$bob_opt_puid" =~ ^[0-9]+$ ]] || (( bob_opt_puid < 1 )); then
        bashio::exit.nok "PUID must be a positive integer (got '${bob_opt_puid}')"
    fi
    bob_target_uid="$bob_opt_puid"
fi

if opt_has_value "PGID"; then
    bob_opt_pgid="$(opt_get "PGID")"
    if [[ ! "$bob_opt_pgid" =~ ^[0-9]+$ ]] || (( bob_opt_pgid < 1 )); then
        bashio::exit.nok "PGID must be a positive integer (got '${bob_opt_pgid}')"
    fi
    bob_target_gid="$bob_opt_pgid"
fi

# ------------------------------------------------------------------------------
# Read and validate options BEFORE touching files or writing runtime.env
# ------------------------------------------------------------------------------
bob_opt_live=false
if opt_bool "enable_live_preview"; then bob_opt_live=true; fi

bob_opt_mcp=false
if opt_bool "enable_mcp"; then bob_opt_mcp=true; fi

bob_opt_seed=false
if opt_bool "seed_examples"; then bob_opt_seed=true; fi

bob_opt_raw_work_dir="/config/workspace"
if opt_has_value "work_dir"; then bob_opt_raw_work_dir="$(opt_get "work_dir")"; fi
if [[ ! "$bob_opt_raw_work_dir" =~ ^[A-Za-z0-9._/-]+$ ]]; then
    bashio::exit.nok "work_dir '${bob_opt_raw_work_dir}' contains unsupported characters"
fi
bob_opt_work_dir="$(realpath -m -- "$bob_opt_raw_work_dir")"
if ! is_allowed_subdir "$bob_opt_work_dir"; then
    bashio::exit.nok "work_dir must be a subdirectory of /config, /share, or /media (got '${bob_opt_raw_work_dir}' -> '${bob_opt_work_dir}')"
fi

bob_opt_raw_live_script="scene.pipe"
if opt_has_value "live_script"; then bob_opt_raw_live_script="$(opt_get "live_script")"; fi
if [[ ! "$bob_opt_raw_live_script" =~ ^[A-Za-z0-9._/-]+$ ]]; then
    bashio::exit.nok "live_script '${bob_opt_raw_live_script}' contains unsupported characters"
fi
if [[ "$bob_opt_raw_live_script" == /* ]]; then
    bob_opt_live_script="$(realpath -m -- "$bob_opt_raw_live_script")"
else
    bob_opt_live_script="$(realpath -m -- "${bob_opt_work_dir}/${bob_opt_raw_live_script}")"
fi
if ! is_allowed_script_path "$bob_opt_live_script"; then
    bashio::exit.nok "live_script '${bob_opt_raw_live_script}' resolves to '${bob_opt_live_script}', which must be inside /config, /share, or /media"
fi
if [[ "${bob_opt_live_script,,}" != *.pipe ]]; then
    bashio::exit.nok "live_script must end in .pipe (got '${bob_opt_raw_live_script}')"
fi

bob_opt_live_port="18420"
if opt_has_value "live_internal_port"; then bob_opt_live_port="$(opt_get "live_internal_port")"; fi
if [[ ! "$bob_opt_live_port" =~ ^[0-9]+$ ]] || (( bob_opt_live_port < 1024 || bob_opt_live_port > 65535 )); then
    bashio::exit.nok "live_internal_port must be between 1024 and 65535 (got '${bob_opt_live_port}')"
fi

bob_opt_mcp_port="18421"
if opt_has_value "mcp_internal_port"; then bob_opt_mcp_port="$(opt_get "mcp_internal_port")"; fi
if [[ ! "$bob_opt_mcp_port" =~ ^[0-9]+$ ]] || (( bob_opt_mcp_port < 1024 || bob_opt_mcp_port > 65535 )); then
    bashio::exit.nok "mcp_internal_port must be between 1024 and 65535 (got '${bob_opt_mcp_port}')"
fi

if [[ "$bob_opt_live_port" == "$bob_opt_mcp_port" ]]; then
    bashio::exit.nok "live_internal_port and mcp_internal_port cannot be the same (${bob_opt_live_port})"
fi

bob_opt_mcp_timeout=""
if opt_has_value "mcp_timeout"; then
    bob_opt_mcp_timeout="$(opt_get "mcp_timeout")"
    if [[ ! "$bob_opt_mcp_timeout" =~ ^[0-9]+$ ]] || (( bob_opt_mcp_timeout < 10 || bob_opt_mcp_timeout > 7200 )); then
        bashio::exit.nok "mcp_timeout must be between 10 and 7200 seconds (got '${bob_opt_mcp_timeout}')"
    fi
fi

bob_opt_allowed_origins=""
if opt_has_value "mcp_allowed_origins"; then
    bob_opt_allowed_origins="$(opt_get "mcp_allowed_origins")"
    if [[ ! "$bob_opt_allowed_origins" =~ ^[A-Za-z0-9.:/,_-]*$ ]]; then
        bashio::exit.nok "mcp_allowed_origins contains unsupported characters"
    fi
fi

bob_opt_mcp_api_key=""
bob_opt_key_file="/config/mcp_api_key.txt"
if opt_has_value "mcp_api_key"; then
    bob_opt_mcp_api_key="$(opt_get "mcp_api_key")"
    if (( ${#bob_opt_mcp_api_key} < 16 )); then
        bashio::log.warning "mcp_api_key is shorter than 16 characters; consider using a longer random token."
    fi
elif [[ "$bob_opt_mcp" == "true" ]]; then
    if [[ -L "$bob_opt_key_file" ]]; then
        bashio::exit.nok "Refusing to use symlink at ${bob_opt_key_file}"
    fi
    if [[ -f "$bob_opt_key_file" ]]; then
        bob_opt_mcp_api_key="$(tr -d '\r\n' < "$bob_opt_key_file")"
        if [[ -z "$bob_opt_mcp_api_key" ]]; then
            bashio::exit.nok "Existing key file ${bob_opt_key_file} is empty"
        fi
        chown root:root "$bob_opt_key_file"
        chmod 0600 "$bob_opt_key_file"
        bashio::log.info "Loaded MCP API key from ${bob_opt_key_file}."
    else
        bob_opt_mcp_api_key="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
        (
            umask 077
            printf '%s\n' "$bob_opt_mcp_api_key" > "$bob_opt_key_file"
        )
        chown root:root "$bob_opt_key_file"
        chmod 0600 "$bob_opt_key_file"
        bashio::log.info "Generated MCP API key; stored in ${bob_opt_key_file}"
    fi
fi

# ------------------------------------------------------------------------------
# Apply PUID / PGID changes after all validation succeeded
# ------------------------------------------------------------------------------
if [[ "$bob_target_gid" != "$bob_cur_gid" ]]; then
    groupmod -o -g "$bob_target_gid" bob
    bashio::log.info "Updated bob GID to ${bob_target_gid}"
fi
if [[ "$bob_target_uid" != "$bob_cur_uid" ]]; then
    usermod -o -u "$bob_target_uid" bob
    bashio::log.info "Updated bob UID to ${bob_target_uid}"
fi

# ------------------------------------------------------------------------------
# Prepare directories (no symlink following as root)
# ------------------------------------------------------------------------------
for bob_dir in /config/home "$bob_opt_work_dir" "$(dirname "$bob_opt_live_script")"; do
    if [[ ! -e "$bob_dir" && ! -L "$bob_dir" ]]; then
        install -d -o bob -g bob "$bob_dir"
    fi
done
mkdir -p /var/lib/nginx/body /var/lib/nginx/proxy /var/lib/nginx/fastcgi /var/lib/nginx/uwsgi /var/lib/nginx/scgi

# Keep /config root-owned (only chown Bob's writable subdirectories without following symlinks)
chown -hR bob:bob /var/lib/nginx
if [[ -d /config/home && ! -L /config/home ]]; then chown -hR bob:bob /config/home; fi
if [[ -d "$bob_opt_work_dir" && ! -L "$bob_opt_work_dir" ]]; then chown -hR bob:bob "$bob_opt_work_dir"; fi

if [[ "$bob_opt_seed" == "true" ]]; then
    for bob_seed_dir in /config/examples /config/skills; do
        if [[ ! -e "$bob_seed_dir" && ! -L "$bob_seed_dir" ]]; then
            install -d -o bob -g bob "$bob_seed_dir"
        fi
    done
    if [[ -d /config/examples && ! -L /config/examples ]]; then chown -hR bob:bob /config/examples; fi
    if [[ -d /config/skills && ! -L /config/skills ]]; then chown -hR bob:bob /config/skills; fi
fi

# Seed starter scene, examples, and skills as the unprivileged bob user
if [[ "$bob_opt_live" == "true" && ! -e "$bob_opt_live_script" && ! -L "$bob_opt_live_script" ]]; then
    gosu bob cp /usr/local/share/bob/starter_scene.pipe "$bob_opt_live_script" \
        && bashio::log.info "Created starter scene at ${bob_opt_live_script}" \
        || bashio::log.warning "Failed to create starter scene at ${bob_opt_live_script}"
fi

if [[ "$bob_opt_seed" == "true" ]]; then
    gosu bob mkdir -p /config/skills/bob \
        || bashio::log.warning "Failed to create /config/skills/bob"
    gosu bob cp -rn /usr/local/share/bob/examples/. /config/examples/ 2>/dev/null \
        || bashio::log.warning "Some example files could not be seeded into /config/examples"
    gosu bob cp -rn /usr/local/share/bob/skills/bob/. /config/skills/bob/ 2>/dev/null \
        || bashio::log.warning "Some skill files could not be seeded into /config/skills/bob"
fi

# ------------------------------------------------------------------------------
# Write root-owned runtime env files (0600)
# ------------------------------------------------------------------------------
mkdir -p /run/bob-env
chown root:root /run/bob-env
chmod 0700 /run/bob-env

bob_runtime_env="/run/bob-env/runtime.env"
bob_secret_env="/run/bob-env/mcp-secret.env"
rm -f "$bob_runtime_env" "$bob_secret_env"
umask 077

{
    printf 'BOB_ENABLE_LIVE_PREVIEW=%q\n' "$bob_opt_live"
    printf 'BOB_ENABLE_MCP=%q\n' "$bob_opt_mcp"
    printf 'BOB_WORK_DIR=%q\n' "$bob_opt_work_dir"
    printf 'BOB_LIVE_SCRIPT=%q\n' "$bob_opt_live_script"
    printf 'BOB_LIVE_INTERNAL_PORT=%q\n' "$bob_opt_live_port"
    printf 'BOB_MCP_INTERNAL_PORT=%q\n' "$bob_opt_mcp_port"
    if [[ -n "$bob_opt_mcp_timeout" ]]; then
        printf 'BOB_MCP_TIMEOUT=%q\n' "$bob_opt_mcp_timeout"
    fi
    if [[ -n "$bob_opt_allowed_origins" ]]; then
        printf 'BOB_MCP_ALLOWED_ORIGINS=%q\n' "$bob_opt_allowed_origins"
    fi
} > "$bob_runtime_env"
chmod 0600 "$bob_runtime_env"
chown root:root "$bob_runtime_env"

if [[ -n "$bob_opt_mcp_api_key" ]]; then
    printf 'BOB_MCP_API_KEY=%q\n' "$bob_opt_mcp_api_key" > "$bob_secret_env"
    chmod 0600 "$bob_secret_env"
    chown root:root "$bob_secret_env"
    bashio::log.info "MCP authentication enabled."
fi

bob_arch="$(uname -m)"
bob_exec_mode="qemu-x86_64"
if [[ "${BOB_FORCE_QEMU:-0}" != "1" ]]; then
    case "$bob_arch" in
        x86_64|amd64)
            if grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw avx2 \
                && grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw fma \
                && grep -m1 "^flags" /proc/cpuinfo 2>/dev/null | grep -qw bmi2; then
                bob_exec_mode="native"
            fi
            ;;
    esac
fi

if [[ "$bob_exec_mode" == "qemu-x86_64" && ( "$bob_arch" == "x86_64" || "$bob_arch" == "amd64" ) ]]; then
    bashio::log.info "Running Bob via qemu-x86_64 emulation (CPU lacks AVX2/FMA/BMI2). On a VM (e.g. Proxmox/KVM), switching CPU type to 'host' enables native speed if supported."
fi

bob_ver="$(/usr/local/bin/bob version 2>/dev/null | head -n 1 || echo 'unknown')"
bashio::log.info "Bob initialized (${bob_ver}) | arch=${bob_arch} | exec_mode=${bob_exec_mode} | work_dir=${bob_opt_work_dir} | live_preview=${bob_opt_live} | mcp=${bob_opt_mcp}"
