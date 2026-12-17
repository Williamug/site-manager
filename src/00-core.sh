# ---------------------------------------------------------------------------
# core: constants, output, prompts, command running, key=value files
# ---------------------------------------------------------------------------
set -uo pipefail
# No `set -e`: every step checks its own result, so one failure never ends the
# program silently. Must stay bash 3.2 compatible (`remote` also runs on macOS).

VERSION="4.0.0"
REPO="Williamug/site-manager"
MARKER="# Managed by site-manager"

# Overridable so the test suite can run against a scratch directory.
WEB_ROOT="${SM_WEB_ROOT:-/var/www}"
NGINX_DIR="${SM_NGINX_DIR:-/etc/nginx}"
CONFIG_DIR="${SM_CONFIG_DIR:-/etc/site-manager}"
STATE_DIR="${SM_STATE_DIR:-/var/lib/site-manager}"
BACKUP_DIR="${SM_BACKUP_DIR:-/var/backups/sites}"
LOG_DIR="${SM_LOG_DIR:-/var/log/site-manager}"
SSL_DIR="${SM_SSL_DIR:-/etc/ssl/site-manager}"
LE_DIR="${SM_LE_DIR:-/etc/letsencrypt/live}"
HOSTS_FILE="${SM_HOSTS_FILE:-/etc/hosts}"
BIN_PATH="/usr/local/bin/site-manager"
ACME_DIR="$STATE_DIR/acme"
CONFIG_FILE="$CONFIG_DIR/config"
SITES_DIR="$CONFIG_DIR/sites"
LOG_FILE=/dev/null

YES=false      # --yes: accept defaults, never prompt
DRY=false      # --dry-run: print changes instead of making them

# Debian keeps nginx and database servers in sbin, outside a normal user's PATH.
PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
export PATH

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    RED=$'\033[31m' GREEN=$'\033[32m' YELLOW=$'\033[33m' BLUE=$'\033[36m'
    BOLD=$'\033[1m' DIM=$'\033[2m' NC=$'\033[0m'
else
    RED='' GREEN='' YELLOW='' BLUE='' BOLD='' DIM='' NC=''
fi

title() { printf '\n%s%s%s\n' "$BOLD$BLUE" "$*" "$NC"; }
say()   { printf '  %s\n' "$*"; }
ok()    { printf '  %s✓%s %s\n' "$GREEN" "$NC" "$*"; }
warn()  { printf '  %s!%s %s\n' "$YELLOW" "$NC" "$*" >&2; }
err()   { printf '  %s✗%s %s\n' "$RED" "$NC" "$*" >&2; }
hint()  { printf '    %s%s%s\n' "$DIM" "$*" "$NC"; }
die()   { err "$*"; exit 1; }
have()  { command -v "$1" >/dev/null 2>&1; }

# ----- prompts --------------------------------------------------------------
interactive() { [ "$YES" = false ] && [ -t 0 ]; }

# ask "Question" "default" -> REPLY
ask() {
    REPLY="${2:-}"
    interactive || return 0
    local input
    printf '  %s?%s %s%s ' "$BLUE" "$NC" "$1" "${2:+ [$2]}:"
    IFS= read -r input || { echo; die "Input ended"; }
    REPLY="${input:-${2:-}}"
}

ask_secret() {
    REPLY=""
    interactive || return 0
    printf '  %s?%s %s: ' "$BLUE" "$NC" "$1"
    IFS= read -rs REPLY || { echo; die "Input ended"; }
    echo
}

# confirm "Question" y|n  (non-interactive runs take the default)
confirm() {
    local default="${2:-n}" label="y/N" input
    [ "$default" = y ] && label="Y/n"
    if interactive; then
        printf '  %s?%s %s [%s] ' "$BLUE" "$NC" "$1" "$label"
        IFS= read -r input || { echo; die "Input ended"; }
    else
        input=""
    fi
    case "${input:-$default}" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# For irreversible actions: the name must be typed, or --yes given explicitly.
confirm_typed() {
    [ "$YES" = true ] && return 0
    [ -t 0 ] || { err "$1: add --yes to confirm without a terminal"; return 1; }
    local input
    warn "$1"
    printf '  %s?%s Type %s%s%s to confirm: ' "$BLUE" "$NC" "$BOLD" "$2" "$NC"
    IFS= read -r input || return 1
    [ "$input" = "$2" ]
}

# choose "Question" default_number "value|label"... -> REPLY is the value
choose() {
    local question=$1 default=$2 i=0 input item
    shift 2
    if ! interactive; then
        item="${!default}"; REPLY="${item%%|*}"; return 0
    fi
    printf '\n  %s%s%s\n' "$BOLD" "$question" "$NC"
    for item in "$@"; do i=$((i + 1)); printf '    %2d) %s\n' "$i" "${item#*|}"; done
    while true; do
        printf '  %s?%s Choice [%s]: ' "$BLUE" "$NC" "$default"
        IFS= read -r input || { echo; die "Input ended"; }
        input="${input:-$default}"
        if [[ "$input" =~ ^[0-9]{1,3}$ ]] && [ "$input" -ge 1 ] && [ "$input" -le $# ]; then
            item="${!input}"; REPLY="${item%%|*}"; return 0
        fi
        warn "Enter a number from 1 to $#"
    done
}

# ----- running commands -----------------------------------------------------
# Every change to the system goes through run, write_file or task.
run() {
    if [ "$DRY" = true ]; then
        printf '  %s+' "$DIM"; printf ' %q' "$@"; printf '%s\n' "$NC"
        return 0
    fi
    "$@"
}

# write_file path [mode] < content   (atomic; keeps the old file on failure)
write_file() {
    local path=$1 mode=${2:-644} tmp
    if [ "$DRY" = true ]; then
        printf '  %s+ write %s%s\n' "$DIM" "$path" "$NC"
        sed 's/^/    | /'
        return 0
    fi
    mkdir -p "$(dirname "$path")" || return 1
    tmp=$(mktemp "$path.XXXXXX") || return 1
    if cat > "$tmp" && chmod "$mode" "$tmp" && mv -f "$tmp" "$path"; then return 0; fi
    rm -f "$tmp"
    return 1
}

start_log() {
    [ "$DRY" = true ] && return 0
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    LOG_FILE="$LOG_DIR/site-manager.log"
    if ! { : >> "$LOG_FILE"; } 2>/dev/null; then LOG_FILE=/dev/null; return 0; fi
    chmod 600 "$LOG_FILE"
    printf '\n===== %s  site-manager %s  %s\n' "$(date '+%F %T')" "$VERSION" "${1:-}" >> "$LOG_FILE"
}

# task "Message" command...   Output goes to the log; on failure its end is shown.
task() {
    local msg=$1 pid rc before=0 frames='|/-\' i=0
    shift
    if [ "$DRY" = true ]; then say "$msg"; "$@"; return; fi
    [ -f "$LOG_FILE" ] && before=$(wc -l < "$LOG_FILE")
    printf -- '--- %s\n' "$msg" >> "$LOG_FILE"
    if [ -t 1 ]; then
        ( "$@" ) >> "$LOG_FILE" 2>&1 < /dev/null &
        pid=$!
        trap 'kill "$pid" 2>/dev/null; printf "\n"; exit 130' INT
        while kill -0 "$pid" 2>/dev/null; do
            printf '\r  %s %s' "${frames:i++%4:1}" "$msg"
            sleep 0.2
        done
        wait "$pid"; rc=$?
        trap - INT
        printf '\r\033[K'
    else
        ( "$@" ) >> "$LOG_FILE" 2>&1 < /dev/null
        rc=$?
    fi
    if [ "$rc" -eq 0 ]; then ok "$msg"; return 0; fi
    err "$msg (failed)"
    if [ -f "$LOG_FILE" ]; then
        tail -n "+$((before + 2))" "$LOG_FILE" | tail -n 12 | sed "s/^/    ${DIM}| /;s/\$/${NC}/" >&2
        hint "Full log: $LOG_FILE" >&2
    fi
    return "$rc"
}

# ----- key=value files ------------------------------------------------------
kv_get() {
    [ -f "$1" ] || return 0
    awk -v k="$2=" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' "$1"
}

kv_set() {
    local file=$1 key=$2 value=$3
    { [ -f "$file" ] && awk -v k="$key=" 'index($0, k) != 1' "$file"; printf '%s=%s\n' "$key" "$value"; } |
        write_file "$file" 644
}

conf()     { kv_get "$CONFIG_FILE" "$1"; }
conf_set() { kv_set "$CONFIG_FILE" "$1" "$2"; }

version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n 1)" = "$2" ]; }
