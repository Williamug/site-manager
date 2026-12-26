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
