#!/usr/bin/env bash
# ============================================================================
# Tests for PIER_SKIP_UPDATER / PIER_DISABLE_SELF_UPDATE (lib-updater.sh) and
# the PIER_DISABLE_SELF_UPDATE guard in pier-update.sh.
#
# No root, no systemd, no network: every path points into a temp dir and
# `systemctl` is a stub that records its calls. Safe to run anywhere:
#   bash scripts/test-updater-flags.sh
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PASS=0
FAIL=0
SANDBOXES=()
trap 'rm -rf "${SANDBOXES[@]}"' EXIT

ok()   { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad()  { FAIL=$((FAIL + 1)); echo "  FAIL $*"; }
check() { local desc="$1"; shift; if "$@"; then ok "$desc"; else bad "$desc"; fi; }

# Fresh sandbox per test case: fake systemd dir, updater bin, request file,
# .env and a systemctl stub whose "is-active pier-updater.service" answer is
# driven by $ROOT/service-active.
new_sandbox() {
    ROOT="$(mktemp -d)"
    SANDBOXES+=("$ROOT")
    mkdir -p "$ROOT/systemd" "$ROOT/sbin" "$ROOT/data" "$ROOT/bin" "$ROOT/state"
    cat >"$ROOT/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$STUB_LOG"
if [[ "$1" == "is-active" ]]; then
    [[ "${*: -1}" == "pier-updater.service" && -f "$STUB_ROOT/service-active" ]] && exit 0
    exit 3
fi
exit 0
EOF
    chmod +x "$ROOT/bin/systemctl"
    export STUB_LOG="$ROOT/systemctl.log" STUB_ROOT="$ROOT"
    : >"$STUB_LOG"
    export PIER_UPDATER_BIN="$ROOT/sbin/pier-update"
    export PIER_SYSTEMD_DIR="$ROOT/systemd"
    export PIER_UPDATE_REQUEST="$ROOT/data/update-request"
    export PIER_SYSTEMCTL="$ROOT/bin/systemctl"
    ENV_FILE="$ROOT/.env"
    unset PIER_SKIP_UPDATER PIER_DISABLE_SELF_UPDATE
    # shellcheck source=lib-updater.sh
    source "$SCRIPT_DIR/lib-updater.sh"
}

# Simulates a node where an earlier installer run armed the updater.
install_old_updater() {
    touch "$PIER_SYSTEMD_DIR/pier-updater.path" "$PIER_SYSTEMD_DIR/pier-updater.service" \
        "$PIER_UPDATER_BIN"
}

updater_files_absent() {
    [[ ! -e "$PIER_SYSTEMD_DIR/pier-updater.path" && ! -e "$PIER_SYSTEMD_DIR/pier-updater.service" \
        && ! -e "$PIER_UPDATER_BIN" ]]
}

# The same decision install.sh makes for the updater block and for .env.
# Returns "skip" or "install" on stdout.
run_installer_logic() {
    if pier_flag_enabled "${PIER_SKIP_UPDATER:-0}"; then
        remove_self_updater >/dev/null || return 1
        echo skip
    else
        echo install
    fi
    persist_disable_self_update "$ENV_FILE" >/dev/null
}

env_value() { pier_env_get "$ENV_FILE" PIER_DISABLE_SELF_UPDATE; }

echo "pier_flag_enabled"
new_sandbox
for v in 1 true TRUE yes on; do check "'$v' is enabled" pier_flag_enabled "$v"; done
for v in "" 0 false no off garbage; do check "'$v' is disabled" eval "! pier_flag_enabled '$v'"; done

echo "pier_env_set / pier_env_get"
new_sandbox
printf 'PIER_PORT=8443\nPIER_SECRET=s3cr3t' >"$ENV_FILE"   # no trailing newline
pier_env_set "$ENV_FILE" PIER_DISABLE_SELF_UPDATE 1
check "appends on a fresh line" grep -qx 'PIER_DISABLE_SELF_UPDATE=1' "$ENV_FILE"
check "keeps PIER_SECRET" grep -qx 'PIER_SECRET=s3cr3t' "$ENV_FILE"
pier_env_set "$ENV_FILE" PIER_DISABLE_SELF_UPDATE 0
check "updates in place" [ "$(grep -c '^PIER_DISABLE_SELF_UPDATE=' "$ENV_FILE")" = 1 ]
check "reads updated value" [ "$(env_value)" = 0 ]
chmod 600 "$ENV_FILE"
pier_env_set "$ENV_FILE" PIER_DISABLE_SELF_UPDATE 1
check "preserves file mode" [ "$(stat -c %a "$ENV_FILE")" = 600 ]

echo "matrix: both flags unset (default behaviour)"
new_sandbox
install_old_updater
echo 'PIER_SECRET=x' >"$ENV_FILE"
check "installs updater" [ "$(run_installer_logic)" = install ]
check "updater files untouched" [ -e "$PIER_UPDATER_BIN" ]
check ".env not modified" [ "$(cat "$ENV_FILE")" = 'PIER_SECRET=x' ]
check "no systemctl calls" [ ! -s "$STUB_LOG" ]

echo "matrix: PIER_SKIP_UPDATER=0 PIER_DISABLE_SELF_UPDATE=0"
new_sandbox
export PIER_SKIP_UPDATER=0 PIER_DISABLE_SELF_UPDATE=0
check "installs updater" [ "$(run_installer_logic)" = install ]
check "persists 0" [ "$(env_value)" = 0 ]

echo "matrix: PIER_SKIP_UPDATER=1 PIER_DISABLE_SELF_UPDATE=0"
new_sandbox
install_old_updater
export PIER_SKIP_UPDATER=1 PIER_DISABLE_SELF_UPDATE=0
check "skips updater" [ "$(run_installer_logic)" = skip ]
check "removes old units + script" updater_files_absent
check "runtime self-update stays allowed" [ "$(env_value)" = 0 ]

echo "matrix: PIER_SKIP_UPDATER=0 PIER_DISABLE_SELF_UPDATE=1"
new_sandbox
install_old_updater
export PIER_SKIP_UPDATER=0 PIER_DISABLE_SELF_UPDATE=1
check "installs updater" [ "$(run_installer_logic)" = install ]
check "updater kept" [ -e "$PIER_UPDATER_BIN" ]
check "persists 1" [ "$(env_value)" = 1 ]

echo "matrix: PIER_SKIP_UPDATER=1 PIER_DISABLE_SELF_UPDATE=1 (fully manual)"
new_sandbox
export PIER_SKIP_UPDATER=1 PIER_DISABLE_SELF_UPDATE=1
check "fresh install skips updater" [ "$(run_installer_logic)" = skip ]
check "nothing installed" updater_files_absent
check "persists 1" [ "$(env_value)" = 1 ]

echo "existing install with an armed updater and a pending request"
new_sandbox
install_old_updater
echo now >"$PIER_UPDATE_REQUEST"
export PIER_SKIP_UPDATER=1
remove_self_updater >/dev/null
check "pending request discarded" [ ! -e "$PIER_UPDATE_REQUEST" ]
check "units removed" updater_files_absent
check "path unit stopped" grep -qx 'stop pier-updater.path' "$STUB_LOG"
check "path unit disabled" grep -qx 'disable pier-updater.path' "$STUB_LOG"
check "daemon reloaded" grep -qx 'daemon-reload' "$STUB_LOG"
check "path stopped before service" \
    [ "$(grep -n 'stop pier-updater.path' "$STUB_LOG" | cut -d: -f1)" -lt \
      "$(grep -n 'stop pier-updater.service' "$STUB_LOG" | cut -d: -f1)" ]

echo "repeated installer runs are idempotent"
: >"$STUB_LOG"
check "second run succeeds" remove_self_updater >/dev/null
check "still nothing installed" updater_files_absent
check "no daemon-reload when nothing changed" eval "! grep -qx daemon-reload '$STUB_LOG'"
export PIER_DISABLE_SELF_UPDATE=1
persist_disable_self_update "$ENV_FILE" >/dev/null
persist_disable_self_update "$ENV_FILE" >/dev/null
check "single .env entry" [ "$(grep -c '^PIER_DISABLE_SELF_UPDATE=' "$ENV_FILE")" = 1 ]

echo "update in progress"
new_sandbox
install_old_updater
touch "$ROOT/service-active"
export PIER_SKIP_UPDATER=1
check "refuses while pier-updater.service is active" eval "! remove_self_updater >/dev/null 2>&1"
check "leaves the running updater alone" [ -e "$PIER_UPDATER_BIN" ]
check "never stops the running service" eval "! grep -q '^stop' '$STUB_LOG'"

echo "upgrade without the variable preserves the configured value"
new_sandbox
printf 'PIER_SECRET=x\nPIER_DISABLE_SELF_UPDATE=1\n' >"$ENV_FILE"
run_installer_logic >/dev/null
check "value kept" [ "$(env_value)" = 1 ]

echo "re-enabling"
new_sandbox
printf 'PIER_SECRET=x\nPIER_DISABLE_SELF_UPDATE=1\n' >"$ENV_FILE"
export PIER_DISABLE_SELF_UPDATE=0
check "installer without PIER_SKIP_UPDATER installs updater" [ "$(run_installer_logic)" = install ]
check "PIER_DISABLE_SELF_UPDATE=0 re-enables" [ "$(env_value)" = 0 ]
check "PIER_SECRET kept" grep -qx 'PIER_SECRET=x' "$ENV_FILE"

# ── pier-update.sh guard ─────────────────────────────────────────────────────
# Run with the updater's env overrides and a curl stub that fails loudly: if the
# guard didn't stop it, the script would reach the download step.
run_pier_update() {
    local d="$1"
    mkdir -p "$d/fakebin"
    printf '#!/bin/sh\necho CURL_CALLED >>"%s/curl.log"\nexit 1\n' "$d" >"$d/fakebin/curl"
    chmod +x "$d/fakebin/curl"
    PATH="$d/fakebin:$PATH" \
        PIER_UPDATE_REQUEST="$d/update-request" \
        PIER_UPDATER_STATE_DIR="$d/state" \
        PIER_ENV_FILE="$d/.env" \
        bash "$SCRIPT_DIR/pier-update.sh" >/dev/null 2>&1
}

echo "pier-update.sh honours PIER_DISABLE_SELF_UPDATE"
new_sandbox
echo now >"$ROOT/update-request"
printf 'PIER_SECRET=x\nPIER_DISABLE_SELF_UPDATE=1\n' >"$ROOT/.env"
run_pier_update "$ROOT"; rc=$?
check "exits cleanly" [ "$rc" = 0 ]
check "consumes the request" [ ! -e "$ROOT/update-request" ]
check "never downloads" [ ! -e "$ROOT/curl.log" ]
check "reports disabled status" grep -q '"state":"failed","message":"Self-updates are disabled' "$ROOT/state/status.json"

echo "pier-update.sh still updates when not disabled"
new_sandbox
echo now >"$ROOT/update-request"
printf 'PIER_SECRET=x\nPIER_DISABLE_SELF_UPDATE=0\n' >"$ROOT/.env"
run_pier_update "$ROOT"
check "reaches the download step" [ -e "$ROOT/curl.log" ]

echo
echo "passed: $PASS  failed: $FAIL"
[[ $FAIL -eq 0 ]]
