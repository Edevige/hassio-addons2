# Shared helper functions for HAMC Server Java init and service scripts
# shellcheck shell=bash

hamc_is_true() {
    case "${1,,}" in
        true|yes|on|1) return 0 ;;
        *) return 1 ;;
    esac
}

hamc_shell_quote() {
    local s="$1"
    printf "'%s'" "${s//\'/\'\\\'\'}"
}

hamc_eula_file_accepted() {
    [[ -f /data/eula.txt && ! -L /data/eula.txt ]] && \
        head -n 50 /data/eula.txt | grep -iqE '^[[:space:]]*eula[[:space:]]*=[[:space:]]*true[[:space:]]*$'
}
