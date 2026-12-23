#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
set -euo pipefail
umask 077

# ==============================================================================
# HAMC Server Java initialization:
# - Lock down root-owned /run/hamc-env, /.env, /etc/environment, /run/s6,
#   /etc/cont-init.d, /etc/services.d, and /root/.bashrc
# - Strip generated addon env block from world-readable /etc/bash.bashrc
# - Enforce non-root PUID/PGID (1..65534) and block SKIP_SUDO/LD_*/shell vars
# - Validate LEVEL, health host/port, memory, EULA, RCON, AutoPause/AutoStop,
#   JVM flags, resource packs, and modpack options
# - Sanitize blank optional env vars (avoids itzg single-'=' INIT_MEMORY trap)
# - Generate /run/hamc-env/runtime.env and non-secret /run/hamc-env/health.env
# ==============================================================================

# shellcheck source=/usr/local/lib/hamc-common.sh
. /usr/local/lib/hamc-common.sh

ENV_DIR="/run/hamc-env"
RUNTIME_ENV="${ENV_DIR}/runtime.env"
HEALTH_ENV="${ENV_DIR}/health.env"

runtime_tmp=""
health_tmp=""
bashrc_tmp=""
cleanup_tmp() {
    rm -f -- "${runtime_tmp:-}" "${health_tmp:-}" "${bashrc_tmp:-}" 2>/dev/null || true
}
trap cleanup_tmp EXIT

# ------------------------------------------------------------------------------
# Lock down root-owned runtime, init/service, and generated env files
# ------------------------------------------------------------------------------
mkdir -p "$ENV_DIR" /data
chown root:root "$ENV_DIR"
chmod 0700 "$ENV_DIR"

for sys_env_file in /.env /etc/environment; do
    if [[ -f "$sys_env_file" && ! -L "$sys_env_file" ]]; then
        chown root:root "$sys_env_file"
        chmod 0600 "$sys_env_file"
    fi
done

for priv_dir in /run/s6 /run/s6/container_environment; do
    if [[ -d "$priv_dir" && ! -L "$priv_dir" ]]; then
        chown root:root "$priv_dir"
        chmod 0700 "$priv_dir"
    fi
done

if [[ -d /run/s6/container_environment && ! -L /run/s6/container_environment ]]; then
    find /run/s6/container_environment -maxdepth 1 -type f -exec chown root:root {} + -exec chmod 0600 {} +
fi

for root_script_dir in /etc/cont-init.d /etc/services.d; do
    if [[ -d "$root_script_dir" && ! -L "$root_script_dir" ]]; then
        chown -hR root:root "$root_script_dir"
        find "$root_script_dir" -type d -exec chmod 0700 {} +
        find "$root_script_dir" -type f -exec chmod 0700 {} +
    fi
done

if [[ -d /root && ! -L /root ]]; then
    chmod 0700 /root
    if [[ -f /root/.bashrc && ! -L /root/.bashrc ]]; then
        chown root:root /root/.bashrc
        chmod 0600 /root/.bashrc
    fi
fi

# Strip any secret-bearing block 00-global_var.sh injected into world-readable /etc/bash.bashrc
if [[ -f /etc/bash.bashrc && ! -L /etc/bash.bashrc ]]; then
    if grep -qF "# --- BEGIN ADDON ENV (generated) ---" /etc/bash.bashrc; then
        bashrc_tmp="$(mktemp /etc/bash.bashrc.XXXXXX)"
        awk '
            $0 == "# --- BEGIN ADDON ENV (generated) ---" { skip=1; next }
            $0 == "# --- END ADDON ENV (generated) ---" { skip=0; next }
            !skip { print }
        ' /etc/bash.bashrc > "$bashrc_tmp"
        chown root:root "$bashrc_tmp"
        chmod 0644 "$bashrc_tmp"
        mv -f "$bashrc_tmp" /etc/bash.bashrc
        bashrc_tmp=""
    fi
fi

# ------------------------------------------------------------------------------
# Validate PUID / PGID (non-root 1..65534; never use UID, which is readonly in bash)
# ------------------------------------------------------------------------------
TARGET_UID="${PUID:-1000}"
TARGET_GID="${PGID:-1000}"

if [[ ! "$TARGET_UID" =~ ^[0-9]+$ ]] || (( TARGET_UID < 1 || TARGET_UID > 65534 )); then
    bashio::log.warning "Invalid or disallowed PUID '${TARGET_UID}' (must be 1-65534; root is disallowed); falling back to 1000."
    TARGET_UID="1000"
fi

if [[ ! "$TARGET_GID" =~ ^[0-9]+$ ]] || (( TARGET_GID < 1 || TARGET_GID > 65534 )); then
    bashio::log.warning "Invalid or disallowed PGID '${TARGET_GID}' (must be 1-65534; root is disallowed); falling back to 1000."
    TARGET_GID="1000"
fi

# Enforce non-root privilege drop
if hamc_is_true "${SKIP_SUDO:-false}"; then
    bashio::log.warning "SKIP_SUDO is disallowed for security reasons; forcing SKIP_SUDO=false so Minecraft runs non-root."
fi

# Block dangerous loader/shell injection variables
DANGEROUS_VARS=(
    LD_PRELOAD
    LD_LIBRARY_PATH
    BASH_ENV
    ENV
    PROMPT_COMMAND
    CDPATH
    GLOBIGNORE
)
for danger_var in "${DANGEROUS_VARS[@]}"; do
    if [[ -n "${!danger_var:-}" ]]; then
        bashio::log.warning "Disallowed environment variable '${danger_var}' detected; unsetting it before launching Minecraft."
    fi
done

# Validate UMASK (default 0027 for restrictive group-readable files)
EFFECTIVE_UMASK="${UMASK:-0027}"
if [[ ! "$EFFECTIVE_UMASK" =~ ^[0-7]{3,4}$ ]]; then
    bashio::log.warning "Invalid UMASK '${EFFECTIVE_UMASK}'; falling back to 0027."
    EFFECTIVE_UMASK="0027"
fi

# ------------------------------------------------------------------------------
# Path traversal & config-error checks
# ------------------------------------------------------------------------------
HAMC_CONFIG_ERROR=""
LEVEL_VAL="${LEVEL:-world}"
if [[ "$LEVEL_VAL" == /* || "$LEVEL_VAL" == ".." || "$LEVEL_VAL" == */.. || "$LEVEL_VAL" == ../* || "$LEVEL_VAL" == */../* ]]; then
    HAMC_CONFIG_ERROR="Invalid LEVEL '${LEVEL_VAL}': absolute paths and '..' traversal are not allowed."
    bashio::log.error "$HAMC_CONFIG_ERROR"
fi

# ------------------------------------------------------------------------------
# EULA notice
# ------------------------------------------------------------------------------
if ! hamc_is_true "${EULA:-false}" && ! hamc_eula_file_accepted; then
    bashio::log.warning "Minecraft EULA has not been accepted yet."
    bashio::log.warning "Review https://www.minecraft.net/eula and enable 'EULA: true' in the add-on configuration to start the server."
fi

# ------------------------------------------------------------------------------
# Online mode warning
# ------------------------------------------------------------------------------
if [[ -n "${ONLINE_MODE+x}" ]] && ! hamc_is_true "${ONLINE_MODE}"; then
    bashio::log.warning "ONLINE_MODE is disabled; Mojang/Microsoft authentication is off and players can spoof usernames (including OPS)."
fi

# ------------------------------------------------------------------------------
# Memory validation
# ------------------------------------------------------------------------------
if [[ -z "${MEMORY:-}" ]]; then
    MEMORY="2G"
fi

for mem_var in MEMORY INIT_MEMORY MAX_MEMORY; do
    mem_val="${!mem_var:-}"
    if [[ -n "$mem_val" && ! "$mem_val" =~ ^[1-9][0-9]*([kKmMgG]|(\.[0-9]+)?%)?$ ]]; then
        bashio::log.warning "${mem_var}='${mem_val}' does not match expected JVM size format (e.g. 2G, 4096M, or 75%)."
    fi
done

# ------------------------------------------------------------------------------
# JVM flag conflict check
# ------------------------------------------------------------------------------
if hamc_is_true "${USE_AIKAR_FLAGS:-false}" && hamc_is_true "${USE_MEOWICE_FLAGS:-false}"; then
    bashio::log.warning "Both USE_AIKAR_FLAGS and USE_MEOWICE_FLAGS are enabled; upstream prioritizes MeowIce's flags. Enable only one."
fi

# ------------------------------------------------------------------------------
# Resource pack validation
# ------------------------------------------------------------------------------
if [[ -n "${RESOURCE_PACK:-}" && ! "${RESOURCE_PACK}" =~ ^https?:// ]]; then
    bashio::log.warning "RESOURCE_PACK='${RESOURCE_PACK}' is not an http:// or https:// URL; player clients will not be able to download it."
fi
if [[ -n "${RESOURCE_PACK_SHA1:-}" && ! "${RESOURCE_PACK_SHA1}" =~ ^[0-9a-fA-F]{40}$ ]]; then
    bashio::log.warning "RESOURCE_PACK_SHA1 does not appear to be a valid 40-character hex SHA-1 hash."
fi

# ------------------------------------------------------------------------------
# Auto-Pause / Auto-Stop mutual exclusion & RCON dependency
# ------------------------------------------------------------------------------
EFFECTIVE_ENABLE_AUTOPAUSE="${ENABLE_AUTOPAUSE:-false}"
EFFECTIVE_ENABLE_AUTOSTOP="${ENABLE_AUTOSTOP:-false}"

if hamc_is_true "$EFFECTIVE_ENABLE_AUTOPAUSE" && hamc_is_true "$EFFECTIVE_ENABLE_AUTOSTOP"; then
    bashio::log.warning "ENABLE_AUTOPAUSE and ENABLE_AUTOSTOP are incompatible; disabling ENABLE_AUTOSTOP."
    EFFECTIVE_ENABLE_AUTOSTOP="false"
fi

if hamc_is_true "$EFFECTIVE_ENABLE_AUTOPAUSE" && ! hamc_is_true "${ENABLE_RCON:-true}"; then
    bashio::log.warning "ENABLE_AUTOPAUSE works best with ENABLE_RCON=true for graceful shutdown and coordination."
fi

# ------------------------------------------------------------------------------
# RCON password strength check (never log the password value)
# ------------------------------------------------------------------------------
if hamc_is_true "${ENABLE_RCON:-true}"; then
    if [[ -z "${RCON_PASSWORD:-}" ]]; then
        bashio::log.info "RCON_PASSWORD is empty; itzg will generate a random RCON password on each startup."
    else
        rcon_lower="${RCON_PASSWORD,,}"
        case "$rcon_lower" in
            test|minecraft|password|admin|12345678|changeme|rcon|qwerty)
                bashio::log.warning "RCON_PASSWORD matches a common weak default. Set a strong password (>= 12 chars) before exposing port 25575."
                ;;
            *)
                if (( ${#RCON_PASSWORD} < 12 )); then
                    bashio::log.warning "RCON_PASSWORD is shorter than 12 characters. Set a strong password before exposing port 25575."
                fi
                ;;
        esac
    fi
fi

# ------------------------------------------------------------------------------
# Server type / modpack / deprecation checks
# ------------------------------------------------------------------------------
SERVER_TYPE="${TYPE:-VANILLA}"
SERVER_TYPE_UPPER="${SERVER_TYPE^^}"

if [[ -n "${MOD_PLATFORM:-}" ]]; then
    bashio::log.warning "MOD_PLATFORM is deprecated upstream; use TYPE or MODPACK_PLATFORM instead."
fi

if [[ -n "${MODPACK_PLATFORM:-}" && "$SERVER_TYPE_UPPER" != "VANILLA" ]]; then
    bashio::log.warning "Both TYPE (${SERVER_TYPE}) and MODPACK_PLATFORM (${MODPACK_PLATFORM}) are set; prefer setting only one."
fi

case "$SERVER_TYPE_UPPER" in
    CURSEFORGE)
        bashio::log.warning "TYPE=CURSEFORGE is deprecated upstream; use TYPE=AUTO_CURSEFORGE for new deployments."
        ;;
    AUTO_CURSEFORGE)
        if [[ -z "${CF_PAGE_URL:-}" && -z "${CF_SLUG:-}" ]]; then
            bashio::log.warning "TYPE=AUTO_CURSEFORGE requires either CF_PAGE_URL or CF_SLUG to be set."
        fi
        ;;
    MODRINTH)
        if [[ -z "${MODRINTH_MODPACK:-}" ]]; then
            bashio::log.warning "TYPE=MODRINTH requires MODRINTH_MODPACK to be set."
        fi
        ;;
    FTBA)
        if [[ -z "${FTB_MODPACK_ID:-}" ]]; then
            bashio::log.warning "TYPE=FTBA requires FTB_MODPACK_ID to be set."
        fi
        ;;
    CUSTOM)
        if [[ -z "${CUSTOM_SERVER:-}" ]]; then
            bashio::log.warning "TYPE=CUSTOM requires CUSTOM_SERVER (or CUSTOM_JAR_EXEC via env_vars) to be set."
        fi
        ;;
esac

# ------------------------------------------------------------------------------
# Validate healthcheck host & port against flag injection
# ------------------------------------------------------------------------------
HEALTH_HOST="${SERVER_HOST:-localhost}"
if [[ ! "$HEALTH_HOST" =~ ^[A-Za-z0-9._:-]+$ || "$HEALTH_HOST" == -* ]]; then
    bashio::log.warning "Invalid SERVER_HOST '${HEALTH_HOST}' for healthcheck; falling back to 'localhost'."
    HEALTH_HOST="localhost"
fi

HEALTH_PORT="${SERVER_PORT:-25565}"
if [[ ! "$HEALTH_PORT" =~ ^[0-9]+$ ]] || (( HEALTH_PORT < 1 || HEALTH_PORT > 65535 )); then
    bashio::log.warning "Invalid SERVER_PORT '${HEALTH_PORT}' for healthcheck; falling back to 25565."
    HEALTH_PORT="25565"
fi

# ------------------------------------------------------------------------------
# Write /run/hamc-env/runtime.env (0600, root:root)
# Unset blank optional variables so itzg defaults (e.g. INIT_MEMORY=${MEMORY})
# work as intended instead of seeing empty strings.
# ------------------------------------------------------------------------------
OPTIONAL_UNSET_VARS=(
    ICON
    OVERRIDE_ICON
    LEVEL_TYPE
    SEED
    SIMULATION_DISTANCE
    MAX_WORLD_SIZE
    MAX_BUILD_HEIGHT
    MAX_TICK_TIME
    PLAYER_IDLE_TIMEOUT
    GENERATE_STRUCTURES
    SPAWN_ANIMALS
    SPAWN_MONSTERS
    SPAWN_NPCS
    ENFORCE_SECURE_PROFILE
    ANNOUNCE_PLAYER_ACHIEVEMENTS
    ENFORCE_WHITELIST
    WHITELIST
    EXISTING_WHITELIST_FILE
    OPS
    EXISTING_OPS_FILE
    OP_PERMISSION_LEVEL
    RESOURCE_PACK
    RESOURCE_PACK_SHA1
    RESOURCE_PACK_ENFORCE
    INIT_MEMORY
    MAX_MEMORY
    USE_SIMD_FLAGS
    JVM_OPTS
    JVM_XX_OPTS
    JVM_DD_OPTS
    EXTRA_ARGS
    CF_API_KEY
    CF_PAGE_URL
    CF_SLUG
    CF_FILE_ID
    CF_FILENAME_MATCHER
    CF_EXCLUDE_MODS
    CF_FORCE_INCLUDE_MODS
    MODRINTH_MODPACK
    MODRINTH_LOADER
    MODRINTH_VERSION
    MODRINTH_PROJECTS
    MODRINTH_DOWNLOAD_DEPENDENCIES
    FTB_MODPACK_ID
    FTB_MODPACK_VERSION_ID
    SPIGET_RESOURCES
    CUSTOM_SERVER
    RCON_PASSWORD
    BROADCAST_RCON_TO_OPS
    ENABLE_QUERY
    ENABLE_AUTOPAUSE
    AUTOPAUSE_TIMEOUT_EST
    AUTOPAUSE_TIMEOUT_INIT
    AUTOPAUSE_KNOCK_INTERFACE
    ENABLE_AUTOSTOP
    AUTOSTOP_TIMEOUT_EST
    AUTOSTOP_TIMEOUT_INIT
    STOP_SERVER_ANNOUNCE_DELAY
    DISABLE_HEALTHCHECK
    TZ
)

runtime_tmp="$(mktemp "${ENV_DIR}/runtime.env.XXXXXX")"
{
    echo "# Generated by 20-hamc_init.sh"
    echo "export MEMORY=$(hamc_shell_quote "$MEMORY")"
    echo "export TARGET_UID=$(hamc_shell_quote "$TARGET_UID")"
    echo "export TARGET_GID=$(hamc_shell_quote "$TARGET_GID")"
    echo "export SKIP_SUDO='false'"
    echo "export UMASK=$(hamc_shell_quote "$EFFECTIVE_UMASK")"
    if [[ -n "$HAMC_CONFIG_ERROR" ]]; then
        echo "export HAMC_CONFIG_ERROR=$(hamc_shell_quote "$HAMC_CONFIG_ERROR")"
    fi
    for danger_var in "${DANGEROUS_VARS[@]}"; do
        echo "unset ${danger_var}"
    done
    force_autostop_false=false
    if hamc_is_true "$EFFECTIVE_ENABLE_AUTOPAUSE" && [[ "${ENABLE_AUTOSTOP:-false}" != "$EFFECTIVE_ENABLE_AUTOSTOP" ]]; then
        force_autostop_false=true
        echo "export ENABLE_AUTOSTOP='false'"
    fi
    for var_name in "${OPTIONAL_UNSET_VARS[@]}"; do
        if [[ "$var_name" == "ENABLE_AUTOSTOP" && "$force_autostop_false" == "true" ]]; then
            continue
        fi
        if [[ -z "${!var_name:-}" ]]; then
            echo "unset ${var_name}"
        fi
    done
} > "$runtime_tmp"
chown root:root "$runtime_tmp"
chmod 0600 "$runtime_tmp"
mv -f "$runtime_tmp" "$RUNTIME_ENV"
runtime_tmp=""

# ------------------------------------------------------------------------------
# Write non-secret /run/hamc-env/health.env (0600, root:root) for mc-health
# ------------------------------------------------------------------------------
health_tmp="$(mktemp "${ENV_DIR}/health.env.XXXXXX")"
{
    echo "# Generated by 20-hamc_init.sh (non-secret healthcheck settings)"
    echo "SERVER_HOST=$(hamc_shell_quote "$HEALTH_HOST")"
    echo "SERVER_PORT=$(hamc_shell_quote "$HEALTH_PORT")"
    echo "DISABLE_HEALTHCHECK=$(hamc_shell_quote "${DISABLE_HEALTHCHECK:-false}")"
    echo "ENABLE_AUTOPAUSE=$(hamc_shell_quote "$EFFECTIVE_ENABLE_AUTOPAUSE")"
} > "$health_tmp"
chown root:root "$health_tmp"
chmod 0600 "$health_tmp"
mv -f "$health_tmp" "$HEALTH_ENV"
health_tmp=""

# ------------------------------------------------------------------------------
# Startup summary (no secrets)
# ------------------------------------------------------------------------------
bashio::log.info "HAMC Server Java configured:"
bashio::log.info "  TYPE=${SERVER_TYPE} VERSION=${VERSION:-LATEST} LEVEL=${LEVEL_VAL}"
bashio::log.info "  MEMORY=${MEMORY} (INIT=${INIT_MEMORY:-auto}, MAX=${MAX_MEMORY:-auto})"
bashio::log.info "  MODE=${MODE:-survival} DIFFICULTY=${DIFFICULTY:-normal} ONLINE_MODE=${ONLINE_MODE:-true}"
bashio::log.info "  PUID=${TARGET_UID} PGID=${TARGET_GID} UMASK=${EFFECTIVE_UMASK} TZ=${TZ:-UTC}"
bashio::log.info "  ENABLE_RCON=${ENABLE_RCON:-true} ENABLE_AUTOPAUSE=${EFFECTIVE_ENABLE_AUTOPAUSE} ENABLE_AUTOSTOP=${EFFECTIVE_ENABLE_AUTOSTOP}"
