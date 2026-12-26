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
