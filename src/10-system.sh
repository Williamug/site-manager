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
