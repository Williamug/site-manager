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
