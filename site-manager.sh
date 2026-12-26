#!/bin/bash
# site-manager: https://github.com/Williamug/site-manager (MIT)
# Built from src/ by build.sh. Change the files in src/, not this one.

# ---------------------------------------------------------------------------
# core: constants, output, prompts, command running, key=value files
# ---------------------------------------------------------------------------
set -uo pipefail
# No `set -e`: every step checks its own result, so one failure never ends the
# program silently. Must stay bash 3.2 compatible (`remote` also runs on macOS).

VERSION="4.1.0"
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

# ---------------------------------------------------------------------------
# system: environment, users, services, packages, memory, firewall
# ---------------------------------------------------------------------------
os_release() { ( . /etc/os-release 2>/dev/null; eval "printf '%s' \"\${$1:-}\"" ); }

# Derivatives such as Mint report their own codename; repositories need the base one.
os_codename() {
    local name
    for name in UBUNTU_CODENAME DEBIAN_CODENAME VERSION_CODENAME; do
        name=$(os_release "$name")
        [ -n "$name" ] && { echo "$name"; return; }
    done
}

is_wsl() { grep -qi microsoft /proc/version 2>/dev/null; }
has_systemd() { [ -d /run/systemd/system ]; }

guess_env() {
    if is_wsl; then echo local
    elif systemd_graphical; then echo local
    else echo server; fi
}
systemd_graphical() { [ "$(systemctl get-default 2>/dev/null)" = graphical.target ]; }

# "server" (VPS, cloud) or "local" (your own machine)
env_mode() { local e; e=$(conf environment); echo "${e:-$(guess_env)}"; }
is_server() { [ "$(env_mode)" = server ]; }

# The normal user who owns site files and runs composer, npm and git. A site
# keeps the owner of its folder (S_OWNER), so it does not matter who runs sudo.
S_OWNER=''
owner_user() {
    local u
    if [ -n "$S_OWNER" ]; then echo "$S_OWNER"; return; fi
    u=$(conf site_user)
    if [ -n "$u" ] && id "$u" >/dev/null 2>&1; then echo "$u"; return; fi
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then echo "$SUDO_USER"; return; fi
    id -un
}
# The owner of a folder, if that is a person's account and not root or a service.
folder_owner() {
    local u id
    [ -d "$1" ] || return 0
    # shellcheck disable=SC2012  # only the owner is read
    u=$(ls -ldL "$1" | awk '{print $3}')
    [[ "$u" =~ ^[0-9]+$ ]] && return 0
    id=$(id -u "$u" 2>/dev/null) || return 0
    if [ "$id" -ge 1000 ] && [ "$id" -lt 65534 ]; then echo "$u"; fi
}
user_home() { getent passwd "$1" 2>/dev/null | cut -d: -f6; }

# as_user DIR command...   Works without sudo being installed.
as_user() {
    local dir=$1 user home
    shift
    user=$(owner_user); home=$(user_home "$user")
    run runuser -u "$user" -- env HOME="${home:-/}" USER="$user" LOGNAME="$user" PATH="$PATH" \
        COMPOSER_ALLOW_SUPERUSER=1 COMPOSER_NO_INTERACTION=1 GIT_TERMINAL_PROMPT=0 \
        GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new" \
        bash -c 'cd "$1" && shift && exec "$@"' _ "$dir" "$@"
}

# ----- services -------------------------------------------------------------
svc() {
    local action=$1 name=$2
    if has_systemd; then
        case "$action" in
            start)  run systemctl enable --now "$name" ;;
            reload) run systemctl reload-or-restart "$name" ;;
            *)      run systemctl "$action" "$name" ;;
        esac
    else
        if [ "$action" = reload ] && ! service "$name" status >/dev/null 2>&1; then action=start; fi
        run service "$name" "$action"
    fi
}
svc_active() {
    if has_systemd; then systemctl is-active --quiet "$1"; else service "$1" status >/dev/null 2>&1; fi
}

# ----- packages -------------------------------------------------------------
# New cloud servers run their own updates at first boot, so wait for the lock.
apt_get() {
    run env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a LC_ALL=C apt-get \
        -o DPkg::Lock::Timeout=600 -o Dpkg::Options::=--force-confdef \
        -o Dpkg::Options::=--force-confold "$@"
}
# Download first. Mirrors briefly lose packages while they update (404), which
# a fresh package list fixes; install errors are not repeated.
apt_install() {
    local try
    if [ "$DRY" = false ]; then
        for try in 1 2 3; do
            apt_get install -y --no-install-recommends --download-only "$@" && break
            [ "$try" -lt 3 ] || return 1
            echo "Download failed; refreshing package lists and trying again"
            sleep $((try * 15))
            apt_update
        done
    fi
    apt_get install -y --no-install-recommends "$@"
}
apt_update() {
    local try
    for try in 1 2 3; do
        apt_get update && return 0
        [ "$try" -lt 3 ] && sleep 10
    done
    return 1
}
apt_has() {
    local out
    out=$(LC_ALL=C apt-cache policy "$1" 2>/dev/null)
    [[ "$out" == *"Candidate: "* && "$out" != *"Candidate: (none)"* ]]
}
need_tool() { # need_tool command [package]
    have "$1" || task "Install ${2:-$1}" apt_install "${2:-$1}"
}
finish_interrupted_installs() {
    run dpkg --configure -a --force-confdef --force-confold && apt_get install -f -y
}

# ----- memory ---------------------------------------------------------------
mem_mb()  { awk '/^MemTotal/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0; }
swap_mb() { awk '/^SwapTotal/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0; }
needs_swap() { [ "$(mem_mb)" -lt 1900 ] && [ "$(swap_mb)" -lt 900 ] && [ ! -e /swapfile ]; }

create_swap() {
    if run dd if=/dev/zero of=/swapfile bs=1M count=1024 && run chmod 600 /swapfile &&
        run mkswap /swapfile && run swapon /swapfile; then
        [ "$DRY" = true ] || grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
        return 0
    fi
    run rm -f /swapfile   # some container-based VPS plans do not allow swap
    return 1
}

# ----- firewall -------------------------------------------------------------
# Ports sshd really uses, so enabling the firewall cannot cut off this login.
ssh_ports() {
    {
        sshd -T 2>/dev/null | awk '$1 == "port" {print $2}'
        ss -ltnpH 2>/dev/null | awk '/"sshd"/ && $4 !~ /^(127\.|\[::1\])/ {n = split($4, a, ":"); print a[n]}'
        [ -n "${SSH_CONNECTION:-}" ] && echo "${SSH_CONNECTION##* }"
    } | grep -E '^[0-9]+$' | sort -un
}

setup_firewall() {
    local port ports
    apt_install ufw || return 1
    ports=$(ssh_ports)
    if [ -z "$ports" ] && is_server; then ports=22; fi
    for port in $ports; do run ufw allow "$port/tcp" || return 1; done
    run ufw allow 80/tcp && run ufw allow 443/tcp && run ufw --force enable
}

# ---------------------------------------------------------------------------
# stack: nginx, PHP, database, Node.js, Composer, and the setup command
# ---------------------------------------------------------------------------
PHP_VERSIONS="8.4 8.5 8.6 8.3 8.2 8.1"   # first available one is the default

install_nginx() {
    have nginx || apt_install nginx
    local rc=$?
    # The stock site listens on IPv6, which fails where IPv6 is switched off.
    if [ ! -e /proc/net/if_inet6 ] && [ -f "$NGINX_DIR/sites-available/default" ]; then
        run sed -i 's/^\([[:space:]]*\)listen \[::\]/\1# listen [::]/' "$NGINX_DIR/sites-available/default"
        run dpkg --configure -a; rc=$?
    fi
    [ "$rc" -eq 0 ] || return "$rc"
    if [ "$DRY" = false ] && ! grep -q sites-enabled "$NGINX_DIR/nginx.conf"; then
        echo "include $NGINX_DIR/sites-enabled/*;" | write_file "$NGINX_DIR/conf.d/site-manager.conf" || return 1
    fi
    run mkdir -p "$NGINX_DIR/sites-available" "$NGINX_DIR/sites-enabled" "$ACME_DIR" || return 1
    run nginx -t && svc start nginx
}

stop_apache() {
    if has_systemd; then run systemctl disable --now apache2; else run service apache2 stop; fi
}

# ----- PHP ------------------------------------------------------------------
php_available() { local v; for v in $PHP_VERSIONS; do apt_has "php$v-fpm" && echo "$v"; done; }
php_installed() {
    local f
    for f in /etc/php/*/fpm; do [ -d "$f" ] && basename "$(dirname "$f")"; done | sort -V
}
php_default() {
    local v
    v=$(conf php_version)
    if [ -n "$v" ] && php_installed | grep -qx "$v"; then echo "$v"; return; fi
    v=$(php_installed | tail -n 1)
    echo "${v:-8.4}"
}

add_php_repo() {
    local code list=/etc/apt/sources.list.d/php.list key=/usr/share/keyrings/site-manager-php.gpg
    # A distribution ships one version; several means a PHP repository is set up.
    [ "$(php_available | wc -l)" -ge 2 ] && return 0
    code=$(os_codename)
    if ! curl -fsSL -m 30 -o /dev/null "https://packages.sury.org/php/dists/$code/Release"; then
        echo "No PHP repository for '$code'; using the distribution's own PHP"
        return 0
    fi
    run curl -fsSL -m 60 -o "$key" https://packages.sury.org/php/apt.gpg || return 1
    run chmod 644 "$key"
    echo "deb [signed-by=$key] https://packages.sury.org/php/ $code main" | write_file "$list" || return 1
    if ! apt_update; then run rm -f "$list"; apt_update; return 1; fi
}

install_php() {
    local v=$1 ext packages=()
    for ext in fpm cli common mysql sqlite3 xml curl mbstring zip bcmath intl gd; do packages+=("php$v-$ext"); done
    apt_install "${packages[@]}" || return 1
    # Optional, and not shipped for every version (opcache is built in from 8.5).
    for ext in opcache soap imap redis; do
        if apt_has "php$v-$ext"; then apt_install "php$v-$ext" || echo "Optional extension $ext not installed"; fi
    done
    printf 'upload_max_filesize = 64M\npost_max_size = 64M\n' |
        write_file "/etc/php/$v/fpm/conf.d/99-site-manager.ini" || return 1
    svc start "php$v-fpm" && svc reload "php$v-fpm"
}

# ----- database -------------------------------------------------------------
db_server() { command -v mariadbd || command -v mysqld; }
db_tool() { # db_tool client|dump|admin
    local maria=mariadb my=mysql
    [ "$1" = client ] || { maria="mariadb-$1"; my="mysql$1"; }
    if have "$maria"; then echo "$maria"; else echo "$my"; fi
}

install_database() {
    local kind=$1 i package=mariadb-server
    [ "$kind" = mysql ] && package=mysql-server
    # Left behind by site-manager 3; it holds settings that stop MySQL 8 starting.
    run rm -f /etc/mysql/conf.d/low-memory.cnf
    if [ "$(mem_mb)" -lt 1900 ]; then
        printf '[mysqld]\ninnodb_buffer_pool_size = 64M\nperformance_schema = OFF\nmax_connections = 60\n' |
            write_file /etc/mysql/conf.d/site-manager-low-memory.cnf || return 1
    fi
    if ! apt_install "$package"; then
        # Existing data in /var/lib/mysql is never removed.
        echo "Retrying after finishing interrupted package configuration"
        sleep 5
        finish_interrupted_installs
        if ! apt_install "$package"; then
            tail -n 20 /var/log/mysql/error.log 2>/dev/null
            # A half-installed package makes every later apt install fail.
            # "remove" (not purge) leaves the data in /var/lib/mysql alone.
            echo "Removing the half-installed $package packages; data is kept"
            apt_get remove -y "^$package.*"
            return 1
        fi
    fi
    svc start "$([ "$kind" = mysql ] && echo mysql || echo mariadb)" || return 1
    # systemd opens this folder to everyone; without it (some WSL setups and
    # containers) MySQL leaves it private and sites cannot reach the socket.
    if ! has_systemd && [ -d /run/mysqld ]; then run chmod 755 /run/mysqld || return 1; fi
    [ "$DRY" = true ] && return 0
    for i in $(seq 1 30); do "$(db_tool admin)" ping >/dev/null 2>&1 && return 0; sleep 2; done
    echo "The database did not answer within 60 seconds"
    return 1
}

# ----- Node.js --------------------------------------------------------------
install_node() {
    local v=$1 tmp
    tmp=$(mktemp -d) || return 1
    if run curl -fsSL -m 60 -o "$tmp/setup.sh" "https://deb.nodesource.com/setup_$v.x" &&
        run bash "$tmp/setup.sh" && apt_install nodejs && { [ "$DRY" = true ] || have npm; }; then
        rm -rf "$tmp"; return 0
    fi
    echo "NodeSource did not work; using the official nodejs.org build"
    install_node_binary "$v" "$tmp"
    local rc=$?
    rm -rf "$tmp"
    return "$rc"
}

install_node_binary() {
    local v=$1 tmp=$2 arch base="https://nodejs.org/dist/latest-v$1.x" file dir tool
    case "$(uname -m)" in
        x86_64) arch=x64 ;; aarch64 | arm64) arch=arm64 ;;
        *) echo "No Node.js build for $(uname -m)"; return 1 ;;
    esac
    curl -fsSL -m 60 -o "$tmp/SHASUMS256.txt" "$base/SHASUMS256.txt" || return 1
    file=$(awk -v s="linux-$arch.tar.xz" 'substr($2, length($2) - length(s) + 1) == s {print $2}' "$tmp/SHASUMS256.txt")
    [ -n "$file" ] || return 1
    curl -fsSL -m 600 -o "$tmp/$file" "$base/$file" || return 1
    ( cd "$tmp" && grep " $file\$" SHASUMS256.txt | sha256sum -c - ) || return 1
    dir="/usr/local/lib/nodejs"
    run mkdir -p "$dir" && run tar -xJf "$tmp/$file" -C "$dir" --no-same-owner || return 1
    for tool in node npm npx; do run ln -sfn "$dir/${file%.tar.xz}/bin/$tool" "/usr/local/bin/$tool" || return 1; done
}

# ----- Composer -------------------------------------------------------------
install_composer() {
    [ "$DRY" = true ] && { run composer-installer --install-dir=/usr/local/bin; return; }
    have php || { echo "Composer needs PHP, which is not installed"; return 1; }
    local tmp want got rc
    tmp=$(mktemp -d) || return 1
    want=$(curl -fsSL -m 30 https://composer.github.io/installer.sig)
    curl -fsSL -m 60 -o "$tmp/installer.php" https://getcomposer.org/installer
    got=$(sha384sum "$tmp/installer.php" 2>/dev/null | cut -d' ' -f1)
    if [ -z "$want" ] || [ "$want" != "$got" ]; then
        echo "Composer installer checksum mismatch or download failure"; rm -rf "$tmp"; return 1
    fi
    COMPOSER_ALLOW_SUPERUSER=1 php "$tmp/installer.php" --install-dir=/usr/local/bin --filename=composer
    rc=$?
    rm -rf "$tmp"
    return "$rc"
}

# ----- setup ----------------------------------------------------------------
FAILED=()
step() { local name=$1; shift; task "$name" "$@" || FAILED+=("$name"); }

base_packages() {
    apt_install ca-certificates curl git rsync unzip xz-utils tar openssl acl cron iproute2
}

prepare_web_root() {
    local user
    user=$(owner_user)
    # Only the top folder: existing sites keep their own permissions.
    run mkdir -p "$WEB_ROOT" "$SITES_DIR" "$STATE_DIR" "$BACKUP_DIR" &&
        run chown "$user:www-data" "$WEB_ROOT" && run chmod 2775 "$WEB_ROOT" &&
        run chmod 700 "$BACKUP_DIR" || return 1
    [ "$user" = root ] || run usermod -aG www-data "$user"
}

cmd_setup() {
    local env="" php="" db="" node="" firewall="" user="" swap=false apache=false v options=() free
    while [ $# -gt 0 ]; do
        case "$1" in
            --env) env=${2:-}; shift ;;
            --php) php=${2:-}; shift ;;
            --db) db=${2:-}; shift ;;
            --node) node=${2:-}; shift ;;
            --user) user=${2:-}; shift ;;
            --firewall) firewall=yes ;;
            --no-firewall) firewall=no ;;
            *) die "Unknown option for setup: $1" ;;
        esac
        shift
    done
    case "$env" in "" | server | local) ;; *) die "--env must be server or local" ;; esac
    case "$db" in "" | mariadb | mysql | none) ;; *) die "--db must be mariadb, mysql or none" ;; esac
    [[ "$php" =~ ^([0-9]+\.[0-9]+)?$ ]] || die "--php must look like 8.4"
    [[ "$node" =~ ^([0-9]+|none)?$ ]] || die "--node must be a major version such as 24, or none"
    [[ "$user" =~ ^([a-z_][a-z0-9_-]*)?$ ]] || die "Invalid user name: $user"
    if ! have apt-get && [ "$DRY" = false ]; then die "site-manager needs Debian, Ubuntu or a derivative (apt)"; fi

    title "Server setup"
    say "System: $(os_release PRETTY_NAME), $(mem_mb) MB memory"
    free=$(df -Pk / | awk 'NR == 2 {print int($4 / 1024)}')
    if [ "${free:-9999}" -lt 2500 ]; then
        warn "Only $free MB of disk space is free; about 2500 MB is recommended"
        confirm "Continue?" y || return 1
    fi

    # --- preparation needed before the questions ---
    if have cloud-init && [ "$DRY" = false ]; then
        task "Wait for the cloud provider's first-boot setup" timeout 600 cloud-init status --wait ||
            warn "First-boot setup reported a problem; continuing"
    fi
    # A database that failed under version 3 is left half-installed by this file.
    run rm -f /etc/mysql/conf.d/low-memory.cnf
    task "Finish any interrupted package installs" finish_interrupted_installs || warn "Continuing anyway"
    task "Refresh package lists" apt_update || warn "Some package sources failed; continuing with the rest"
    if ! task "Install base tools" base_packages && ! { have curl && have openssl; }; then
        die "Nothing else can be installed without these. This is often temporary: run setup again in a few minutes"
    fi
    task "Add PHP repository" add_php_repo || warn "Using the distribution's own PHP version"

    # --- every question, up front ---
    if [ -z "$env" ]; then
        local n=1
        [ "$(env_mode)" = local ] && n=2
        choose "Where is this running?" "$n" "server|VPS or cloud server (public sites)" "local|My own computer (development)"
        env=$REPLY
    fi
    conf_set environment "$env" || die "Cannot write $CONFIG_FILE"

    if [ "$(owner_user)" = root ] || [ -n "$user" ]; then
        if [ -z "$user" ] && [ "$env" = server ]; then
            say "You are logged in as root. Sites are safer owned by a separate user."
            while true; do
                ask "User to own the sites (created if missing)" deploy
                [[ "$REPLY" =~ ^[a-z_][a-z0-9_-]*$ ]] && break
                warn "Use lowercase letters, digits, - and _"
            done
            user=$REPLY
        fi
    fi
    # Recorded, so that sites have one owner whoever runs sudo later.
    if [ -z "$user" ] && [ "$(owner_user)" != root ]; then user=$(owner_user); fi

    if [ -z "$php" ]; then
        for v in $(php_available); do options+=("$v|PHP $v"); done
        if [ ${#options[@]} -gt 0 ]; then choose "PHP version" 1 "${options[@]}"; php=$REPLY; else php=8.4; fi
    fi
    if [ -n "$(db_server)" ]; then
        ok "Database server already installed; keeping it"; db=none
    elif [ -z "$db" ]; then
        options=("mariadb|MariaDB (recommended, light on memory)")
        apt_has mysql-server && options+=("mysql|MySQL")
        options+=("none|None (use SQLite or a remote database)")
        choose "Database" 1 "${options[@]}"; db=$REPLY
    fi
    if [ -z "$node" ]; then
        if have node && have npm; then ok "Node.js $(node -v) already installed; keeping it"; node=none
        else
            choose "Node.js" 1 "24|Node.js 24 LTS (recommended)" "26|Node.js 26 LTS" "22|Node.js 22 (until April 2027)" "none|None"
            node=$REPLY
        fi
    fi
    if svc_active apache2 2>/dev/null; then
        warn "Apache is running and uses port 80, which Nginx needs"
        confirm "Stop and disable Apache? Sites it serves will go offline" n && apache=true
    fi
    if [ -z "$firewall" ]; then
        local d=n
        [ "$env" = server ] && d=y
        if confirm "Turn on the firewall (allows SSH, HTTP and HTTPS only)?" "$d"; then firewall=yes; else firewall=no; fi
    fi
    if needs_swap && confirm "Little memory here. Add a 1 GB swap file so installs do not run out?" y; then swap=true; fi

    # --- unattended from here ---
    title "Installing (no more questions)"
    [ "$swap" = true ] && step "Create swap file" create_swap
    if [ -n "$user" ]; then
        id "$user" >/dev/null 2>&1 || step "Create user $user" run useradd -m -s /bin/bash "$user"
        conf_set site_user "$user"
    fi
    [ "$apache" = true ] && step "Stop Apache" stop_apache
    step "Nginx" install_nginx
    if task "PHP $php" install_php "$php"; then conf_set php_version "$php"; else FAILED+=("PHP $php"); fi
    [ "$db" = none ] || step "Database ($db)" install_database "$db"
    [ "$node" = none ] || step "Node.js $node" install_node "$node"
    have composer || step "Composer" install_composer
    step "Web folder $WEB_ROOT" prepare_web_root
    [ "$firewall" = yes ] && step "Firewall" setup_firewall

    title "Result"
    if [ ${#FAILED[@]} -gt 0 ]; then
        for v in "${FAILED[@]}"; do err "$v"; done
        say "Everything else is in place. Run 'site-manager setup' again to retry; finished parts are skipped or kept."
        hint "Log: $LOG_FILE"
        return 1
    fi
    ok "Server is ready. Create a site with: sudo site-manager new"
    [ "$firewall" = yes ] && hint "Your cloud provider may have its own firewall: open ports 80 and 443 there too."
    return 0
}

# ---------------------------------------------------------------------------
# sites: site records, nginx configuration, hosts file, databases, permissions
#
# $SITES_DIR/<domain> is the source of truth; nginx configuration is generated
# from it. Custom nginx rules go in $NGINX_DIR/site-manager/<domain>/*.conf.
# ---------------------------------------------------------------------------
valid_domain() {
    [ "${#1}" -le 253 ] && [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$ ]]
}
need_domain() { valid_domain "${1:-}" || die "Not a valid domain name: '${1:-}'"; }

# .dev is a real public ending, so it only counts as local on a local machine.
is_local_domain() {
    case "$1" in
        localhost | *.localhost | *.test | *.local) return 0 ;;
        *) ! is_server ;;
    esac
}

site_exists() { [ -f "$SITES_DIR/$1" ] || [ -f "$NGINX_DIR/sites-available/$1" ]; }
list_sites() {
    local f name
    for f in "$SITES_DIR"/* "$NGINX_DIR"/sites-available/*; do
        [ -f "$f" ] || continue
        name=$(basename "$f")
        case "$name" in default | *.backup.* | *.dpkg-*) continue ;; esac
        valid_domain "$name" && echo "$name"
    done | sort -u
}

# Which other site already answers to this name?
name_taken() { # name_taken NAME SITE_TO_IGNORE -> prints the site
    local site
    for site in $(list_sites); do
        [ "$site" = "$2" ] && continue
        if ( load_site "$site"; case " $S_DOMAIN $S_aliases " in *" $1 "*) exit 0 ;; esac; exit 1 ) 2>/dev/null; then echo "$site"; return 0; fi
    done
    return 1
}

S_KEYS="path public type php ssl cert key aliases db db_user worker"
reset_site() {
    S_DOMAIN=$1 S_path='' S_public='' S_type=php S_php='' S_ssl=none S_cert='' S_key=''
    S_aliases='' S_db='' S_db_user='' S_worker=off S_OWNER=''
}
load_site() {
    local key value
    need_domain "$1"
    reset_site "$1"
    if [ ! -f "$SITES_DIR/$1" ]; then
        [ -f "$NGINX_DIR/sites-available/$1" ] || die "No site called $1 (see: site-manager list)"
        read_vhost "$1"
        S_OWNER=$(folder_owner "$S_path")
        return
    fi
    for key in $S_KEYS; do
        value=$(kv_get "$SITES_DIR/$1" "$key")
        [ -n "$value" ] && printf -v "S_$key" '%s' "$value"
    done
    S_OWNER=$(folder_owner "$S_path")
    return 0
}
save_site() {
    local key var
    for key in $S_KEYS; do var="S_$key"; printf '%s=%s\n' "$key" "${!var}"; done | write_file "$SITES_DIR/$S_DOMAIN" 644
}
site_root() { echo "$S_path${S_public:+/$S_public}"; }

# Understand a site made by site-manager 3 or by hand.
read_vhost() {
    local file="$NGINX_DIR/sites-available/$1" root names
    directive() { awk -v d="$1" '$1 == d {sub(/^[ \t]*[^ \t]+[ \t]+/, ""); sub(/;.*/, ""); print; exit}' "$file"; }
    root=$(directive root)
    [ -n "$root" ] || die "Cannot find the folder for $1 in $file"
    S_path=${root%/}
    case "$S_path" in */public) S_path=${S_path%/public}; S_public=public ;; esac
    S_php=$(sed -nE 's/.*php([0-9]+\.[0-9]+)-fpm.*/\1/p' "$file" | head -n 1)
    if [ -f "$S_path/artisan" ]; then S_type=laravel; elif [ -z "$S_php" ]; then S_type=static; fi
    for names in $(directive server_name); do [ "$names" = "$1" ] || S_aliases="${S_aliases:+$S_aliases }$names"; done
    S_cert=$(directive ssl_certificate); S_key=$(directive ssl_certificate_key)
    case "$S_cert" in
        "") S_ssl=none ;;
        */letsencrypt/*) S_ssl=letsencrypt ;;
        "$SSL_DIR"/*) S_ssl=self ;;
        *) S_ssl=custom ;;
    esac
}

pick_site() { # pick_site [domain] -> S_* loaded
    local options=() name
    if [ -n "${1:-}" ]; then load_site "$1"; return; fi
    for name in $(list_sites); do options+=("$name|$name"); done
    [ ${#options[@]} -gt 0 ] || die "No sites yet. Create one with: sudo site-manager new"
    interactive || die "Say which site, for example: site-manager list"
    choose "Which site?" 1 "${options[@]}"
    load_site "$REPLY"
}

detect_type() { # detect_type DIR -> S_type, S_public
    local sub
    S_type=static S_public=''
    for sub in public web; do
        if [ -f "$1/$sub/index.php" ] || [ -f "$1/$sub/index.html" ]; then S_public=$sub; break; fi
    done
    if [ -f "$1/artisan" ]; then S_type=laravel S_public=public
    elif [ -f "$1/composer.json" ] || [ -f "$1/${S_public:+$S_public/}index.php" ]; then S_type=php; fi
}

# ----- nginx ----------------------------------------------------------------
CONFIG_ID=none   # new for every configuration that apply_site writes
render_vhost() {
    local names="$S_DOMAIN${S_aliases:+ $S_aliases}" v6=false h2_listen='' h2_line='' v
    [ -e /proc/net/if_inet6 ] && v6=true
    v=$(nginx -v 2>&1 | sed -nE 's#.*nginx/([0-9.]+).*#\1#p')
    if [ -n "$v" ] && version_ge "$v" 1.25.1; then h2_line='    http2 on;'; else h2_listen=' http2'; fi
    local acme="    location ^~ /.well-known/acme-challenge/ {
        root $ACME_DIR;
        default_type text/plain;
    }"

    echo "$MARKER from $SITES_DIR/$S_DOMAIN - edits here are overwritten."
    echo "# Put your own rules in $NGINX_DIR/site-manager/$S_DOMAIN/*.conf"
    echo "server {"
    echo "    listen 80;"
    [ "$v6" = true ] && echo "    listen [::]:80;"
    echo "    server_name $names;"
    # Tells apply_site, and nobody outside this machine, which version is live.
    echo "    location = /.well-known/site-manager {"
    echo "        if (\$remote_addr != 127.0.0.1) { return 404; }"
    echo "        default_type text/plain;"
    echo "        return 200 \"$CONFIG_ID\";"
    echo "    }"
    if [ "$S_ssl" != none ]; then
        cat <<CONF
$acme
    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    listen 443 ssl$h2_listen;
CONF
        [ "$v6" = true ] && echo "    listen [::]:443 ssl$h2_listen;"
        [ -n "$h2_line" ] && echo "$h2_line"
        cat <<CONF
    server_name $names;
    ssl_certificate $S_cert;
    ssl_certificate_key $S_key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 1d;
CONF
    fi
    cat <<CONF

    root $(site_root);
    index $([ "$S_type" = static ] && echo "index.html index.htm" || echo "index.php index.html index.htm");
    charset utf-8;
    client_max_body_size 64M;

    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

$acme
    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; }
    location ~ /\\.(?!well-known) { deny all; }

CONF
    if [ "$S_type" = static ]; then
        echo "    location / { try_files \$uri \$uri/ =404; }"
    else
        cat <<CONF
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location ~ \\.php\$ {
        try_files \$uri =404;
        include fastcgi_params;
        fastcgi_pass unix:/run/php/php$S_php-fpm.sock;
        fastcgi_index index.php;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        fastcgi_param DOCUMENT_ROOT \$realpath_root;
    }
CONF
    fi
    cat <<CONF

    include $NGINX_DIR/site-manager/$S_DOMAIN/*.conf;
    access_log /var/log/nginx/$S_DOMAIN-access.log;
    error_log /var/log/nginx/$S_DOMAIN-error.log;
}
CONF
}

# A reload returns before nginx has switched over, so wait for the new site.
wait_until_live() {
    local i
    for i in $(seq 1 20); do
        sleep 0.5
        # The old nginx can still answer for a moment after the new one starts.
        if site_is_live; then sleep 0.5; return 0; fi
    done
    warn "Nginx is slow to switch to the new settings; if $S_DOMAIN does not open, see /var/log/nginx/error.log"
}
# Until the switch the old nginx still answers, with the old settings. With
# HTTPS the certificate is compared too, because port 443 may be new.
site_is_live() {
    local served
    served=$(curl -fsS -m 5 --resolve "$S_DOMAIN:80:127.0.0.1" "http://$S_DOMAIN/.well-known/site-manager" 2>/dev/null)
    [ "$served" = "$CONFIG_ID" ] || return 1
    [ "$S_ssl" = none ] && return 0
    served=$(timeout 5 openssl s_client -connect 127.0.0.1:443 -servername "$S_DOMAIN" < /dev/null 2>/dev/null |
        openssl x509 -noout -fingerprint -sha256 2>/dev/null)
    [ -n "$served" ] && [ "$served" = "$(openssl x509 -in "$S_cert" -noout -fingerprint -sha256 2>/dev/null)" ]
}

# Write the configuration, test it, and put the old one back if nginx rejects it.
apply_site() {
    local file="$NGINX_DIR/sites-available/$S_DOMAIN" link="$NGINX_DIR/sites-enabled/$S_DOMAIN" old="" out
    if [[ "$(site_root)" =~ [[:space:]\;\{\}\"\'\$] ]]; then err "The folder name has characters nginx cannot use: $(site_root)"; return 1; fi
    if [ -f "$file" ]; then
        old="$STATE_DIR/nginx-old/$S_DOMAIN.$(date +%Y%m%d-%H%M%S)"
        run mkdir -p "$STATE_DIR/nginx-old" && run cp -p "$file" "$old" || return 1
        grep -qF "$MARKER" "$file" || warn "Replacing a config not made by this version; the old one is saved at $old"
    fi
    run mkdir -p "$NGINX_DIR/site-manager/$S_DOMAIN" "$NGINX_DIR/sites-enabled" "$ACME_DIR" || return 1
    CONFIG_ID="$(date +%s)-$$-$RANDOM"
    render_vhost | write_file "$file" || return 1
    run ln -sfn "$file" "$link" || return 1
    [ "$DRY" = true ] && { save_site; return; }
    if out=$(nginx -t 2>&1) && svc reload nginx; then wait_until_live; save_site; return; fi
    err "Nginx rejected the configuration; undoing the change"
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    if [ -n "$old" ]; then cp -p "$old" "$file"; else rm -f "$file" "$link"; fi
    nginx -t >/dev/null 2>&1 && svc reload nginx
    return 1
}

# The HTTP code this server gives for the loaded site's front page.
site_status() {
    curl -ks -o /dev/null -m 10 -w '%{http_code}' --resolve "$S_DOMAIN:80:127.0.0.1" --resolve "$S_DOMAIN:443:127.0.0.1" \
        "$([ "$S_ssl" = none ] && echo http || echo https)://$S_DOMAIN/"
}

# ----- /etc/hosts (exact names only) ----------------------------------------
hosts_has() { awk -v d="$1" '/^[ \t]*#/ {next} {for (i = 2; i <= NF; i++) if ($i == d) f = 1} END {exit !f}' "$HOSTS_FILE"; }
hosts_add() {
    hosts_has "$1" && return 0
    if [ "$DRY" = true ]; then say "+ add $1 to $HOSTS_FILE"; return; fi
    [ -z "$(tail -c 1 "$HOSTS_FILE")" ] || echo >> "$HOSTS_FILE"
    echo "127.0.0.1 $1" >> "$HOSTS_FILE"
}
hosts_remove() {
    local new
    [ "$1" = localhost ] && return 0
    hosts_has "$1" || return 0
    if [ "$DRY" = true ]; then say "+ remove $1 from $HOSTS_FILE"; return; fi
    new=$(awk -v d="$1" '
        $1 != "127.0.0.1" {print; next}
        {hit = 0; out = $1; n = 0
         for (i = 2; i <= NF; i++) if ($i == d) hit = 1; else {out = out " " $i; n++}
         if (!hit) print; else if (n) print out}' "$HOSTS_FILE") || return 1
    printf '%s\n' "$new" > "$HOSTS_FILE"
}

# ----- databases ------------------------------------------------------------
db_connect() {
    "$(db_tool admin)" status >/dev/null 2>&1 && return 0
    [ -n "$(db_server)" ] || { err "No database server is installed"; return 1; }
    ask_secret "Database root password"
    export MYSQL_PWD="$REPLY"
    "$(db_tool admin)" status >/dev/null 2>&1 || { unset MYSQL_PWD; err "Cannot log in to the database as root"; return 1; }
}
db_sql() { printf '%s\n' "$1" | "$(db_tool client)" --batch --skip-column-names; }
valid_db_name() { [[ "$1" =~ ^[A-Za-z0-9_]{1,32}$ ]]; }
sql_quote() { # quotes held in a variable: bash versions differ on escaped ones
    local q="'" b='\' s
    s=${1//"$b"/"$b$b"}
    s=${s//"$q"/$q$q}
    printf '%s' "$q$s$q"
}

# db_create NAME USER PASSWORD  (SQL goes through stdin, never the process list)
db_create() {
    if ! valid_db_name "$1" || ! valid_db_name "$2"; then err "Unsupported database name or user: $1 / $2"; return 1; fi
    if [ "$DRY" = true ]; then say "+ create database $1 and user $2"; return; fi
    db_connect || return 1
    db_sql "CREATE DATABASE IF NOT EXISTS \`$1\` CHARACTER SET utf8mb4;
        CREATE USER IF NOT EXISTS '$2'@'localhost' IDENTIFIED BY $(sql_quote "$3");
        ALTER USER '$2'@'localhost' IDENTIFIED BY $(sql_quote "$3");
        GRANT ALL PRIVILEGES ON \`$1\`.* TO '$2'@'localhost';"
}
random_password() { openssl rand -hex 16; }

# ----- .env files -----------------------------------------------------------
env_get() {
    local v
    v=$(kv_get "$1" "$2"); v=${v%$'\r'}
    case "$v" in \"*\") v=${v#\"}; v=${v%\"} ;; \'*\') v=${v#\'}; v=${v%\'} ;; esac
    echo "$v"
}
env_set() { # keeps position, owner and mode; also fills in "# KEY=" lines
    if [ "$DRY" = true ]; then say "+ set $2 in $1"; return; fi
    local new
    new=$(K="$2" V="$3" awk 'BEGIN {k = ENVIRON["K"]; v = ENVIRON["V"]}
        {line = $0; sub(/^#[ \t]*/, "", line)}
        !done && index(line, k "=") == 1 {print k "=" v; done = 1; next}
        {print}
        END {if (!done) print k "=" v}' "$1") || return 1
    printf '%s\n' "$new" > "$1"
}

# ----- permissions ----------------------------------------------------------
# You own the files, the web server can read them, and it can write only where
# the app needs it. Programs such as vendor/bin/* stay executable. Laravel's
# writable folders are closed to other users: logs, sessions, SQLite files and
# the cached configuration (a copy of .env) are in them.
fix_permissions() {
    local dir=$1 user sub
    user=$(owner_user)
    run chown -Rh "$user:www-data" "$dir" && run chmod -R u=rwX,go=rX "$dir" || return 1
    if [ -f "$dir/artisan" ]; then
        run mkdir -p "$dir"/storage/{app/public,framework/{cache/data,sessions,views},logs} "$dir/bootstrap/cache"
        run chmod u+x "$dir/artisan"
        for sub in storage bootstrap/cache database; do
            [ -d "$dir/$sub" ] || [ "$DRY" = true ] || continue
            run chown -Rh "$user:www-data" "$dir/$sub" && run chmod -R u=rwX,g=rwX,o= "$dir/$sub" &&
                run find "$dir/$sub" -type d -exec chmod g+s {} + || return 1
        done
    fi
    # Keep these mode changes from showing up as edits that would block a deploy.
    if [ -d "$dir/.git" ] && have git; then as_user "$dir" git config core.fileMode false; fi
    for sub in "$dir"/.env "$dir"/.env.*; do
        if [ -f "$sub" ] && [ ! -L "$sub" ]; then run chmod 640 "$sub"; fi
    done
    return 0
}

check_reachable() {
    [ "$DRY" = true ] && return 0
    runuser -u www-data -- test -r "$(site_root)" 2>/dev/null && return 0
    warn "The web server cannot read $(site_root)"
    hint "A parent folder blocks it, which is usual inside a home folder."
    hint "Allow it with: sudo setfacl -m u:www-data:x $(dirname "$S_path")  (repeat for each parent)"
}

# ---------------------------------------------------------------------------
# ssl: Let's Encrypt for public domains, a private authority for local ones
# ---------------------------------------------------------------------------
cert_days_left() {
    local end
    end=$(openssl x509 -in "$1" -noout -enddate 2>/dev/null | cut -d= -f2)
    [ -n "$end" ] || return 1
    echo $((($(date -d "$end" +%s) - $(date +%s)) / 86400))
}

# Can nginx use this site's certificate files, for every name of the site?
cert_usable() {
    local name names
    [ "$S_ssl" != none ] || return 1
    # The paths can come from a backup, and end up in the nginx configuration.
    [[ "$S_cert" =~ ^/[A-Za-z0-9._/-]+$ && "$S_key" =~ ^/[A-Za-z0-9._/-]+$ ]] || return 1
    [ -f "$S_cert" ] && [ -f "$S_key" ] && openssl x509 -in "$S_cert" -noout -checkend 0 > /dev/null 2>&1 || return 1
    [ "$(openssl x509 -in "$S_cert" -noout -pubkey 2>/dev/null)" = "$(openssl pkey -in "$S_key" -pubout 2>/dev/null)" ] || return 1
    names=" $(openssl x509 -in "$S_cert" -noout -text | grep -o 'DNS:[^, ]*' | cut -c5- | tr '\n' ' ')"
    for name in $S_DOMAIN $S_aliases; do
        case "$names" in *" $name "* | *" *.${name#*.} "*) ;; *) return 1 ;; esac
    done
}

# One local authority signs every local site, so it only has to be trusted once.
ensure_local_ca() {
    [ -f "$SSL_DIR/ca.crt" ] && [ -f "$SSL_DIR/ca.key" ] && return 0
    run mkdir -p "$SSL_DIR" || return 1
    ( umask 077 && run openssl genrsa -out "$SSL_DIR/ca.key" 2048 ) || return 1
    printf '[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ca\n[dn]\nO=Site Manager\nCN=Site Manager Local CA %s\n[ca]\nbasicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n' \
        "$(hostname)" | write_file "$SSL_DIR/ca.cnf" || return 1
    run openssl req -x509 -new -sha256 -days 3650 -key "$SSL_DIR/ca.key" -config "$SSL_DIR/ca.cnf" -out "$SSL_DIR/ca.crt"
}

trust_local_ca() {
    local user home db
    run cp "$SSL_DIR/ca.crt" /usr/local/share/ca-certificates/site-manager-local-ca.crt && run update-ca-certificates || return 1
    # Chrome and Firefox keep their own list for each user.
    have certutil || apt_install libnss3-tools || return 0
    user=$(owner_user); home=$(user_home "$user")
    as_user / mkdir -p "$home/.pki/nssdb"
    [ -f "$home/.pki/nssdb/cert9.db" ] || as_user / certutil -d "sql:$home/.pki/nssdb" -N --empty-password
    for db in "$home/.pki/nssdb" "$home"/.mozilla/firefox/*/ "$home"/snap/firefox/common/.mozilla/firefox/*/; do
        [ -f "$db/cert9.db" ] && as_user / certutil -d "sql:$db" -A -t C,, -n "Site Manager Local CA" -i "$SSL_DIR/ca.crt"
    done
    return 0
}

local_certificate() {
    local base="$SSL_DIR/$S_DOMAIN" name sans="DNS:$S_DOMAIN,DNS:*.$S_DOMAIN"
    for name in $S_aliases; do sans="$sans,DNS:$name"; done
    ensure_local_ca || return 1
    ( umask 077 && run openssl genrsa -out "$base.key" 2048 ) || return 1
    printf 'basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=%s\n' "$sans" |
        write_file "$base.ext" || return 1
    # 820 days: Apple devices refuse longer certificates.
    run openssl req -new -sha256 -key "$base.key" -subj "/CN=${S_DOMAIN:0:64}" -out "$base.csr" &&
        run openssl x509 -req -sha256 -days 820 -in "$base.csr" -CA "$SSL_DIR/ca.crt" -CAkey "$SSL_DIR/ca.key" \
            -CAcreateserial -extfile "$base.ext" -out "$base.crt" || return 1
    run rm -f "$base.csr" "$base.ext"
}

# Fetch a test file through the public address, as Let's Encrypt will.
acme_reachable() { # acme_reachable DOMAIN [curl options]
    local token="sm-$$-$RANDOM" body domain=$1
    shift
    mkdir -p "$ACME_DIR/.well-known/acme-challenge" || return 1
    echo "$token" > "$ACME_DIR/.well-known/acme-challenge/$token"
    body=$(curl -fsS -m 15 "$@" "http://$domain/.well-known/acme-challenge/$token" 2>/dev/null)
    rm -f "$ACME_DIR/.well-known/acme-challenge/$token"
    [ "$body" = "$token" ]
}

ssl_letsencrypt() {
    local email=$1 name args=()
    if [ -z "$email" ]; then
        ask "Email for Let's Encrypt (blank for none)" "$(conf email)"
        email=$REPLY
    fi
    if [ -n "$email" ]; then
        [[ "$email" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || { err "Not a valid email address: $email"; return 1; }
        conf_set email "$email"; args+=(--email "$email")
    else
        args+=(--register-unsafely-without-email)
    fi
    need_tool certbot || return 1
    apply_site || return 1      # makes sure the challenge folder is being served
    for name in $S_DOMAIN $S_aliases; do
        hosts_remove "$name"    # a 127.0.0.1 entry would hide the public address
        args+=(-d "$name")
        if [ "$DRY" = false ] && ! acme_reachable "$name"; then
            warn "$name does not reach this server on port 80"
            hint "Point its DNS record here and open port 80 (also in your cloud provider's firewall)."
            confirm "Try anyway?" n || return 1
        fi
    done
    task "Get Let's Encrypt certificate for $S_DOMAIN" run certbot certonly --non-interactive --agree-tos \
        --webroot -w "$ACME_DIR" --cert-name "$S_DOMAIN" --expand \
        --deploy-hook "nginx -s reload" "${args[@]}" || return 1
    S_ssl=letsencrypt S_cert="$LE_DIR/$S_DOMAIN/fullchain.pem" S_key="$LE_DIR/$S_DOMAIN/privkey.pem"
}

ssl_on() { # site already loaded
    local email=${1:-}
    if is_local_domain "$S_DOMAIN"; then
        task "Create local certificate for $S_DOMAIN" local_certificate || return 1
        S_ssl=self S_cert="$SSL_DIR/$S_DOMAIN.crt" S_key="$SSL_DIR/$S_DOMAIN.key"
    else
        ssl_letsencrypt "$email" || return 1
    fi
    apply_site || return 1
    set_app_url
    ok "https://$S_DOMAIN is ready"
    [ "$S_ssl" = self ] || return 0
    if ! is_server && [ ! -f /usr/local/share/ca-certificates/site-manager-local-ca.crt ]; then
        confirm "Trust local certificates on this computer, so browsers show no warning?" y &&
            task "Trust the local certificate authority" trust_local_ca && hint "Restart your browser to pick it up."
    else
        hint "To trust it on another computer, import $SSL_DIR/ca.crt there."
    fi
    return 0
}

ssl_off() {
    local was=$S_ssl
    S_ssl=none S_cert='' S_key=''
    apply_site || return 1
    set_app_url
    case "$was" in
        self) run rm -f "$SSL_DIR/$S_DOMAIN.crt" "$SSL_DIR/$S_DOMAIN.key" "$SSL_DIR/$S_DOMAIN.conf" ;;
        letsencrypt) have certbot && task "Delete Let's Encrypt certificate" run certbot delete --non-interactive --cert-name "$S_DOMAIN" ;;
    esac
    ok "http://$S_DOMAIN now works without HTTPS"
}

ssl_status() {
    local name days
    title "Certificates"
    for name in $(list_sites); do
        load_site "$name"
        if [ "$S_ssl" = none ]; then printf '  %-32s %s\n' "$name" "no HTTPS"; continue; fi
        if ! days=$(cert_days_left "$S_cert"); then
            printf '  %-32s %s\n' "$name" "${RED}certificate missing: $S_cert${NC}"
        elif [ "$days" -lt 0 ]; then printf '  %-32s %s\n' "$name" "${RED}$S_ssl, expired${NC}"
        elif [ "$days" -lt 21 ]; then printf '  %-32s %s\n' "$name" "${YELLOW}$S_ssl, $days days left${NC}"
        else printf '  %-32s %s\n' "$name" "${GREEN}$S_ssl, $days days left${NC}"; fi
    done
}

cmd_ssl() {
    local action=on domain="" email=""
    case "${1:-}" in on | off | status | renew) action=$1; shift ;; esac
    while [ $# -gt 0 ]; do
        case "$1" in --email) email=${2:-}; shift ;; -*) die "Unknown option for ssl: $1" ;; *) domain=$1 ;; esac
        shift
    done
    case "$action" in
        status) ssl_status ;;
        on) pick_site "$domain"; ssl_on "$email" ;;
        off) pick_site "$domain"; ssl_off ;;
        renew)
            pick_site "$domain"
            case "$S_ssl" in
                letsencrypt) task "Renew $S_DOMAIN" run certbot renew --cert-name "$S_DOMAIN" && svc reload nginx ;;
                self) ssl_on ;;
                *) die "$S_DOMAIN has no certificate managed here" ;;
            esac ;;
    esac
}

# ---------------------------------------------------------------------------
# commands: new, list, delete, php, permissions, deploy, worker, logs
# ---------------------------------------------------------------------------
set_app_url() {
    local scheme=http
    [ "$S_ssl" = none ] || scheme=https
    [ "$S_type" = laravel ] && [ -f "$S_path/.env" ] || return 0
    env_set "$S_path/.env" APP_URL "$scheme://$S_DOMAIN"
    refresh_config_cache
}
refresh_config_cache() {
    [ -f "$S_path/bootstrap/cache/config.php" ] || return 0
    artisan config:cache >/dev/null 2>&1 || warn "Run 'php artisan config:cache' in $S_path"
}
php_bin() { if have "php$S_php"; then echo "php$S_php"; else echo php; fi; }
artisan() { as_user "$S_path" "$(php_bin)" artisan "$@"; }
composer_install() {
    local args=(install --no-interaction --prefer-dist) bin
    is_server && args+=(--no-dev --optimize-autoloader)
    bin=$(command -v composer) || { [ "$DRY" = true ] && bin=composer; } || { echo "Composer is not installed"; return 1; }
    as_user "$S_path" "$(php_bin)" "$bin" "${args[@]}"
}
build_assets() {
    if [ -f "$S_path/package-lock.json" ]; then as_user "$S_path" npm ci; else as_user "$S_path" npm install; fi &&
        as_user "$S_path" npm run build --if-present
}

site_database() { # create a database and put its details in .env
    local name pass
    name=$(echo "$S_DOMAIN" | tr -c 'A-Za-z0-9\n' '_' | cut -c1-32)
    pass=$(random_password)
    if [ -n "$(db_server)" ] && [ "$DRY" = false ]; then
        db_connect || return 1
        if [ -n "$(db_sql "SHOW DATABASES LIKE '${name//_/\\_}'")" ]; then
            err "A database called $name already exists; leaving it alone"; return 1
        fi
    fi
    db_create "$name" "$name" "$pass" || return 1
    S_db=$name S_db_user=$name
    if [ -f "$S_path/.env" ]; then
        env_set "$S_path/.env" DB_CONNECTION mysql
        env_set "$S_path/.env" DB_HOST localhost
        env_set "$S_path/.env" DB_PORT 3306
        env_set "$S_path/.env" DB_DATABASE "$name"
        env_set "$S_path/.env" DB_USERNAME "$name"
        env_set "$S_path/.env" DB_PASSWORD "$pass"
        ok "Database $name created; details are in .env"
    else
        ok "Database $name created. User: $name  Password: $pass"
    fi
}

# Dependencies, .env, key, database, assets. Problems are reported, not fatal.
prepare_app() {
    local want_db=$1 migrate=${2:-y} env="$S_path/.env"   # migrate: yes, or the default answer y or n
    local source=${3:-} had_env=false d=n
    [ -f "$env" ] && had_env=true
    if [ -f "$S_path/composer.json" ] && [ ! -d "$S_path/vendor" ]; then
        task "Install PHP dependencies" composer_install || warn "Fix this, then run: site-manager deploy $S_DOMAIN"
    fi
    if [ "$S_type" = laravel ] && [ ! -f "$env" ] && [ -f "$S_path/.env.example" ]; then
        as_user "$S_path" cp .env.example .env
        if is_server; then env_set "$env" APP_ENV production; env_set "$env" APP_DEBUG false; fi
    fi
    if [ "$want_db" = ask ]; then
        want_db=no
        if [ "$S_type" != static ] && [ -n "$(db_server)" ]; then
            # A linked project with an .env has a database already; a new one would replace it there.
            case "$(env_get "$env" DB_CONNECTION)" in mysql | mariadb) [ "$source$had_env" = linktrue ] || d=y ;; esac
            confirm "Create a database for this site?" "$d" && want_db=yes
        fi
    fi
    if [ "$want_db" = yes ]; then   # a new database is empty, so migrating it is safe
        if site_database; then migrate=y; else warn "Continuing without a new database"; fi
    fi
    if [ "$S_type" = laravel ] && [ -d "$S_path/vendor" ] && [ -f "$env" ]; then
        [ -n "$(env_get "$env" APP_KEY)" ] || task "Generate application key" artisan key:generate --force
        if [ "$(env_get "$env" DB_CONNECTION)" = sqlite ] && [ -z "$(env_get "$env" DB_DATABASE)" ] &&
            [ ! -f "$S_path/database/database.sqlite" ]; then as_user "$S_path" touch database/database.sqlite; [ "$migrate" = yes ] || migrate=y; fi
        if [ "$migrate" = yes ] || confirm "Run database migrations on $(env_get "$env" DB_DATABASE | grep . || echo "its database")?" "$migrate"; then
            task "Run migrations" artisan migrate --force || warn "Check the DB_ settings in $env"
        elif [ "$migrate" = n ]; then
            hint "Migrations were not run, because this project's database may be in use. To run them: php artisan migrate"
        fi
        [ -e "$S_path/public/storage" ] || task "Link public storage" artisan storage:link
    fi
    if [ -f "$S_path/package.json" ] && have npm; then task "Build front-end assets" build_assets || warn "Assets were not built"; fi
    return 0
}

clone_repo() {
    local url=$1 user home
    user=$(owner_user); home=$(user_home "$user")
    if [[ "$url" == git@* || "$url" == ssh://* ]] && [ "$DRY" = false ] && ! ls "$home"/.ssh/id_* >/dev/null 2>&1; then
        as_user / mkdir -p -m 700 "$home/.ssh"
        as_user / ssh-keygen -q -t ed25519 -N '' -f "$home/.ssh/id_ed25519" || return 1
        say "Add this deploy key to the repository (GitHub: Settings > Deploy keys):"
        printf '\n%s\n\n' "$(cat "$home/.ssh/id_ed25519.pub")"
        interactive || { err "Run this again once the key is added"; return 1; }
        ask "Press Enter when it is added" ""
    fi
    task "Clone $url" as_user "$S_path" git clone -- "$url" . && return 0
    hint "For a private repository use its SSH address, such as git@github.com:you/project.git"
    return 1
}

welcome_page() {
    write_file "$1/index.html" <<'HTML'
<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width">
<title>It works</title>
<style>body{font:18px/1.6 system-ui,sans-serif;max-width:32rem;margin:20vh auto;padding:0 1rem}</style>
<h1>It works</h1>
<p>This site is set up. Replace this page with your project.</p>
HTML
}

cmd_new() {
    local domain="" source="" value="" folder="" php="" want_db=ask want_ssl=ask aliases="" created=false email="" name names="" other migrate=y
    while [ $# -gt 0 ]; do
        case "$1" in
            --laravel) source=laravel ;;
            --empty) source=empty ;;
            --git) source=git value=${2:-}; shift ;;
            --copy) source=copy value=${2:-}; shift ;;
            --link) source=link value=${2:-}; shift ;;
            --folder) folder=${2:-}; shift ;;
            --php) php=${2:-}; shift ;;
            --alias) aliases="${aliases:+$aliases }${2:-}"; shift ;;
            --email) email=${2:-}; shift ;;
            --db) want_db=yes ;; --no-db) want_db=no ;;
            --migrate) migrate=yes ;;
            --ssl) want_ssl=yes ;; --no-ssl) want_ssl=no ;;
            -*) die "Unknown option for new: $1" ;;
            *) domain=$1 ;;
        esac
        shift
    done
    [ "$DRY" = true ] || have nginx || die "Nginx is not installed. Run: sudo site-manager setup"

    title "New site"
    if [ -z "$domain" ]; then
        ask "Domain ($(is_server && echo example.com || echo myapp.test))" ""; domain=$REPLY
    fi
    need_domain "$domain"
    site_exists "$domain" && die "$domain already exists. Remove it first with: site-manager delete $domain"
    if other=$(name_taken "$domain" ""); then die "$domain is already an alias of $other"; fi
    for name in $aliases; do
        need_domain "$name"
        case " $domain $names " in *" $name "*) continue ;; esac   # given twice
        if other=$(name_taken "$name" ""); then die "$name already belongs to $other"; fi
        names="${names:+$names }$name"
    done
    aliases=$names
    if [ -z "$source" ]; then
        interactive || die "Say where the site comes from: --laravel, --empty, --git URL, --copy DIR or --link DIR"
        choose "Where does the site come from?" 1 "laravel|A new Laravel project" "git|A Git repository" \
            "copy|Copy a folder into $WEB_ROOT" "link|Use a folder where it already is" "empty|An empty site"
        source=$REPLY
        case "$source" in
            git) ask "Repository URL" ""; value=$REPLY ;;
            copy | link) ask "Full path to the folder" ""; value=$REPLY ;;
        esac
    fi
    case "$source" in
        git) [[ "$value" =~ ^(https?://|ssh://|git@)[^[:space:]]+$ ]] || die "Not a Git URL: $value" ;;
        copy | link)
            [ -d "$value" ] || die "Folder not found: $value"
            value=$(cd "$value" && pwd -P) ;;
    esac

    reset_site "$domain"
    S_aliases=$aliases
    S_php=${php:-$(php_default)}
    if [ "$DRY" = false ] && ! php_installed | grep -qx "$S_php"; then
        die "PHP $S_php is not installed. Add it with: sudo site-manager php install $S_php"
    fi
    if [ "$source" = link ]; then
        S_path=$value S_OWNER=$(folder_owner "$value")
        unsafe_folder "$S_path" && die "Refusing to use a system or home folder as a site: $S_path"
        [ "$migrate" = yes ] || migrate=n
        say "Files in $S_path will belong to $(owner_user) and the group www-data, and their permissions will be set."
        confirm "Continue?" y || die "Nothing was changed"
    else
        folder=${folder:-$domain}
        [[ "$folder" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || die "Folder must be a simple name inside $WEB_ROOT: $folder"
        S_path="$WEB_ROOT/$folder"
        if [ -d "$S_path" ] && [ -n "$(ls -A "$S_path")" ]; then
            die "$S_path already has files. To use them: site-manager new $domain --link $S_path"
        fi
        case "$S_path/" in "$value"/*) [ "$source" = copy ] && die "The source folder contains the target" ;; esac
        created=true
        run mkdir -p "$S_path" && run chown "$(owner_user):www-data" "$S_path" || return 1
    fi

    case "$source" in
        laravel) task "Create Laravel project (takes a minute)" as_user "$S_path" composer create-project --prefer-dist laravel/laravel . ;;
        git) clone_repo "$value" ;;
        copy) need_tool rsync && task "Copy files" run rsync -a --exclude=/node_modules --exclude=/vendor "$value/" "$S_path/" ;;
        empty) welcome_page "$S_path" ;;
        link) true ;;
    esac
    if [ $? -ne 0 ]; then
        [ "$created" = true ] && run rm -rf "$S_path"
        die "The site was not created"
    fi
    detect_type "$S_path"
    [ "$DRY" = true ] && [ "$source" = laravel ] && S_type=laravel S_public=public
    [ "$source" = empty ] && S_type=php
    # Laravel's installer writes a development .env, whose error pages show secrets.
    if [ "$source" = laravel ] && is_server; then
        env_set "$S_path/.env" APP_ENV production && env_set "$S_path/.env" APP_DEBUG false
    fi
    ok "Type: $S_type, folder: $S_path"
    [ "$source" = copy ] && hint "The original in $value is unchanged."

    task "Set permissions" fix_permissions "$S_path" || warn "Some permissions could not be set"
    prepare_app "$want_db" "$migrate" "$source"
    task "Finish permissions" fix_permissions "$S_path" || warn "Some permissions could not be set"
    for value in $domain $aliases; do is_local_domain "$value" && hosts_add "$value"; done
    apply_site || die "Files are in $S_path, but Nginx could not be configured"
    check_reachable
    set_app_url
    ok "http://$domain is ready"
    if [ "$want_ssl" = yes ] || { [ "$want_ssl" = ask ] && interactive && confirm "Turn on HTTPS?" y; }; then
        ssl_on "$email" || warn "HTTPS is not on yet. Try again with: sudo site-manager ssl $domain"
    fi
    return 0
}

cmd_list() {
    local name found=false
    title "Sites"
    for name in $(list_sites); do
        [ "$found" = true ] || printf '  %s%-30s %-8s %-5s %-12s %s%s\n' "$BOLD" DOMAIN TYPE PHP HTTPS FOLDER "$NC"
        found=true
        load_site "$name"
        printf '  %-30s %-8s %-5s %-12s %s\n' "$name" "$S_type" "$([ "$S_type" = static ] && echo - || echo "$S_php")" "$S_ssl" "$S_path"
    done
    [ "$found" = true ] || say "None yet. Create one with: sudo site-manager new"
}

# Folders that must never be treated as a site or deleted.
unsafe_folder() {
    local real home root
    real=$(cd "$1" 2>/dev/null && pwd -P) || return 0
    case "$WEB_ROOT/" in "$real"/*) return 0 ;; esac
    root=$(cd "$WEB_ROOT" 2>/dev/null && pwd -P) || root=$WEB_ROOT
    [ "$real" = "$root" ] && return 0
    case "$real" in
        "$root"/*) ;;   # a web root such as /usr/share/nginx/html is still usable
        /usr/* | /var/lib* | /var/log* | /var/cache* | /var/spool* | /var/mail* | /var/backups* | /var/tmp*) return 0 ;;
    esac
    case "$real" in / | /bin* | /boot* | /dev* | /etc* | /lib* | /proc* | /root | /run* | /sbin* | /sys* | /usr | /var | /opt | /srv | /home | /mnt | /media | /tmp) return 0 ;; esac
    while IFS=: read -r _ _ _ _ _ home _; do
        [ -n "$home" ] && [ "$home" != / ] && [ "$real" = "${home%/}" ] && return 0
    done < /etc/passwd
    return 1
}
folder_shared() { # does another site live in, around or at this folder?
    local me=$S_DOMAIN path=$1 name shared=1
    for name in $(list_sites); do
        [ "$name" = "$me" ] && continue
        if ( load_site "$name"; case "$S_path/" in "$path"/*) exit 0 ;; esac; case "$path/" in "$S_path"/*) exit 0 ;; esac; exit 1 ) 2>/dev/null; then
            warn "$name also uses this folder"; shared=0
        fi
    done
    return "$shared"
}

cmd_delete() {
    local domain="" files=ask drop=ask name
    while [ $# -gt 0 ]; do
        case "$1" in
            --files) files=yes ;; --keep-files) files=no ;;
            --drop-db) drop=yes ;; --keep-db) drop=no ;;
            -*) die "Unknown option for delete: $1" ;; *) domain=$1 ;;
        esac
        shift
    done
    pick_site "$domain"
    title "Delete $S_DOMAIN"
    say "Folder:   $S_path"
    [ -n "$S_db" ] && say "Database: $S_db"
    confirm_typed "This removes the site from Nginx. Files and database are asked about separately." "$S_DOMAIN" || die "Nothing was deleted"
    if [ "$files" = ask ]; then files=no; interactive && confirm "Also delete all files in $S_path? This cannot be undone" n && files=yes; fi
    if [ -n "$S_db" ] && [ "$drop" = ask ]; then drop=no; interactive && confirm "Also delete database $S_db? This cannot be undone" n && drop=yes; fi

    [ "$S_worker" = on ] && worker_off
    run rm -f "$NGINX_DIR/sites-enabled/$S_DOMAIN"
    if [ -f "$NGINX_DIR/sites-available/$S_DOMAIN" ]; then
        run mkdir -p "$STATE_DIR/nginx-old"
        run mv "$NGINX_DIR/sites-available/$S_DOMAIN" "$STATE_DIR/nginx-old/$S_DOMAIN.deleted"
    fi
    if [ "$DRY" = false ]; then nginx -t >/dev/null 2>&1 && svc reload nginx || warn "Nginx was not reloaded; check: sudo nginx -t"; fi
    for name in $S_DOMAIN $S_aliases; do hosts_remove "$name"; done
    case "$S_ssl" in
        self) run rm -f "$SSL_DIR/$S_DOMAIN".{crt,key,conf} ;;
        letsencrypt) have certbot && task "Delete certificate" run certbot delete --non-interactive --cert-name "$S_DOMAIN" ;;
    esac
    if [ "$files" = yes ]; then
        if unsafe_folder "$S_path" || folder_shared "$S_path"; then warn "Not deleting $S_path: it is a protected or shared folder"
        else run rm -rf -- "$S_path" && ok "Files deleted"; fi
    fi
    if [ "$drop" = yes ] && [ -n "$S_db" ] && valid_db_name "$S_db"; then
        if [ "$DRY" = true ]; then say "+ drop database $S_db"
        elif db_connect && db_sql "DROP DATABASE IF EXISTS \`$S_db\`; DROP USER IF EXISTS '$S_db_user'@'localhost';"; then ok "Database deleted"; fi
    fi
    run rm -f "$SITES_DIR/$S_DOMAIN"
    ok "$S_DOMAIN removed"
}

# Can the installed Composer packages run on this PHP version? Prints what is in
# the way. Unknown (no packages, or Composer itself failed) counts as yes.
php_supported() { # php_supported VERSION
    local composer out args=(check-platform-reqs --no-interaction --no-ansi)
    [ -f "$S_path/vendor/composer/installed.json" ] && have "php$1" && composer=$(command -v composer) || return 0
    is_server && args+=(--no-dev)
    out=$(DRY=false as_user "$S_path" "php$1" "$composer" "${args[@]}" 2>/dev/null) && return 0
    out=$(printf '%s\n' "$out" | grep -E '(failed|missing)[[:space:]]*$' | tr -s ' ')
    [ -n "$out" ] || return 0
    printf '%s\n' "$out"
    return 1
}

cmd_php() {
    local v old why before after
    if [ "${1:-}" = install ]; then
        v=${2:-}
        [[ "$v" =~ ^[0-9]+\.[0-9]+$ ]] || die "Usage: site-manager php install 8.4"
        task "Add PHP repository" add_php_repo
        task "Install PHP $v" install_php "$v"; return
    fi
    pick_site "${1:-}"
    [ "$S_type" = static ] && die "$S_DOMAIN is a static site"
    v=${2:-}
    if [ -z "$v" ]; then
        local options=() name
        for name in $(php_installed); do options+=("$name|PHP $name"); done
        [ ${#options[@]} -gt 0 ] || die "No PHP version is installed"
        interactive || die "Usage: site-manager php <domain> <version>"
        choose "PHP version for $S_DOMAIN (now $S_php)" 1 "${options[@]}"; v=$REPLY
    fi
    [ "$DRY" = true ] || php_installed | grep -qx "$v" || die "PHP $v is not installed. Run: sudo site-manager php install $v"
    old=$S_php
    if [ "$v" != "$old" ] && ! why=$(php_supported "$v"); then
        warn "Packages of $S_DOMAIN do not support PHP $v:"
        printf '%s\n' "$why" | sed 's/^/    /' >&2
        # If they do not support the present version either, this cannot make it worse.
        if php_supported "$old" > /dev/null; then die "Nothing was changed; $S_DOMAIN stays on PHP $old"; fi
    fi
    before=$(site_status)
    S_php=$v
    apply_site || return 1
    if [ "$DRY" = false ] && [ "$v" != "$old" ]; then
        after=$(site_status)
        case "$before/$after" in
            [234]*/5* | [234]*/000)
                err "$S_DOMAIN answers with HTTP $after on PHP $v; going back to PHP $old"
                S_php=$old
                apply_site || err "Could not go back; run: sudo site-manager php $S_DOMAIN $old"
                hint "See why with: sudo site-manager logs $S_DOMAIN" >&2
                return 1 ;;
        esac
    fi
    ok "$S_DOMAIN now uses PHP $v"
    if [ "$S_worker" = on ]; then worker_on; fi
}

cmd_permissions() {
    if [ -d "${1:-}" ]; then
        local dir
        dir=$(cd "$1" && pwd -P)
        S_OWNER=$(folder_owner "$dir")
        unsafe_folder "$dir" && die "Refusing to change a system or home folder: $dir"
        task "Fix permissions in $dir" fix_permissions "$dir"; return
    fi
    pick_site "${1:-}"
    unsafe_folder "$S_path" && die "Refusing to change $S_path"
    task "Fix permissions for $S_DOMAIN" fix_permissions "$S_path" && check_reachable
}

# ----- deploy ---------------------------------------------------------------
deploy_steps() {
    if [ -f "$S_path/composer.json" ]; then task "Install PHP dependencies" composer_install || return 1; fi
    if [ -f "$S_path/package.json" ] && have npm; then task "Build front-end assets" build_assets || return 1; fi
    [ "$S_type" = laravel ] || return 0
    task "Run migrations" artisan migrate --force || return 1
    if is_server; then task "Cache configuration" artisan optimize; else task "Clear caches" artisan optimize:clear; fi
}

cmd_deploy() {
    local before after rc
    pick_site "${1:-}"
    [ -d "$S_path/.git" ] || die "$S_path is not a Git repository"
    title "Deploy $S_DOMAIN"
    if [ -n "$(DRY=false as_user "$S_path" git status --porcelain --untracked-files=no)" ]; then
        die "There are uncommitted changes in $S_path. Commit or discard them first"
    fi
    before=$(DRY=false as_user "$S_path" git rev-parse HEAD) || return 1
    task "Pull latest code" as_user "$S_path" git pull --ff-only || return 1
    after=$(DRY=false as_user "$S_path" git rev-parse HEAD)
    [ "$S_type" = laravel ] && artisan down --retry=15 >/dev/null 2>&1
    deploy_steps; rc=$?
    if [ "$rc" -ne 0 ] && [ "$before" != "$after" ]; then
        warn "Deploy failed; going back to ${before:0:8}"
        as_user "$S_path" git reset --hard "$before" >/dev/null
        [ -f "$S_path/composer.json" ] && task "Restore PHP dependencies" composer_install
        [ -f "$S_path/package.json" ] && have npm && task "Rebuild previous assets" build_assets
        [ "$S_type" = laravel ] && warn "Database migrations that already ran were not undone"
    fi
    task "Fix permissions" fix_permissions "$S_path"
    [ "$S_type" = static ] || svc reload "php$S_php-fpm"
    if [ "$S_type" = laravel ]; then
        [ "$S_worker" = on ] && artisan queue:restart >/dev/null 2>&1
        artisan up >/dev/null 2>&1 || warn "The site is still in maintenance mode; run: php artisan up"
    fi
    [ "$rc" -eq 0 ] || return "$rc"
    ok "Deployed ${after:0:8} to $S_DOMAIN"
}

# ----- Laravel queue worker and scheduler -----------------------------------
worker_unit() { echo "site-manager-$S_DOMAIN"; }
worker_on() {
    local unit user php
    unit=$(worker_unit); user=$(owner_user); php=$(command -v "$(php_bin)" || echo /usr/bin/php)
    [ "$S_type" = laravel ] || die "Workers are for Laravel sites"
    has_systemd || [ "$DRY" = true ] || die "Workers need systemd, which is not running here"
    write_file "/etc/systemd/system/$unit.service" <<UNIT || return 1
[Unit]
Description=Queue worker for $S_DOMAIN
After=network.target

[Service]
User=$user
Group=www-data
UMask=0002
WorkingDirectory=$S_path
ExecStart=$php artisan queue:work --sleep=3 --tries=3 --max-time=3600
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
    # cron ignores files with a dot in their name
    printf '* * * * * %s cd %s && %s artisan schedule:run >/dev/null 2>&1\n' "$user" "$S_path" "$php" |
        write_file "/etc/cron.d/${unit//./-}" || return 1
    run systemctl daemon-reload && run systemctl enable "$unit" && run systemctl restart "$unit" || return 1
    S_worker=on; save_site
    ok "Queue worker and scheduler are running for $S_DOMAIN"
}
worker_off() {
    local unit
    unit=$(worker_unit)
    run systemctl disable --now "$unit"
    run rm -f "/etc/systemd/system/$unit.service" "/etc/cron.d/${unit//./-}"
    run systemctl daemon-reload
    S_worker=off; save_site
    ok "Queue worker and scheduler are off for $S_DOMAIN"
}
cmd_worker() {
    pick_site "${1:-}"
    case "${2:-on}" in on) worker_on ;; off) worker_off ;; *) die "Usage: site-manager worker <domain> on|off" ;; esac
}

cmd_logs() {
    local files=() f
    pick_site "${1:-}"
    for f in "/var/log/nginx/$S_DOMAIN-error.log" "$S_path"/storage/logs/*.log; do [ -f "$f" ] && files+=("$f"); done
    [ ${#files[@]} -gt 0 ] || die "No logs yet for $S_DOMAIN"
    say "Showing logs; press Ctrl+C to stop"
    tail -n 30 -F "${files[@]}"
}

# ---------------------------------------------------------------------------
# backup and restore
# Archive layout: the site folder, .site-manager/site (its record) and
# .site-manager/database.sql (optional)
# ---------------------------------------------------------------------------
site_db_name() { # the recorded database, or the one named in a local .env
    local env="$S_path/.env"
    if [ -n "$S_db" ]; then echo "$S_db"; return; fi
    case "$(env_get "$env" DB_CONNECTION)" in mysql | mariadb) ;; *) return ;; esac
    case "$(env_get "$env" DB_HOST)" in "" | localhost | 127.0.0.1) env_get "$env" DB_DATABASE ;; *) warn "The database is on another server and is not in this backup" ;; esac
}

dump_database() { "$(db_tool dump)" --single-transaction --quick --routines --triggers -- "$1" > "$2"; }

backup_one() {
    local dest=$1 keep=$2 stage db file old
    db=$(site_db_name)
    file="$dest/${S_DOMAIN}_$(date +%Y%m%d_%H%M%S).tar.gz"
    if [ "$DRY" = true ]; then say "+ back up $S_path${db:+ and database $db} to $file"; return; fi
    [ -d "$S_path" ] || { err "Folder is missing: $S_path"; return 1; }
    [ -n "$db" ] && { db_connect || return 1; }
    mkdir -p "$dest" && stage=$(mktemp -d "$dest/.tmp.XXXXXX") || return 1
    # shellcheck disable=SC2064
    trap "rm -rf '$stage'" EXIT
    mkdir "$stage/.site-manager" && save_site && cp "$SITES_DIR/$S_DOMAIN" "$stage/.site-manager/site" || return 1
    if [ -n "$db" ]; then task "Dump database $db" dump_database "$db" "$stage/.site-manager/database.sql" || { err "No backup was made"; return 1; }; fi
    # Only top-level vendor and node_modules: views/vendor and public/vendor are yours.
    ( umask 077 && task "Archive $S_DOMAIN" archive_stage "$stage" "$file" ) || { rm -f "$file"; return 1; }
    [ ! -f "$stage/changed" ] || warn "Some files, such as logs, changed during the backup; the log lists them"
    rm -rf "$stage"; trap - EXIT
    ok "$file ($(du -h "$file" | cut -f1 | tr -d ' '))"
    if [ "$keep" -gt 0 ]; then
        # shellcheck disable=SC2012  # names are generated above
        ls -1t "$dest/${S_DOMAIN}_"*.tar.gz | tail -n "+$((keep + 1))" | while IFS= read -r old; do rm -f "$old"; done
    fi
}
# GNU tar ends with 1 when files changed while it read them, which is normal for
# the logs of a busy site, and with 2 when something is really wrong.
archive_stage() {
    local base try rc
    base=$(basename "$S_path")
    for try in 1 2; do
        LC_ALL=C tar -czf "$2" --exclude="$base/vendor" --exclude="$base/node_modules" \
            --exclude="$base/storage/framework/cache/data/*" --exclude="$base/storage/framework/views/*" \
            -C "$1" .site-manager -C "$(dirname "$S_path")" "$base" 2> "$1/messages"
        rc=$?
        cat "$1/messages"
        [ "$rc" -eq 0 ] && break
        [ "$rc" -eq 1 ] || return "$rc"
        if ! sqlite_changed "$1/messages" "$(dirname "$S_path")"; then : > "$1/changed"; break; fi
        if [ "$try" = 2 ]; then echo "A SQLite database changed during the backup, so its copy could be damaged. Try again when the site is quiet"; return 1; fi
        sleep 2
    done
    gzip -t "$2"
}
sqlite_changed() { # sqlite_changed TAR_MESSAGES DIR: is one of the changed files a SQLite database?
    local file
    while IFS= read -r file; do
        file=${file#tar: }; file=${file%%: *}
        file=${file%-wal}; file=${file%-shm}; file=${file%-journal}
        case "$file" in *.sqlite | *.sqlite3 | *.db | *.db3) return 0 ;; esac
        [ "$(head -c 15 "$2/$file" 2>/dev/null | tr -d '\0')" = "SQLite format 3" ] && return 0
    done < "$1"
    return 1
}

cmd_backup() {
    local domain="" all=false keep=0 dest=$BACKUP_DIR name rc=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --all) all=true ;; --keep) keep=${2:-}; shift ;; --to) dest=${2:-}; shift ;;
            -*) die "Unknown option for backup: $1" ;; *) domain=$1 ;;
        esac
        shift
    done
    [[ "$keep" =~ ^[0-9]+$ ]] || die "--keep needs a number"
    [ -n "$dest" ] || die "--to needs a folder"
    if [ "$all" = true ]; then
        for name in $(list_sites); do ( load_site "$name"; backup_one "$dest" "$keep" ) || rc=1; done
        return "$rc"
    fi
    pick_site "$domain"
    backup_one "$dest" "$keep"
}

# Works out where things are in archives from this version and version 3.
open_backup() { # open_backup DIR -> B_files, B_sql, B_site
    local top dir
    B_files='' B_sql='' B_site=''
    if [ -f "$1/.site-manager/site" ]; then
        B_site="$1/.site-manager/site"
        [ -f "$1/.site-manager/database.sql" ] && B_sql="$1/.site-manager/database.sql"
        B_files="$1/$(basename "$(kv_get "$B_site" path)")"
        [ -d "$B_files" ]; return
    fi
    top=$(find "$1" -mindepth 1 -maxdepth 1 -type d | head -n 1)
    [ -n "$top" ] || return 1
    [ -f "$top/db_dump.sql" ] && B_sql="$top/db_dump.sql"
    case "$top" in
        *_temp) dir=$(find "$top" -mindepth 1 -maxdepth 1 -type d | head -n 1); B_files=$dir ;;
        *) B_files=$top ;;
    esac
    [ -n "$B_files$B_sql" ]
}

restore_database() {
    local name user pass
    name=${S_db:-$(env_get "$S_path/.env" DB_DATABASE)}
    if [ -z "$name" ]; then ask "Database to restore into" ""; name=$REPLY; fi
    valid_db_name "$name" || { err "Cannot restore the database: no usable name"; return 1; }
    db_connect || return 1
    if [ -n "$(db_sql "SELECT 1 FROM information_schema.tables WHERE table_schema = '$name' LIMIT 1")" ]; then
        if [ -n "$B_site" ]; then
            confirm_typed "Database $name already has tables; they will be overwritten." "$name" || return 1
        elif ! confirm_old_backup "$name"; then
            warn "$S_path/.env still names database $name. If this is a copy of another site, change that before using it"
            return 1
        fi
    fi
    user=$(env_get "$S_path/.env" DB_USERNAME); pass=$(env_get "$S_path/.env" DB_PASSWORD)
    if [ -n "$user" ] && [ "$user" != root ] && [ -n "$pass" ]; then
        db_create "$name" "$user" "$pass" || return 1
        S_db=$name S_db_user=$user
    else
        db_sql "CREATE DATABASE IF NOT EXISTS \`$name\` CHARACTER SET utf8mb4;" || return 1
    fi
    task "Restore database $name" import_database "$name" "$B_sql"
}
import_database() { "$(db_tool client)" "$1" < "$2"; }

# Version 3 backups do not say which site they came from, so this may be the
# database of another, live site. --yes is not enough.
confirm_old_backup() {
    if [ ! -t 0 ]; then
        err "Database $1 already has tables, and this version 3 backup does not say which site it belongs to"
        hint "To overwrite them, run this in a terminal and type the name; --yes is not enough here." >&2
        return 1
    fi
    YES=false confirm_typed "Database $1 already has tables and may belong to another site; they will be overwritten." "$1"
}

# Until a copy has its own database it must have none: its .env, and Laravel's
# cached copy of it, still hold the login of the original's.
detach_database() {
    local env="$S_path/.env" was db new
    run rm -f "$S_path/bootstrap/cache/config.php" || return 1
    if [ ! -f "$env" ]; then
        [ "$S_type" = static ] || warn "There is no .env here; check that this copy's own settings do not name the original's database"
        return 0
    fi
    was=$(kv_get "$B_site" path); db=$(env_get "$env" DB_DATABASE)
    # Commented out, so env_set can fill the same lines in again.
    new=$(awk '/^[ \t]*(export[ \t]+)?(DATABASE_URL|DB_(URL|HOST|PORT|SOCKET|DATABASE|USERNAME|PASSWORD)[A-Z0-9_]*)[ \t]*=/ {
        sub(/^[ \t]*/, ""); print "# " $0; next} {print}' "$env") || return 1
    printf '%s\n' "$new" > "$env" || return 1
    [ "$(env_get "$env" DB_CONNECTION)" = sqlite ] || return 0
    case "$db" in   # a SQLite file that came along in the copy can be used
        "" | *..*) ;;
        "$was"/*) env_set "$env" DB_DATABASE "$S_path/${db#"$was"/}" ;;
        /*) ;;
        *) env_set "$env" DB_DATABASE "$db" ;;
    esac
}

cmd_restore() {
    local file="" domain="" tmp key value old="" renamed=false failed=false exists=false other scheme=http
    while [ $# -gt 0 ]; do
        case "$1" in --as) domain=${2:-}; shift ;; -*) die "Unknown option for restore: $1" ;; *) file=$1 ;; esac
        shift
    done
    if [ -z "$file" ]; then ask "Path to the backup file" ""; file=$REPLY; fi
    [ -f "$file" ] || die "Backup not found: $file"
    if [ "$DRY" = true ]; then say "+ restore $file"; return; fi
    mkdir -p "$WEB_ROOT" && tmp=$(mktemp -d "$WEB_ROOT/.restore.XXXXXX") || return 1
    # shellcheck disable=SC2064
    trap "rm -rf '$tmp'" EXIT
    case "$file" in
        *.tar.gz | *.tgz) task "Unpack backup" tar -xzf "$file" -C "$tmp" --no-same-owner ;;
        *.zip) need_tool unzip && task "Unpack backup" unzip -q "$file" -d "$tmp" ;;
        *) die "Use a .tar.gz or .zip backup" ;;
    esac || return 1
    open_backup "$tmp" || die "This does not look like a site backup"

    if [ -z "$domain" ]; then
        value=$(basename "$file" | sed -E 's/_[0-9]{8}_[0-9]{6}\..*$//; s/\.(tar\.gz|tgz|zip)$//')
        ask "Domain for the restored site" "$value"; domain=$REPLY
    fi
    need_domain "$domain"
    if other=$(name_taken "$domain" "$domain"); then die "$domain is already an alias of $other"; fi
    reset_site "$domain"
    if [ -n "$B_site" ]; then
        for key in type public php db db_user; do
            value=$(kv_get "$B_site" "$key")
            [ -n "$value" ] && printf -v "S_$key" '%s' "$value"
        done
    fi
    S_path="$WEB_ROOT/$domain"
    if site_exists "$domain"; then   # its present settings are kept
        exists=true
        for key in path aliases ssl cert key worker; do
            value=$( load_site "$domain"; key="S_$key"; printf '%s' "${!key}" )
            printf -v "S_$key" '%s' "$value"
        done
        [ -n "$S_path" ] || die "Cannot read the present settings of $domain"
        S_OWNER=$(folder_owner "$S_path")
    fi
    # A copy under another name must not take over the original's database.
    # Going back to the same folder is no copy, whatever the file is called.
    if [ -n "$B_site" ] && [ "$(kv_get "$B_site" path)" != "$S_path" ]; then
        case "$(basename "$file")" in "$domain"_*) ;; *) renamed=true S_db='' S_db_user='' ;; esac
    fi
    if [ "$exists" = false ] && [ "$renamed" = false ] && [ -n "$B_site" ]; then
        for value in $(kv_get "$B_site" aliases); do
            valid_domain "$value" || continue
            if other=$(name_taken "$value" "$domain"); then warn "Alias $value is left out: it now belongs to $other"
            else S_aliases="${S_aliases:+$S_aliases }$value"; fi
        done
        S_ssl=$(kv_get "$B_site" ssl) S_cert=$(kv_get "$B_site" cert) S_key=$(kv_get "$B_site" key)
    fi
    cert_usable || S_ssl=none S_cert='' S_key=''
    php_installed | grep -qx "$S_php" || S_php=$(php_default)

    if [ -n "$B_files" ]; then
        if [ -e "$S_path" ]; then
            if unsafe_folder "$S_path" || folder_shared "$S_path"; then die "Cannot replace $S_path"; fi
            confirm_typed "$S_path exists and will be replaced (a copy is kept)." "$domain" || die "Nothing was restored"
            old="$S_path.before-restore.$(date +%Y%m%d-%H%M%S)"
            mv "$S_path" "$old" || return 1
        fi
        if ! mv "$B_files" "$S_path"; then [ -n "$old" ] && mv "$old" "$S_path"; return 1; fi
        ok "Files restored to $S_path"
        [ -n "$old" ] && hint "The previous files are in $old"
        [ -n "$B_site" ] || detect_type "$S_path"
        if [ "$renamed" = true ]; then
            detach_database || die "Could not separate $S_path from the original's database. Do not use it before changing its .env"
        fi
    elif [ ! -d "$S_path" ]; then
        warn "This backup only has a database"
    fi
    if [ -n "$B_sql" ]; then
        if [ "$renamed" = true ]; then
            site_database && task "Restore database $S_db" import_database "$S_db" "$B_sql"
        else
            restore_database
        fi || { failed=true; warn "The database was NOT restored"; }
    fi
    if [ "$renamed" = true ] && [ -f "$S_path/.env" ] && [ -z "$(env_get "$S_path/.env" DB_DATABASE)" ]; then
        hint "The original's database settings are switched off in $S_path/.env; fill in others if this copy needs a database."
    fi
    if [ ! -d "$S_path" ]; then [ "$failed" = false ]; return; fi
    if [ -f "$S_path/composer.json" ] && [ ! -d "$S_path/vendor" ]; then
        chown -Rh "$(owner_user):www-data" "$S_path"
        task "Install PHP dependencies" composer_install || warn "Run 'composer install' in $S_path"
    fi
    task "Set permissions" fix_permissions "$S_path"
    if [ -f "$S_path/package.json" ] && have npm; then task "Build front-end assets" build_assets || warn "Assets were not built"; fi
    for value in $domain $S_aliases; do is_local_domain "$value" && hosts_add "$value"; done
    apply_site || return 1
    set_app_url
    # A running worker still uses the replaced folder. A copy must not have one:
    # it would run the original's jobs a second time.
    if [ "$S_worker" = on ]; then
        if [ "$renamed" = false ] && [ "$S_type" = laravel ]; then worker_on || warn "Start the worker with: sudo site-manager worker $domain on"
        else worker_off; fi
    fi
    [ "$S_ssl" = none ] || scheme=https
    if [ "$failed" = true ]; then err "$scheme://$domain has its files back, but not its database"
    else ok "$scheme://$domain is restored${S_aliases:+, also as $S_aliases}"; fi
    [ "$S_ssl" != none ] || hint "For HTTPS run: sudo site-manager ssl $domain"
    if [ "$renamed" = false ] && [ "$S_worker" = off ] && [ -n "$B_site" ] && [ "$(kv_get "$B_site" worker)" = on ]; then
        hint "It had a queue worker and scheduler. Start them with: sudo site-manager worker $domain on"
    fi
    [ "$failed" = false ]
}

# ---------------------------------------------------------------------------
# doctor: what is installed, what is broken, and how to fix it
# ---------------------------------------------------------------------------
PROBLEMS=0
problem() { err "$1"; hint "Fix: $2"; PROBLEMS=$((PROBLEMS + 1)); }

check_tool() { # check_tool "Name" command version-command...
    local name=$1 cmd=$2 version
    shift 2
    if ! have "$cmd"; then problem "$name is not installed" "sudo site-manager setup"; return; fi
    version=$("$@" 2>&1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -n 1)
    ok "$name ${version:-installed}"
}

open_folders() { # can other users enter Laravel's private folders?
    local sub
    for sub in storage bootstrap/cache database; do
        case "$(stat -c %a "$S_path/$sub" 2>/dev/null)" in *[1-7]) return 0 ;; esac
    done
    return 1
}

node_needed() { # does any site have front-end assets to build?
    local name
    for name in $(list_sites); do
        if ( load_site "$name"; [ -f "$S_path/package.json" ] ) 2>/dev/null; then return 0; fi
    done
    return 1
}

cmd_doctor() {
    local v name days code used mode
    title "System"
    say "$(os_release PRETTY_NAME), $(env_mode) mode, $(mem_mb) MB memory, $(swap_mb) MB swap"
    used=$(df -P / | awk 'NR == 2 {sub("%", "", $5); print $5}')
    if [ "${used:-0}" -ge 90 ]; then problem "Disk is $used% full" "free space in /var/log, $BACKUP_DIR or with: sudo apt-get clean"; else ok "Disk $used% full"; fi

    title "Software"
    check_tool Nginx nginx nginx -v
    check_tool PHP php php -v
    check_tool Composer composer env COMPOSER_ALLOW_SUPERUSER=1 composer --version --no-ansi
    if have node || node_needed; then
        check_tool Node.js node node -v
        check_tool npm npm npm -v
    else say "Node.js is not installed, and no site needs it"; fi
    if name=$(db_server); then ok "Database: $("$name" --version 2>/dev/null | sed 's/.*Ver *//' | cut -d' ' -f1)"
    else warn "No database server (fine if you use SQLite or a remote one)"; fi

    title "Services"
    svc_active nginx && ok "Nginx is running" || problem "Nginx is not running" "sudo nginx -t, then sudo systemctl start nginx"
    for v in $(php_installed); do
        svc_active "php$v-fpm" && ok "PHP $v is running" || problem "PHP $v is not running" "sudo systemctl start php$v-fpm"
    done
    if [ "$(id -u)" -eq 0 ]; then
        if have nginx; then
            if nginx -t >/dev/null 2>&1; then ok "Nginx configuration is valid"; else problem "Nginx configuration has an error" "run: sudo nginx -t"; fi
        fi
        if have ufw; then
            case "$(ufw status 2>/dev/null)" in
                *"Status: active"*) ok "Firewall is on" ;;
                *) if is_server; then warn "Firewall is off; turn it on with: sudo site-manager setup --firewall"; fi ;;
            esac
        fi
    else
        hint "Run with sudo for the full check."
    fi

    for name in $(list_sites); do
        title "$name"
        load_site "$name"
        if [ ! -d "$(site_root)" ]; then problem "Folder is missing: $(site_root)" "sudo site-manager restore <backup>"; continue; fi
        if [ "$S_type" != static ] && [ ! -S "/run/php/php$S_php-fpm.sock" ]; then
            problem "PHP $S_php is not available to this site" "sudo site-manager php $name <version>"
        fi
        if [ "$S_type" = laravel ] && [ "$(id -u)" -eq 0 ]; then
            runuser -u www-data -- test -w "$S_path/storage/logs" 2>/dev/null ||
                problem "Laravel cannot write to storage" "sudo site-manager permissions $name"
        fi
        if [ "$S_worker" = on ]; then
            svc_active "$(worker_unit)" || problem "The queue worker is not running" "sudo site-manager worker $name on"
            svc_active cron || problem "Scheduled jobs do not run, because cron is stopped" "sudo systemctl enable --now cron"
        fi
        mode=$(stat -c %a "$S_path/.env" 2>/dev/null)
        case "$mode" in *[4567]) problem "Any user on this machine can read .env" "sudo site-manager permissions $name" ;; esac
        if [ "$S_type" = laravel ] && open_folders; then
            problem "Any user on this machine can read Laravel's logs or cached settings" "sudo site-manager permissions $name"
        fi
        if [ "$S_ssl" != none ] && { [ -r "$S_cert" ] || [ "$(id -u)" -eq 0 ]; }; then
            if ! days=$(cert_days_left "$S_cert"); then problem "Certificate is missing" "sudo site-manager ssl $name"
            elif [ "$days" -lt 14 ]; then problem "Certificate has $days days left" "sudo site-manager ssl renew $name"
            else ok "Certificate has $days days left"; fi
        fi
        code=$(site_status)
        case "$code" in
            2* | 3* | 401 | 403 | 404) ok "Answers with HTTP $code" ;;
            *) problem "Answers with HTTP $code" "sudo site-manager logs $name" ;;
        esac
    done

    title "Summary"
    if [ "$PROBLEMS" -eq 0 ]; then ok "No problems found"; return 0; fi
    say "$PROBLEMS problem(s) found"
    return 1
}

# ---------------------------------------------------------------------------
# remote: run site-manager on a server over SSH, from Linux, macOS or WSL
# ---------------------------------------------------------------------------
cmd_remote() {
    local opts=() host="" args="" arg tmp file rc tty=-T start="\$S install -m 755 \$f $BIN_PATH && \$S $BIN_PATH"
    while [ $# -gt 0 ]; do
        case "$1" in
            -p | -i) [ $# -ge 2 ] || die "$1 needs a value"; opts+=("$1" "$2"); shift 2 ;;
            *) break ;;
        esac
    done
    host=${1:-}
    [[ "$host" =~ ^[A-Za-z0-9_][A-Za-z0-9_.@:-]*$ ]] || die "Usage: site-manager remote [-p port] [-i key] user@host [command...]"
    shift
    have ssh || die "ssh is not installed"
    for arg in "$@"; do
        args="$args $(printf '%q' "$arg")"
        # A dry run must not install anything there either.
        [ "$arg" = --dry-run ] && start="\$S bash \$f"
    done
    if [ "$DRY" = true ]; then say "+ copy this program to $host and run: site-manager$args"; return; fi

    tmp=$(mktemp -d "/tmp/sm.XXXXXX") || return 1   # short path: sockets have a length limit
    # shellcheck disable=SC2064
    trap "rm -rf '$tmp'" EXIT
    # One shared connection, so a password is asked for only once.
    opts+=(-o ControlMaster=auto -o "ControlPath=$tmp/s" -o ControlPersist=30)
    title "$host"
    file=$(ssh "${opts[@]}" "$host" 'umask 077; f=$(mktemp) && cat > "$f" && echo "$f"' < "$SELF") || die "Cannot connect to $host"
    [[ "$file" =~ ^/[A-Za-z0-9/._-]+$ ]] || die "Unexpected answer from $host"
    ok "Copied site-manager $VERSION to $host"
    [ -t 0 ] && tty=-t
    ssh "$tty" "${opts[@]}" "$host" "f=$file; trap 'rm -f $file' EXIT; S=; [ \"\$(id -u)\" = 0 ] || S=sudo; $start$args"
    rc=$?
    ssh "${opts[@]}" -O exit "$host" 2>/dev/null
    return "$rc"
}

cmd_self_update() {
    local tmp new
    tmp=$(mktemp) || return 1
    # shellcheck disable=SC2064
    trap "rm -f '$tmp'" EXIT
    curl -fsSL -m 60 -o "$tmp" "https://github.com/$REPO/releases/latest/download/site-manager.sh" || die "Download failed"
    new=$(sed -nE 's/^VERSION="([0-9.]+)"$/\1/p' "$tmp" | head -n 1)
    if [ -z "$new" ] || ! bash -n "$tmp"; then die "The latest release cannot be used to update"; fi
    if version_ge "$VERSION" "$new"; then ok "Already up to date ($VERSION)"; return 0; fi
    confirm "Update from $VERSION to $new?" y || return 0
    run install -m 755 "$tmp" "$BIN_PATH" && ok "Updated to $new"
}

# ---------------------------------------------------------------------------
# main: help, menu, command dispatch
# ---------------------------------------------------------------------------
usage() {
    cat <<HELP
site-manager $VERSION - set up a web server and run PHP and Laravel sites on it

Usage: site-manager [command] [options]      (no command opens the menu)

Server
  setup                     Install Nginx, PHP, a database, Node.js and Composer
      --env server|local  --php 8.4  --db mariadb|mysql|none  --node 24|none
      --user NAME  --firewall | --no-firewall
  doctor                    Check the server and every site, with fixes
  remote user@host CMD      Run any command on another server over SSH
  self-update               Update site-manager

Sites
  new [domain]              Add a site, from one of:
      --laravel | --git URL | --copy DIR | --link DIR | --empty
      --php 8.4  --alias www.example.com  --folder NAME
      --db | --no-db  --ssl | --no-ssl  --email you@example.com  --migrate
  list                      Show all sites
  deploy <domain>           Pull, build and migrate; goes back if it fails
  php <domain> [version]    Change a site's PHP version (php install 8.3 adds one)
  ssl <domain>              Turn on HTTPS (also: ssl off | renew | status)
  worker <domain> on|off    Laravel queue worker and scheduler
  permissions <domain>      Repair file permissions
  logs <domain>             Follow a site's logs
  delete <domain>           Remove a site (--files, --drop-db to remove those too)

Backups
  backup <domain> | --all   Save files and database (--keep 7, --to DIR)
  restore <file>            Restore a backup (--as other-domain)

Everywhere: --yes accepts defaults without asking; --dry-run only shows changes
HELP
}

menu_do() { # each action runs in a subshell, so an error returns to the menu
    ( "$@" )
    printf '\n  %sPress Enter to continue%s ' "$DIM" "$NC"
    read -r _ || exit 0
}
site_menu() {
    local name
    name=$( pick_site >&2; echo "$S_DOMAIN" ) || return
    [ -n "$name" ] || return
    while site_exists "$name"; do
        choose "$name" 1 "deploy|Deploy latest code" "ssl|Turn HTTPS on" "ssl off|Turn HTTPS off" "php|Change PHP version" \
            "permissions|Repair permissions" "backup|Back up" "worker on|Start queue worker and scheduler" \
            "worker off|Stop queue worker and scheduler" "logs|Follow logs" "delete|Delete" "back|Back"
        case "$REPLY" in
            back) return ;;
            "ssl off") menu_do cmd_ssl off "$name" ;;
            "worker on") menu_do cmd_worker "$name" on ;;
            "worker off") menu_do cmd_worker "$name" off ;;
            *) menu_do "cmd_$REPLY" "$name" ;;
        esac
    done
}
menu() {
    interactive || { usage; return; }
    while true; do
        title "site-manager $VERSION - $(hostname) ($(env_mode))"
        choose "What would you like to do?" 1 "new|Add a site" "site|Manage a site" "list|List sites" \
            "doctor|Check everything" "backup|Back up all sites" "restore|Restore a backup" \
            "setup|Set up or repair this server" "quit|Quit"
        case "$REPLY" in
            quit) return 0 ;;
            site) site_menu ;;
            backup) menu_do cmd_backup --all ;;
            *) menu_do "cmd_$REPLY" ;;
        esac
    done
}

need_root() {
    [ "$(id -u)" -eq 0 ] || [ "$DRY" = true ] && return 0
    have sudo || die "Run this as root"
    exec sudo bash "$SELF" "$@"
}

main() {
    local args=() arg cmd original=("$@")
    SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")
    while true; do   # options before the command
        case "${1:-}" in -y | --yes) YES=true ;; --dry-run) DRY=true ;; *) break ;; esac
        shift
    done
    # Options after `remote` belong to the other server.
    if [ "${1:-}" = remote ]; then
        shift
        [ "$YES" = true ] && [ $# -gt 0 ] && set -- "$@" --yes
        cmd_remote "$@"; return
    fi
    for arg in "$@"; do
        case "$arg" in
            -y | --yes) YES=true ;;
            --dry-run) DRY=true ;;
            -h | --help) usage; return 0 ;;
            *) args+=("$arg") ;;
        esac
    done
    set -- ${args[@]+"${args[@]}"}
    cmd=${1:-menu}
    [ $# -gt 0 ] && shift
    case "$cmd" in   # names used by version 3
        check) cmd=doctor ;;
        fix-permissions) cmd=permissions ;;
        remove-ssl) cmd=ssl; set -- off "$@" ;;
        update-ssl) cmd=ssl; set -- renew "$@" ;;
        check-ssl) cmd=ssl; set -- status ;;
        configure) die "Now part of 'new': site-manager new <domain> --link /path/to/folder" ;;
    esac
    case "$cmd" in
        help) usage; return 0 ;;
        version | --version | -v) echo "site-manager $VERSION"; return 0 ;;
        doctor) cmd_doctor; return ;;
        menu | setup | new | list | delete | php | ssl | permissions | deploy | worker | logs | backup | restore | self-update) ;;
        *) err "Unknown command: $cmd"; hint "See: site-manager help" >&2; return 2 ;;
    esac
    need_root ${original[@]+"${original[@]}"}
    if [ "$cmd" = menu ]; then start_log menu; menu; return; fi
    start_log "$cmd"
    "cmd_${cmd//-/_}" "$@"
}

# Tests source this file without running it.
if [ "${SM_LIB:-}" != 1 ]; then main "$@"; exit $?; fi
