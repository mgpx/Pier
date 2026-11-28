#!/usr/bin/env bash
# ============================================================================
# Pier PaaS — Self-updater / manual-management helpers
# Sourced by install.sh. Idempotent and safe to call repeatedly.
#
#   pier_flag_enabled VALUE
#     True for 1/true/yes/on (case-insensitive). Unset, empty, 0 or anything
#     else is false — the same rule pier-core uses for PIER_DISABLE_SELF_UPDATE.
#
#   pier_env_get FILE KEY
#     Prints the last value of KEY in an env file (nothing if absent).
#
#   pier_env_set FILE KEY VALUE
#     Upserts KEY=VALUE: rewrites existing KEY= lines in place, appends the key
#     otherwise. Every other line (PIER_SECRET included) is left untouched.
#
#   persist_disable_self_update FILE
#     If PIER_DISABLE_SELF_UPDATE is set in the environment (even to 0), writes
#     it to FILE as 1 or 0. Unset leaves FILE untouched, so an upgrade keeps the
#     administrator's earlier choice.
#
#   remove_self_updater
#     Used by PIER_SKIP_UPDATER=1. Stops and disables pier-updater.path, drops a
#     pending update request and removes the updater's units and script, so no
#     activation mechanism is left behind. Keeps /var/lib/pier-updater (logs).
#     Refuses while an update is running rather than killing it half-way.
#
# Paths and the systemctl command can be overridden before sourcing (tests).
# ============================================================================

: "${PIER_UPDATER_BIN:=/usr/local/sbin/pier-update}"
: "${PIER_SYSTEMD_DIR:=/etc/systemd/system}"
: "${PIER_UPDATE_REQUEST:=/opt/pier/data/update-request}"
: "${PIER_SYSTEMCTL:=systemctl}"

declare -F info >/dev/null || info() { echo "[INFO]  $*"; }
declare -F warn >/dev/null || warn() { echo "[WARN]  $*"; }

pier_flag_enabled() {
    case "${1,,}" in
        1 | true | yes | on) return 0 ;;
        *) return 1 ;;
    esac
}

pier_env_get() {
    local file="$1" key="$2"
    [[ -f "$file" ]] || return 0
    sed -n "s/^${key}=//p" "$file" | tail -n1 | tr -d "\"'" | tr -d '[:space:]'
}

pier_env_set() {
    local file="$1" key="$2" value="$3" tmp
    if [[ -f "$file" ]] && grep -q "^${key}=" "$file"; then
        tmp="$(mktemp "${file}.XXXXXX")"
        # Keep the file's mode/owner: write in place via the temp copy.
        sed "s|^${key}=.*|${key}=${value}|" "$file" >"$tmp"
        cat "$tmp" >"$file"
        rm -f "$tmp"
    else
        # Make sure we start on a fresh line.
        if [[ -s "$file" && -n "$(tail -c1 "$file")" ]]; then
            echo >>"$file"
        fi
        echo "${key}=${value}" >>"$file"
    fi
}

persist_disable_self_update() {
    local file="$1"
    [[ -n "${PIER_DISABLE_SELF_UPDATE+x}" ]] || return 0
    if pier_flag_enabled "$PIER_DISABLE_SELF_UPDATE"; then
        pier_env_set "$file" PIER_DISABLE_SELF_UPDATE 1
        info "Self-updates disabled (PIER_DISABLE_SELF_UPDATE=1 in ${file}); upgrade by re-running the installer"
    else
        pier_env_set "$file" PIER_DISABLE_SELF_UPDATE 0
        info "Self-updates enabled (PIER_DISABLE_SELF_UPDATE=0 in ${file})"
    fi
}

remove_self_updater() {
    if "$PIER_SYSTEMCTL" is-active --quiet pier-updater.service 2>/dev/null; then
        warn "A self-update is running right now (pier-updater.service is active)."
        warn "Wait for it to finish, then re-run the installer with PIER_SKIP_UPDATER=1."
        return 1
    fi

    # Path unit first, so nothing can re-trigger the service in between.
    "$PIER_SYSTEMCTL" stop pier-updater.path >/dev/null 2>&1 || true
    "$PIER_SYSTEMCTL" disable pier-updater.path >/dev/null 2>&1 || true
    "$PIER_SYSTEMCTL" stop pier-updater.service >/dev/null 2>&1 || true

    if [[ -e "$PIER_UPDATE_REQUEST" ]]; then
        rm -f "$PIER_UPDATE_REQUEST"
        info "Discarded a pending in-panel update request"
    fi

    local removed=false f
    for f in "${PIER_SYSTEMD_DIR}/pier-updater.path" \
        "${PIER_SYSTEMD_DIR}/pier-updater.service" \
        "$PIER_UPDATER_BIN"; do
        if [[ -e "$f" ]]; then
            rm -f "$f"
            removed=true
        fi
    done
    if [[ "$removed" == true ]]; then
        "$PIER_SYSTEMCTL" daemon-reload >/dev/null 2>&1 || true
        info "Removed the previously installed self-updater (pier-updater.path/.service)"
    fi
    info "Self-updater skipped (PIER_SKIP_UPDATER=1). Re-run the installer without it to restore in-panel updates."
    return 0
}
