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
