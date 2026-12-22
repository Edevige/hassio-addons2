#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
set -euo pipefail

# ==============================================================================
# OpenMausBot initialization:
# - Non-root user ID alignment
# - Root-owned /config, /config/import, and /run/openmausbot-env
# - maus-owned /config/home, /config/.openmausbot, and /run/openmausbot
# - Port validation
# - Symlink-safe settings imports (.env, config.json, license.key)
# - HA option -> OMB_* translation into /run/openmausbot-env/runtime.env (0600)
# - Optional engine CLI pre-installation
# - Optional doctor check/fix on start
# ==============================================================================

DATA_HOME="/config/home"
DATA_DIR="/config/.openmausbot"
TOOLS_NPM_DIR="${DATA_DIR}/tools/npm"
SOCK_DIR="/run/openmausbot"
ENV_DIR="/run/openmausbot-env"
RUNTIME_ENV="${ENV_DIR}/runtime.env"
CLI_ENV="${ENV_DIR}/cli.env"
IMPORT_DIR="/config/import"

# Lock down root-owned directories and generated system env files
mkdir -p /config "$IMPORT_DIR" "$ENV_DIR" "$SOCK_DIR" "$DATA_HOME" "$DATA_DIR" "$TOOLS_NPM_DIR"
chown root:root /config "$IMPORT_DIR" "$ENV_DIR"
chmod 0755 /config "$IMPORT_DIR" "$ENV_DIR"

for sys_env_file in /.env /etc/environment; do
    if [[ -f "$sys_env_file" && ! -L "$sys_env_file" ]]; then
        chown root:root "$sys_env_file"
        chmod 0600 "$sys_env_file"
    fi
done

# ------------------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------------------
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

opt_is_false() {
    local key="$1"
    bashio::config.false "$key" 2>/dev/null
}

is_secret_key() {
    local k="${1,,}"
    [[ "$k" =~ pass|token|secret|private|pwd|key|credential|smtp_url|license ]]
}

is_locked_var() {
    case "$1" in
        HOME|USER|OMB_DATA_DIR|OMB_STATIC_DIR|OMB_DUCKDB_DIR|OMB_TUNNEL_SOCKET|OMB_WEBHOOK_SOCKET|OMB_SERVER_IMAGE|AGENT_BROWSER_EXECUTABLE_PATH|NODE_ENV|PATH|IFS|ENV|BASH_ENV|CDPATH|GLOBIGNORE|PS4|SHELLOPTS|BASHOPTS|PROMPT_COMMAND|SUPERVISOR_TOKEN|HASSIO_TOKEN|LD_*|BASH_FUNC_*)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

validate_import_path() {
    local raw="$1"
    local label="$2"
    local resolved=""
    resolved="$(realpath -m -- "$raw")"
    case "$resolved" in
        /config|/config/*|/share|/share/*|/media|/media/*)
            printf '%s' "$resolved"
            return 0
            ;;
        *)
            bashio::exit.nok "${label}: path '${raw}' (resolved '${resolved}') must be inside /config, /share, or /media"
            ;;
    esac
}

shell_quote() {
    local s="$1"
    printf "'%s'" "${s//\'/\'\\\'\'}"
}

declare -A ENV_MAP=()
declare -a ENV_ORDER=()

set_env_kv() {
    local k="$1"
    local v="$2"
    if [[ ! "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        bashio::log.warning "Skipping invalid environment variable name: ${k}"
        return 0
    fi
    if is_locked_var "$k"; then
        bashio::log.warning "Skipping locked container variable: ${k}"
        return 0
    fi
    if [[ -z "${ENV_MAP[$k]+x}" ]]; then
        ENV_ORDER+=("$k")
    fi
    ENV_MAP["$k"]="$v"
}

validate_port() {
    local name="$1"
    local val="$2"
    if [[ ! "$val" =~ ^[0-9]+$ ]] || (( val < 1024 || val > 65535 )); then
        bashio::exit.nok "${name} must be an integer between 1024 and 65535 (got '${val}')"
    fi
    if (( val == 8080 || val == 8801 )); then
        bashio::exit.nok "${name} (${val}) must not collide with Nginx edge ports 8080 or 8801"
    fi
}

# ------------------------------------------------------------------------------
# User / Group alignment (never run OpenMausBot as UID/GID 0)
# ------------------------------------------------------------------------------
if opt_has_value "PUID"; then
    PUID_VAL="$(opt_get "PUID")"
    if [[ "$PUID_VAL" == "0" ]]; then
        bashio::log.warning "PUID=0 is ignored for safety; OpenMausBot always runs as non-root user 'maus'."
    elif [[ "$PUID_VAL" =~ ^[0-9]+$ ]]; then
        bashio::log.info "Setting 'maus' UID to ${PUID_VAL}"
        usermod -o -u "$PUID_VAL" maus
    else
        bashio::log.warning "Ignoring invalid PUID '${PUID_VAL}'"
    fi
fi

if opt_has_value "PGID"; then
    PGID_VAL="$(opt_get "PGID")"
    if [[ "$PGID_VAL" == "0" ]]; then
        bashio::log.warning "PGID=0 is ignored for safety; OpenMausBot always runs as non-root group 'maus'."
    elif [[ "$PGID_VAL" =~ ^[0-9]+$ ]]; then
        bashio::log.info "Setting 'maus' GID to ${PGID_VAL}"
        groupmod -o -g "$PGID_VAL" maus
    else
        bashio::log.warning "Ignoring invalid PGID '${PGID_VAL}'"
    fi
fi

# Ensure maus owns its private runtime, home, and data dirs BEFORE any gosu imports
chown maus:maus "$SOCK_DIR" "$DATA_HOME" "$DATA_DIR"
chmod 0700 "$SOCK_DIR" "$DATA_DIR"
chmod 0750 "$DATA_HOME"
chown -hR maus:maus "$DATA_DIR" "$DATA_HOME"

# ------------------------------------------------------------------------------
# Validate ports
# ------------------------------------------------------------------------------
omb_v_internal_port="8799"
if opt_has_value "internal_port"; then
    omb_v_internal_port="$(opt_get "internal_port")"
fi

omb_v_webhook_port="8800"
if opt_has_value "webhook_port"; then
    omb_v_webhook_port="$(opt_get "webhook_port")"
fi

validate_port "internal_port" "$omb_v_internal_port"
validate_port "webhook_port" "$omb_v_webhook_port"
if [[ "$omb_v_internal_port" == "$omb_v_webhook_port" ]]; then
    bashio::exit.nok "internal_port and webhook_port must not be equal (both are ${omb_v_internal_port})"
fi

# ------------------------------------------------------------------------------
# Import 1: .env file (loaded before HA options so explicit options win)
# ------------------------------------------------------------------------------
if opt_has_value "import_env_file"; then
    ENV_IMPORT_RAW="$(opt_get "import_env_file")"
    ENV_IMPORT_PATH="$(validate_import_path "$ENV_IMPORT_RAW" "import_env_file")"
    if [[ ! -f "$ENV_IMPORT_PATH" ]]; then
        bashio::exit.nok "import_env_file not found or not a regular file: ${ENV_IMPORT_PATH}"
    fi
    bashio::log.info "Importing environment variables from ${ENV_IMPORT_PATH}"
    imported_count=0
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
        line="${raw_line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        [[ -z "$line" || "$line" == \#* ]] && continue
        if [[ "$line" =~ ^export[[:space:]]+ ]]; then
            line="${line#export}"
            line="${line#"${line%%[![:space:]]*}"}"
        fi
        if [[ "$line" != *=* ]]; then
            bashio::log.warning "Skipping malformed line in ${ENV_IMPORT_PATH} (missing '=')"
            continue
        fi
        key="${line%%=*}"
        val="${line#*=}"
        key="${key%"${key##*[![:space:]]}"}"
        if [[ ${#val} -ge 2 ]]; then
            if [[ "${val:0:1}" == '"' && "${val: -1}" == '"' ]]; then
                val="${val:1:${#val}-2}"
            elif [[ "${val:0:1}" == "'" && "${val: -1}" == "'" ]]; then
                val="${val:1:${#val}-2}"
            fi
        fi
        if is_locked_var "$key"; then
            bashio::log.warning "Skipping locked variable '${key}' from ${ENV_IMPORT_PATH}"
            continue
        fi
        if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            bashio::log.warning "Skipping invalid variable name '${key}' from ${ENV_IMPORT_PATH}"
            continue
        fi
        set_env_kv "$key" "$val"
        imported_count=$((imported_count + 1))
        if is_secret_key "$key"; then
            bashio::log.info "  imported ${key}=******"
        else
            bashio::log.info "  imported ${key}"
        fi
    done < "$ENV_IMPORT_PATH"
    bashio::log.info "Imported ${imported_count} variable(s) from ${ENV_IMPORT_PATH}"
fi

# ------------------------------------------------------------------------------
# Import 2: config.json (merge / replace / if_missing; piped to gosu maus)
# ------------------------------------------------------------------------------
if opt_has_value "import_config_json"; then
    CFG_IMPORT_RAW="$(opt_get "import_config_json")"
    CFG_IMPORT_PATH="$(validate_import_path "$CFG_IMPORT_RAW" "import_config_json")"
    CFG_MODE="merge"
    if opt_has_value "import_config_mode"; then
        CFG_MODE="$(opt_get "import_config_mode")"
    fi
    if [[ ! -f "$CFG_IMPORT_PATH" ]]; then
        bashio::exit.nok "import_config_json not found or not a regular file: ${CFG_IMPORT_PATH}"
    fi
    if ! jq -e 'type == "object"' "$CFG_IMPORT_PATH" >/dev/null 2>&1; then
        bashio::exit.nok "import_config_json '${CFG_IMPORT_PATH}' must contain a valid JSON object"
    fi

    TARGET_CFG="${DATA_DIR}/config.json"
    CFG_MARKER="${DATA_DIR}/.imported-config.sha256"
    if [[ -L "$TARGET_CFG" || -L "$CFG_MARKER" ]]; then
        bashio::exit.nok "Refusing to write import_config_json: target or marker is a symlink."
    fi

    NEW_SHA="$(sha256sum "$CFG_IMPORT_PATH" | awk '{print $1}')"
    SKIP_CFG_IMPORT="$(gosu maus bash -euo pipefail -c '
        target="$1"
        marker="$2"
        mode="$3"
        new_sha="$4"
        if [[ -L "$target" || -L "$marker" ]]; then
            echo "symlink"
            exit 0
        fi
        old_sha=""
        if [[ -f "$marker" ]]; then
            old_sha="$(tr -d "[:space:]" < "$marker")"
        fi
        if [[ -f "$target" && "$new_sha" == "$old_sha" ]]; then
            echo "unchanged"
        elif [[ "$mode" == "if_missing" && -f "$target" ]]; then
            echo "exists"
        else
            echo "apply"
        fi
    ' -- "$TARGET_CFG" "$CFG_MARKER" "$CFG_MODE" "$NEW_SHA")"

    case "$SKIP_CFG_IMPORT" in
        symlink)
            bashio::exit.nok "Refusing to write import_config_json: target or marker is a symlink."
            ;;
        unchanged)
            bashio::log.info "import_config_json unchanged (SHA-256 matches last import); skipping so UI edits are preserved."
            ;;
        exists)
            bashio::log.info "import_config_mode=if_missing and ${TARGET_CFG} already exists; skipping."
            ;;
        apply)
            jq '.' "$CFG_IMPORT_PATH" | gosu maus bash -euo pipefail -c '
                umask 077
                data_dir="$1"
                target="$2"
                marker="$3"
                mode="$4"
                new_sha="$5"

                if [[ -L "$target" || -L "$marker" ]]; then
                    echo "Refusing to write config.json: target or marker is a symlink." >&2
                    exit 1
                fi

                tmp_cfg="$(mktemp "${data_dir}/config.json.tmp.XXXXXX")"
                tmp_marker="$(mktemp "${data_dir}/.imported-config.sha256.tmp.XXXXXX")"
                trap '\''rm -f "$tmp_cfg" "$tmp_marker"'\'' EXIT

                if [[ "$mode" == "merge" && -f "$target" ]]; then
                    if ! jq -e "type == \"object\"" "$target" >/dev/null 2>&1; then
                        echo "Existing ${target} is not a valid JSON object; refusing to merge." >&2
                        exit 1
                    fi
                    backup="${data_dir}/config.json.bak.$(date +%Y%m%d-%H%M%S)"
                    cp -p "$target" "$backup"
                    chmod 600 "$backup"
                    echo "Backed up existing config.json to ${backup}"
                    jq -s ".[0] * .[1]" "$target" - > "$tmp_cfg"
                    echo "Merged imported config into ${target}"
                else
                    if [[ -f "$target" ]]; then
                        backup="${data_dir}/config.json.bak.$(date +%Y%m%d-%H%M%S)"
                        cp -p "$target" "$backup"
                        chmod 600 "$backup"
                        echo "Backed up existing config.json to ${backup}"
                    fi
                    cat > "$tmp_cfg"
                    echo "Imported config -> ${target} (mode: ${mode})"
                fi

                chmod 600 "$tmp_cfg"
                mv "$tmp_cfg" "$target"
                printf "%s\n" "$new_sha" > "$tmp_marker"
                chmod 600 "$tmp_marker"
                mv "$tmp_marker" "$marker"
            ' -- "$DATA_DIR" "$TARGET_CFG" "$CFG_MARKER" "$CFG_MODE" "$NEW_SHA"
            ;;
        *)
            bashio::exit.nok "Unexpected state during import_config_json check: '${SKIP_CFG_IMPORT}'"
            ;;
    esac
fi

# ------------------------------------------------------------------------------
# Import 3: license.key (piped to gosu maus; refuses symlinks)
# ------------------------------------------------------------------------------
if opt_has_value "import_license_file"; then
    LIC_IMPORT_RAW="$(opt_get "import_license_file")"
    LIC_IMPORT_PATH="$(validate_import_path "$LIC_IMPORT_RAW" "import_license_file")"
    if [[ ! -f "$LIC_IMPORT_PATH" || ! -s "$LIC_IMPORT_PATH" ]]; then
        bashio::exit.nok "import_license_file is missing, not a regular file, or empty: ${LIC_IMPORT_PATH}"
    fi
    TARGET_LIC="${DATA_DIR}/license.key"
    if [[ -L "$TARGET_LIC" ]]; then
        bashio::exit.nok "Refusing to write import_license_file: ${TARGET_LIC} is a symlink."
    fi
    gosu maus bash -euo pipefail -c '
        umask 077
        data_dir="$1"
        target="$2"
        if [[ -L "$target" ]]; then
            echo "Refusing to write license.key: target is a symlink." >&2
            exit 1
        fi
        tmp_lic="$(mktemp "${data_dir}/license.key.tmp.XXXXXX")"
        trap '\''rm -f "$tmp_lic"'\'' EXIT
        cat > "$tmp_lic"
        if [[ -f "$target" ]] && cmp -s "$tmp_lic" "$target"; then
            echo "import_license_file unchanged; keeping existing ${target}"
            exit 0
        fi
        chmod 600 "$tmp_lic"
        mv "$tmp_lic" "$target"
        echo "Imported license file to ${target}"
    ' -- "$DATA_DIR" "$TARGET_LIC" < "$LIC_IMPORT_PATH"
fi

# ------------------------------------------------------------------------------
# Map HA Add-on options -> OMB_* environment variables
# ------------------------------------------------------------------------------
omb_v_server_name="homeassistant-openmausbot"
if opt_has_value "server_name"; then
    omb_v_server_name="$(opt_get "server_name")"
fi

omb_v_loopback_trust="owner"
if opt_has_value "loopback_trust"; then
    omb_v_loopback_trust="$(opt_get "loopback_trust")"
fi

omb_v_update_channel="stable"
if opt_has_value "update_channel"; then
    omb_v_update_channel="$(opt_get "update_channel")"
fi

# Core required settings (always exported)
set_env_kv "OMB_PORT" "$omb_v_internal_port"
set_env_kv "OMB_WEBHOOK_PORT" "$omb_v_webhook_port"
set_env_kv "OMB_SERVER_NAME" "$omb_v_server_name"
set_env_kv "OMB_LOOPBACK_TRUST" "$omb_v_loopback_trust"
set_env_kv "OMB_UPDATE_CHANNEL" "$omb_v_update_channel"

map_optional() {
    local opt_key="$1"
    local env_key="$2"
    if opt_has_value "$opt_key"; then
        set_env_kv "$env_key" "$(opt_get "$opt_key")"
    fi
}

PUBLIC_URL_VAL=""
if opt_has_value "public_url"; then
    PUBLIC_URL_VAL="$(opt_get "public_url")"
    PUBLIC_URL_VAL="${PUBLIC_URL_VAL%/}"
    set_env_kv "OMB_PUBLIC_URL" "$PUBLIC_URL_VAL"
fi

if opt_has_value "webhook_public_url"; then
    WH_URL="$(opt_get "webhook_public_url")"
    set_env_kv "OMB_WEBHOOK_PUBLIC_URL" "${WH_URL%/}"
elif [[ -n "$PUBLIC_URL_VAL" && -z "${ENV_MAP[OMB_WEBHOOK_PUBLIC_URL]+x}" && -z "${OMB_WEBHOOK_PUBLIC_URL:-}" ]]; then
    set_env_kv "OMB_WEBHOOK_PUBLIC_URL" "$PUBLIC_URL_VAL"
fi

map_optional "public_ipv4" "OMB_PUBLIC_IPV4"
map_optional "signin_emails" "OMB_SIGNIN_EMAILS"
map_optional "signin_member_emails" "OMB_SIGNIN_MEMBER_EMAILS"
map_optional "signin_smtp_url" "OMB_SIGNIN_SMTP_URL"
map_optional "signin_smtp_from" "OMB_SIGNIN_SMTP_FROM"
map_optional "slack_relay_token" "OMB_SLACK_RELAY_TOKEN"
map_optional "installation_credential" "OMB_INSTALLATION_CREDENTIAL"
map_optional "license_key" "OMB_LICENSE_KEY"

# Workspace provider API keys
map_optional "anthropic_api_key" "OMB_ANTHROPIC_API_KEY"
map_optional "anthropic_api_url" "OMB_ANTHROPIC_API_URL"
map_optional "openai_api_key" "OMB_OPENAI_API_KEY"
map_optional "openrouter_api_key" "OMB_OPENROUTER_API_KEY"
map_optional "gemini_api_key" "OMB_GEMINI_API_KEY"
map_optional "groq_api_key" "OMB_GROQ_API_KEY"
map_optional "deepseek_api_key" "OMB_DEEPSEEK_API_KEY"
map_optional "minimax_api_key" "OMB_MINIMAX_API_KEY"
map_optional "meta_api_key" "OMB_META_API_KEY"

# Limits, usage caps & concurrency
map_optional "max_workspace_bots" "OMB_MAX_WORKSPACE_BOTS"
map_optional "attachments_max_bytes" "OMB_ATTACHMENTS_MAX_BYTES"
map_optional "bot_memory_max_mb" "OMB_BOT_MEMORY_MAX_MB"
map_optional "turns_max_running" "OMB_TURNS_MAX_RUNNING"
map_optional "browser_max_running" "OMB_BROWSER_MAX_RUNNING"
map_optional "session_idle_ms" "OMB_SESSION_IDLE_MS"
map_optional "decision_retention_days" "OMB_DECISION_RETENTION_DAYS"
map_optional "usage_cap_daily_usd" "OMB_USAGE_CAP_DAILY_USD"
map_optional "usage_cap_monthly_usd" "OMB_USAGE_CAP_MONTHLY_USD"
map_optional "usage_cap_daily_tokens" "OMB_USAGE_CAP_DAILY_TOKENS"
map_optional "usage_cap_monthly_tokens" "OMB_USAGE_CAP_MONTHLY_TOKENS"

# Loop guard, timeouts & unattended routine guardrails
map_optional "loop_guard_stop_at" "OMB_LOOP_GUARD_STOP_AT"
map_optional "loop_guard_unattended_stop_at" "OMB_LOOP_GUARD_UNATTENDED_STOP_AT"
map_optional "turn_stall_ms" "OMB_TURN_STALL_MS"
map_optional "tool_stall_ms" "OMB_TOOL_STALL_MS"
map_optional "routine_run_limit_hours" "OMB_ROUTINE_RUN_LIMIT_HOURS"
map_optional "routine_goal_run_limit_hours" "OMB_ROUTINE_GOAL_RUN_LIMIT_HOURS"
map_optional "routine_failures_before_spacing" "OMB_ROUTINE_FAILURES_BEFORE_SPACING"
map_optional "routine_failure_spacing_ms" "OMB_ROUTINE_FAILURE_SPACING_MS"
map_optional "routine_failure_spacing_max_ms" "OMB_ROUTINE_FAILURE_SPACING_MAX_MS"
map_optional "startup_routine_gap_ms" "OMB_STARTUP_ROUTINE_GAP_MS"
map_optional "unattended_turn_max_ms" "OMB_UNATTENDED_TURN_MAX_MS"
map_optional "unattended_turn_max_requests" "OMB_UNATTENDED_TURN_MAX_REQUESTS"
map_optional "unattended_turn_max_denials" "OMB_UNATTENDED_TURN_MAX_DENIALS"
map_optional "handoff_max_failures" "OMB_HANDOFF_MAX_FAILURES"
map_optional "handoff_max_turns" "OMB_HANDOFF_MAX_TURNS"
map_optional "chief_incident_turns_per_hour" "OMB_CHIEF_INCIDENT_TURNS_PER_HOUR"

# Timezone
map_optional "TZ" "TZ"

# Boolean mappings -> exact "1" / "0" strings expected by OpenMausBot
if opt_bool "lan_access"; then set_env_kv "OMB_LAN" "1"; fi
if opt_bool "safety_floor"; then set_env_kv "OMB_SAFETY_FLOOR" "1"; fi
if opt_bool "loop_guard"; then set_env_kv "OMB_LOOP_GUARD" "1"; fi
if opt_bool "phone_relay"; then set_env_kv "OMB_PHONE_RELAY" "1"; fi
if opt_bool "off_the_grid"; then set_env_kv "OMB_OFF_THE_GRID" "1"; fi
if opt_bool "disable_announcements"; then set_env_kv "OMB_DISABLE_ANNOUNCEMENTS" "1"; fi
if opt_bool "disable_model_manifest_fetch"; then set_env_kv "OMB_DISABLE_MODEL_MANIFEST_FETCH" "1"; fi

if opt_is_false "quota_switch"; then set_env_kv "OMB_QUOTA_SWITCH" "0"; fi
if opt_is_false "ai_checks"; then set_env_kv "OMB_AI_CHECKS" "0"; fi
if opt_is_false "telemetry"; then set_env_kv "OMB_TELEMETRY" "0"; fi
if opt_is_false "daily_checkin"; then set_env_kv "OMB_DAILY_CHECKIN" "0"; fi

# Enum / tristate mappings (default leaves env unset so overrides remain possible)
if opt_has_value "bot_box"; then
    val="$(opt_get "bot_box")"
    if [[ "$val" != "default" ]]; then
        set_env_kv "OMB_BOT_BOX" "$val"
    fi
fi

if opt_has_value "usage_cap_stops"; then
    val="$(opt_get "usage_cap_stops")"
    if [[ "$val" != "default" ]]; then
        set_env_kv "OMB_USAGE_CAP_STOPS" "$val"
    fi
fi

map_tristate() {
    local opt_key="$1"
    local env_key="$2"
    if opt_has_value "$opt_key"; then
        local val
        val="$(opt_get "$opt_key")"
        case "$val" in
            on) set_env_kv "$env_key" "1" ;;
            off) set_env_kv "$env_key" "0" ;;
        esac
    fi
}

map_tristate "agents_tool_bridge" "OMB_AGENTS_TOOL_BRIDGE"
map_tristate "acp_plan_lines" "OMB_ACP_PLAN_LINES"
map_tristate "phone_push" "OMB_PHONE_PUSH"

# ------------------------------------------------------------------------------
# Write root-owned /run/openmausbot-env/runtime.env (0600) and cli.env (0644)
# ------------------------------------------------------------------------------
umask 077
TMP_ENV="$(mktemp "${ENV_DIR}/runtime.env.tmp.XXXXXX")"
{
    echo "# Generated by 20-openmausbot_init.sh"
    for k in "${ENV_ORDER[@]}"; do
        printf 'export %s=%s\n' "$k" "$(shell_quote "${ENV_MAP[$k]}")"
    done
} > "$TMP_ENV"
chown root:root "$TMP_ENV"
chmod 0600 "$TMP_ENV"
mv "$TMP_ENV" "$RUNTIME_ENV"

umask 022
TMP_CLI="$(mktemp "${ENV_DIR}/cli.env.tmp.XXXXXX")"
{
    echo "# Generated by 20-openmausbot_init.sh (non-secret)"
    printf 'export HOME=%s\n' "$(shell_quote "$DATA_HOME")"
    printf 'export OMB_DATA_DIR=%s\n' "$(shell_quote "$DATA_DIR")"
    printf 'export OMB_PORT=%s\n' "$(shell_quote "$omb_v_internal_port")"
    printf 'export OMB_WEBHOOK_PORT=%s\n' "$(shell_quote "$omb_v_webhook_port")"
    printf 'export OMB_SERVER_NAME=%s\n' "$(shell_quote "$omb_v_server_name")"
    if [[ -n "$PUBLIC_URL_VAL" ]]; then
        printf 'export OMB_PUBLIC_URL=%s\n' "$(shell_quote "$PUBLIC_URL_VAL")"
    elif [[ -n "${ENV_MAP[OMB_PUBLIC_URL]+x}" ]]; then
        printf 'export OMB_PUBLIC_URL=%s\n' "$(shell_quote "${ENV_MAP[OMB_PUBLIC_URL]}")"
    fi
} > "$TMP_CLI"
chown root:root "$TMP_CLI"
chmod 0644 "$TMP_CLI"
mv "$TMP_CLI" "$CLI_ENV"

# ------------------------------------------------------------------------------
# Optional engine CLI pre-installation into persistent /config/.openmausbot/tools/npm
# ------------------------------------------------------------------------------
if opt_has_value "engines"; then
    ENGINES_RAW="$(opt_get "engines")"
    ENGINES_LIST="${ENGINES_RAW//,/ }"
    for pkg in $ENGINES_LIST; do
        if [[ ! "$pkg" =~ ^(@[a-zA-Z0-9._-]+/)?[a-zA-Z0-9._-]+(@[a-zA-Z0-9._-]+)?$ ]]; then
            bashio::log.warning "Skipping invalid npm package spec in engines: '${pkg}'"
            continue
        fi
        if [[ "$pkg" == @* ]]; then
            rest="${pkg#@}"
            if [[ "$rest" == *@* ]]; then
                pkg_name="@${rest%@*}"
            else
                pkg_name="$pkg"
            fi
        else
            pkg_name="${pkg%%@*}"
        fi
        if [[ -d "${TOOLS_NPM_DIR}/lib/node_modules/${pkg_name}" ]]; then
            bashio::log.info "Engine CLI '${pkg_name}' already installed in ${TOOLS_NPM_DIR}; skipping."
            continue
        fi
        bashio::log.info "Installing engine CLI '${pkg}' into ${TOOLS_NPM_DIR}..."
        if gosu maus env HOME="$DATA_HOME" npm install -g --prefix "$TOOLS_NPM_DIR" --no-audit --no-fund "$pkg"; then
            bashio::log.info "Installed engine CLI '${pkg}'."
        else
            bashio::log.warning "Failed to install engine CLI '${pkg}'; continuing startup."
        fi
    done
    chown -hR maus:maus "$DATA_DIR" "$DATA_HOME"
fi

# ------------------------------------------------------------------------------
# Optional doctor check/fix before server launch
# ------------------------------------------------------------------------------
if opt_has_value "run_doctor_on_start"; then
    DOCTOR_MODE="$(opt_get "run_doctor_on_start")"
    case "$DOCTOR_MODE" in
        check)
            bashio::log.info "Running openmausbot doctor --data..."
            gosu maus openmausbot doctor --data || bashio::log.warning "openmausbot doctor --data reported issues (exit $?)."
            ;;
        fix)
            bashio::log.info "Running openmausbot doctor --data --fix..."
            gosu maus openmausbot doctor --data --fix || bashio::log.warning "openmausbot doctor --data --fix left issues (exit $?)."
            ;;
        off|"")
            ;;
        *)
            bashio::log.warning "Unknown run_doctor_on_start value '${DOCTOR_MODE}'; skipping."
            ;;
    esac
fi

bashio::log.info "OpenMausBot initialized (internal_port=${omb_v_internal_port}, webhook_port=${omb_v_webhook_port}, loopback_trust=${omb_v_loopback_trust})."
