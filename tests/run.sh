#!/bin/bash
# Tests for site-manager: ./tests/run.sh
# They work in a temporary folder, with system commands replaced by stand-ins,
# so nothing is installed or changed. They do not prove that real packages
# install; that needs a real Debian or Ubuntu machine.
cd "$(dirname "$0")/.." || exit 1
./build.sh --check || exit 1

T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
export SM_LIB=1 SM_WEB_ROOT="$T/www" SM_NGINX_DIR="$T/nginx" SM_CONFIG_DIR="$T/etc" SM_STATE_DIR="$T/state" \
    SM_BACKUP_DIR="$T/backups" SM_LOG_DIR="$T/log" SM_SSL_DIR="$T/ssl" SM_LE_DIR="$T/le" SM_HOSTS_FILE="$T/hosts"
. ./site-manager.sh
SELF="$PWD/site-manager.sh"

# ----- stand-ins -----
NGINX_OK=0
nginx() { case "$1" in -v) echo "nginx version: nginx/${NGINX_V:-1.24.0}" >&2 ;; -t) return "$NGINX_OK" ;; esac; }
svc() { echo "svc $*" >> "$T/calls"; }
chown() { :; }
getent() { echo "u:x:1:1::$T/home:/bin/bash"; }
runuser() { shift 3; "$@"; }
as_user() { local d=$1; shift; [ "$DRY" = true ] && return 0; ( cd "$d" && "$@" ); }
apt_get() { echo "apt $*" >> "$T/calls"; }
php_installed() { printf '8.3\n8.4\n'; }
db_server() { echo /usr/sbin/mariadbd; }
db_connect() { return 0; }
db_sql() { printf '%s\n' "$1" >> "$T/sql"; }
dump_database() { echo "-- dump of $1" > "$2"; }
import_database() { echo "import $1 $(cat "$2")" >> "$T/calls"; }
wait_until_live() { :; }
composer_install() { :; }
artisan() { :; }
curl() { return 1; }
is_server() { [ "${MODE:-server}" = server ]; }
git() { # the example address is served from a local repository
    local a=("$@") i
    for i in "${!a[@]}"; do [ "${a[$i]}" = https://example.com/up.git ] && a[$i]="$T/up"; done
    command git "${a[@]}"
}

PASS=0 FAIL=0
t() {
    local name=$1; shift
    if ( "$@" ) > "$T/out" 2>&1 < /dev/null; then PASS=$((PASS + 1)); printf 'ok    %s\n' "$name"
    else FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$name"; sed 's/^/      /' "$T/out"; fi
}
no() { ! "$@"; }
fresh() {
    rm -rf "${T:?}"/{www,nginx,etc,state,backups,ssl,home,code,x,calls,sql}
    mkdir -p "$T"/{www,nginx/sites-available,nginx/sites-enabled,etc/sites,state,home}
    printf '127.0.0.1 localhost\n' > "$T/hosts"; : > "$T/calls"; : > "$T/sql"
}
laravel() {
    mkdir -p "$1"/{public,storage/logs,bootstrap/cache,database,vendor/bin,resources/views/vendor/mail}
    echo '<?php' > "$1/artisan"; echo '{}' > "$1/composer.json"; echo '<?php' > "$1/public/index.php"
    echo 'echo' > "$1/vendor/bin/tool"; chmod 755 "$1/vendor/bin/tool"
    echo view > "$1/resources/views/vendor/mail/a.php"
    printf 'APP_KEY=x\nDB_CONNECTION=mysql\nDB_DATABASE=shop\n' > "$1/.env"
}
mode() { command stat -c %a "$1" 2>/dev/null || command stat -f %Lp "$1"; }
vhost() { cat "$T/nginx/sites-available/$1"; }
empty_site() { cmd_new "$1" --empty --no-ssl --no-db; }

# ----- names and files -----
good_names() { valid_domain a.test && valid_domain www.my-app.co.ug && valid_domain localhost; }
t "accepts normal domains" good_names
bad_names() { local d; for d in "" ../x "a b" "a;b" -a.com a..b a/b 'x$y'; do if valid_domain "$d"; then echo "accepted: $d"; return 1; fi; done; }
t "rejects unsafe domains" bad_names
hosts_edit() {
    printf '127.0.0.1 localhost\n127.0.0.1 app.test\n127.0.0.1 myapp.test\n127.0.0.1 x.test app.test\n10.0.0.1 app.test\n' > "$T/hosts"
    hosts_remove app.test; cat "$T/hosts"
    [ "$(cat "$T/hosts")" = $'127.0.0.1 localhost\n127.0.0.1 myapp.test\n127.0.0.1 x.test\n10.0.0.1 app.test' ]
}
t "removing app.test keeps myapp.test in hosts" hosts_edit
hosts_new() { fresh; hosts_add myapp.test; hosts_add app.test; hosts_add app.test; [ "$(grep -c test "$T/hosts")" = 2 ]; }
t "app.test is added even when myapp.test exists" hosts_new
env_edit() {
    printf 'A=1\n# DB_HOST=x\nAPP_URL="http://a"\n' > "$T/e"; env_set "$T/e" DB_HOST 'l&o\c'; env_set "$T/e" NEW v; cat "$T/e"
    [ "$(cat "$T/e")" = $'A=1\nDB_HOST=l&o\\c\nAPP_URL="http://a"\nNEW=v' ] && [ "$(env_get "$T/e" APP_URL)" = http://a ]
}
t ".env values are set in place" env_edit
quoting() { local got want; got=$(sql_quote "a'b\\c"); want="'a''b\\\\c'"; echo "got $got want $want"; [ "$got" = "$want" ]; }
t "SQL values are quoted" quoting
ports() { sshd() { echo "port 2222"; }; ss() { :; }; SSH_CONNECTION="1.1.1.1 5 2.2.2.2 2200"; [ "$(ssh_ports)" = $'2200\n2222' ]; }
t "the firewall learns custom SSH ports" ports

# ----- sites -----
new_empty() { fresh; empty_site app.test && [ -f "$T/www/app.test/index.html" ] && hosts_has app.test &&
    vhost app.test | grep -q "root $T/www/app.test;" && [ -L "$T/nginx/sites-enabled/app.test" ]; }
t "a new site is created" new_empty
public_hosts() { fresh; empty_site shop.com && no hosts_has shop.com; }
t "a public site is not put in hosts on a server" public_hosts
bad_folder() { local f; fresh; for f in .. . a/b .x; do ( cmd_new a.test --empty --folder "$f" ) && return 1; done; return 0; }
t "folders outside the web root are refused" bad_folder
taken() {
    fresh; cmd_new a.test --empty --alias www.a.test --no-ssl --no-db || return 1
    ( cmd_new b.test --empty --alias a.test --no-ssl --no-db ) && return 1
    ( cmd_new b.test --empty --alias www.a.test --no-ssl --no-db ) && return 1
    ( cmd_new www.a.test --empty --no-ssl --no-db ) && return 1
    [ ! -e "$T/www/b.test" ] && [ "$(list_sites)" = a.test ] || return 1
    cmd_new b.test --empty --alias c.test --alias c.test --alias b.test --no-ssl --no-db && load_site b.test && [ "$S_aliases" = c.test ]
}
t "a name used by another site is refused" taken
keeps() { fresh; mkdir -p "$T/www/a.test"; echo mine > "$T/www/a.test/index.php"; ( empty_site a.test ); [ "$(cat "$T/www/a.test/index.php")" = mine ]; }
t "an existing folder is never overwritten" keeps
linked() { fresh; laravel "$T/code/shop"; cmd_new shop.com --link "$T/code/shop" --php 8.3 --no-ssl --no-db && load_site shop.com &&
    [ "$S_type/$S_public/$S_php" = laravel/public/8.3 ] && vhost shop.com | grep -q 'php8.3-fpm.sock' && grep -q 'APP_URL=http://shop.com' "$T/code/shop/.env"; }
t "linking a Laravel project detects it" linked
link_migrate() {
    artisan() { echo "artisan $*" >> "$T/calls"; }
    fresh; laravel "$T/code/s"; YES=true; cmd_new s.test --link "$T/code/s" --no-ssl --no-db && no grep -q migrate "$T/calls" || return 1
    fresh; laravel "$T/code/s"; cmd_new s.test --link "$T/code/s" --no-ssl --no-db --migrate && grep -q 'artisan migrate' "$T/calls" || return 1
    fresh; laravel "$T/code/s"; cmd_new s.test --link "$T/code/s" --no-ssl --db && grep -q 'artisan migrate' "$T/calls" || return 1
    fresh; composer() { laravel .; }; cmd_new s.test --laravel --no-ssl --no-db && grep -q 'artisan migrate' "$T/calls"
}
t "a linked project's own database is not migrated unasked" link_migrate
link_env() {
    fresh; laravel "$T/code/s"; cp "$T/code/s/.env" "$T/x"; YES=true; cmd_new s.test --link "$T/code/s" --no-ssl || return 1
    grep -q '^DB_DATABASE=shop$' "$T/code/s/.env" && [ ! -s "$T/sql" ] || return 1
    fresh; laravel "$T/code/s"; mv "$T/code/s/.env" "$T/code/s/.env.example"; cmd_new s.test --link "$T/code/s" --no-ssl && grep -q '^DB_DATABASE=s_test$' "$T/code/s/.env"
}
t "a linked project keeps its own database settings" link_env
php_site() { fresh; laravel "$T/www/l"; mkdir -p "$T/www/l/vendor/composer"; echo '{}' > "$T/www/l/vendor/composer/installed.json"
    cmd_new l.test --link "$T/www/l" --php 8.4 --no-ssl --no-db > /dev/null; composer() { :; }; }
php_refused() {
    php_site
    check() { [ "$1" = 8.4 ] && return; echo "ext-dom 1 success"; echo "php   8.3.1   x/y requires php (>=8.4)   failed   "; return 1; }
    php8.3() { check 8.3; }; php8.4() { check 8.4; }
    ( cmd_php l.test 8.3 ) > "$T/x" 2>&1 && return 1
    cat "$T/x"; grep -q 'php 8.3.1 x/y requires' "$T/x" && no grep -q ext-dom "$T/x" && vhost l.test | grep -q php8.4-fpm || return 1
    # already broken on the present version: allowed
    check() { echo "php 8 x failed"; return 1; }
    cmd_php l.test 8.3 && vhost l.test | grep -q php8.3-fpm
}
t "a PHP version the packages do not support is refused" php_refused
php_undone() {
    php_site; php_supported() { return 0; }
    site_status() { case "$S_php" in 8.3) echo 500 ;; *) echo 200 ;; esac; }
    cmd_php l.test 8.3 && return 1
    vhost l.test | grep -q php8.4-fpm && load_site l.test && [ "$S_php" = 8.4 ]
}
t "a PHP version that breaks the site is undone" php_undone
php_changed() { php_site; php_supported() { return 0; }; site_status() { echo 200; }; cmd_php l.test 8.3 && load_site l.test && [ "$S_php" = 8.3 ]; }
t "a PHP version that works is kept" php_changed
rollback() {
    local was
    fresh; empty_site a.test; was=$(vhost a.test); load_site a.test; S_php=8.3; NGINX_OK=1
    apply_site && return 1
    [ "$(vhost a.test)" = "$was" ] && load_site a.test && [ "$S_php" = 8.4 ]
}
t "a rejected nginx config is rolled back" rollback
perms() { fresh; laravel "$T/www/l"; fix_permissions "$T/www/l" && [ "$(mode "$T/www/l/.env")" = 640 ] &&
    [ -x "$T/www/l/vendor/bin/tool" ] && [ ! -x "$T/www/l/public/index.php" ] && [[ "$(mode "$T/www/l/storage/logs")" == *770 ]] && [ "$(mode "$T/www/l/public")" = 755 ]; }
t "storage is writable, .env private, programs executable" perms
private() {
    fresh; laravel "$T/www/l"; echo secret > "$T/www/l/bootstrap/cache/config.php"; S_path="$T/www/l"
    stat() { mode "$3"; }   # doctor uses the Linux form, which macOS lacks
    chmod -R a+rX "$T/www/l"; open_folders || return 1
    fix_permissions "$T/www/l"; [ "$(mode "$T/www/l/bootstrap/cache/config.php")" = 660 ] && no open_folders
}
t "Laravel's cached settings are private, and doctor checks it" private
new_laravel() {
    fresh; MODE=$1; composer() { laravel .; printf 'APP_KEY=x\nAPP_ENV=local\nAPP_DEBUG=true\n' > .env; }
    cmd_new l.test --laravel --no-ssl --no-db && cat "$T/www/l.test/.env" && [ "$(env_get "$T/www/l.test/.env" APP_DEBUG)" = "$2" ]
}
t "new Laravel sites on a server have debug mode off" new_laravel server false
t "new Laravel sites on a computer keep debug mode on" new_laravel local true
new_db() { fresh; laravel "$T/code/s"; cmd_new s.test --link "$T/code/s" --db --no-ssl && grep -q 'CREATE DATABASE IF NOT EXISTS `s_test`' "$T/sql" &&
    grep -q '^DB_DATABASE=s_test' "$T/code/s/.env" && load_site s.test && [ "$S_db" = s_test ]; }
# SHOW DATABASES must come back empty here, which the stand-in does.
t "--db creates a database and fills in .env" new_db
old_site() {
    fresh; laravel "$T/www/old"
    printf 'server {\n  listen 80;\n  server_name old.com www.old.com;\n  root %s/public;\n  fastcgi_pass unix:/var/run/php/php8.3-fpm.sock;\n  ssl_certificate /etc/letsencrypt/live/old.com/fullchain.pem; # x\n}\n' "$T/www/old" > "$T/nginx/sites-available/old.com"
    load_site old.com; echo "$S_path|$S_public|$S_php|$S_type|$S_ssl|$S_aliases"
    [ "$S_path|$S_public|$S_php|$S_type|$S_ssl|$S_aliases" = "$T/www/old|public|8.3|laravel|letsencrypt|www.old.com" ]
}
t "sites from version 3 are understood" old_site
old_files() { fresh; touch "$T/nginx/sites-available/"{a.test,a.test.backup.20250101_000000,default}; [ "$(list_sites)" = a.test ]; }
t "old nginx backup files are not listed as sites" old_files

owners() { # accounts: root 0, www-data 33, deploy 1000, alice 1001
    id() { case "$*" in *root) echo 0 ;; *www-data) echo 33 ;; *deploy) echo 1000 ;; *alice) echo 1001 ;; -un) echo root ;; *) return 1 ;; esac; }
    ls() { if [ "$1" = -ldL ]; then echo "drwxr-xr-x 2 $FOLDER www-data 64 Jan 1 00:00 x"; else command ls "$@"; fi; }
    fresh; conf_set site_user deploy
    reset_site a.test; S_path="$T/www"; save_site
}
owner_kept() {
    owners; local case_ want
    for case_ in alice:alice deploy:deploy root:deploy www-data:deploy 1234:deploy; do
        FOLDER=${case_%:*} want=${case_#*:}; SUDO_USER=bob; load_site a.test
        [ "$(owner_user)" = "$want" ] || { echo "folder of $FOLDER: got $(owner_user), want $want"; return 1; }
    done
}
t "a site keeps its owner whoever runs sudo" owner_kept
owner_new() { owners; FOLDER=alice; SUDO_USER=bob; load_site a.test; reset_site new.test; [ "$(owner_user)" = deploy ] || return 1
    rm "$T/etc/config"; [ "$(owner_user)" = bob ]; }
t "new sites belong to the configured owner" owner_new

# ----- deleting -----
del() { fresh; empty_site a.test; YES=true; cmd_delete a.test "$@"; }
del_keep() { del && [ -d "$T/www/a.test" ] && no site_exists a.test; }
t "delete keeps files unless asked" del_keep
del_files() { del --files && [ ! -e "$T/www/a.test" ]; }
t "delete --files removes them" del_files
del_unsure() { fresh; empty_site a.test; ( cmd_delete a.test --files ); [ -d "$T/www/a.test" ] && site_exists a.test; }
t "delete needs confirmation" del_unsure
root_safe() { fresh; mkdir -p "$T/www/other"; reset_site bad.test; S_path="$T/www"; save_site; YES=true; cmd_delete bad.test --files; [ -d "$T/www/other" ]; }
t "the whole web root can never be deleted" root_safe
system_folders() {
    local d; fresh
    for d in / /etc /usr /usr/bin /usr/local /usr/share /bin /var/lib /var/log; do
        # On macOS some of these are links into /private, which is not a Linux path.
        case "$(cd "$d" 2>/dev/null && pwd -P)" in "" | /private/*) continue ;; esac
        if ! unsafe_folder "$d"; then echo "allowed: $d"; return 1; fi
    done
    ln -s /usr/bin "$T/www/link"
    if ! unsafe_folder "$T/www/link"; then echo "allowed a link to /usr/bin"; return 1; fi
    ( fix_permissions() { :; }; cmd_permissions /usr/bin ) && return 1
    return 0
}
t "system folders are never treated as sites" system_folders
project_folders() { fresh; mkdir -p "$T/code/app" "$T/www/a.test/public"; no unsafe_folder "$T/code/app" && no unsafe_folder "$T/www/a.test" &&
    WEB_ROOT=/usr/share && no unsafe_folder /usr/share/man; }
t "project folders, and sites in any web root, are allowed" project_folders
shared() { fresh; empty_site a.test; cmd_new b.test --link "$T/www/a.test" --no-ssl --no-db; YES=true; cmd_delete a.test --files; [ -d "$T/www/a.test" ]; }
t "a folder used by another site is kept" shared

# ----- certificates -----
ssl_local() { fresh; cmd_new a.test --empty --ssl --no-db --alias api.a.test && openssl verify -CAfile "$T/ssl/ca.crt" "$T/ssl/a.test.crt" &&
    openssl x509 -in "$T/ssl/a.test.crt" -noout -text | grep -q 'DNS:api.a.test' && vhost a.test | grep -q 'listen 443 ssl http2' && [ "$(mode "$T/ssl/ca.key")" = 600 ]; }
t "a local certificate is signed by the local authority" ssl_local
http2() { NGINX_V=1.27.1; reset_site a.test; S_ssl=self; render_vhost > "$T/v"; grep -q 'http2 on;' "$T/v" && no grep -q 'ssl http2' "$T/v"; }
t "newer nginx gets the new http2 setting" http2
ssl_removed() { ssl_local && cmd_ssl off a.test && no grep -q 443 "$T/nginx/sites-available/a.test" && [ ! -e "$T/ssl/a.test.key" ]; }
t "HTTPS can be turned off" ssl_removed
live() {
    fresh; reset_site a.test; S_ssl=self S_cert="$T/ssl/a.test.crt"
    CONFIG_ID=new; curl() { cat "$T/id"; }
    echo old > "$T/id"; if S_ssl=none site_is_live; then echo "live with the old settings"; return 1; fi
    echo new > "$T/id"
    timeout() { shift; "$@"; }
    openssl() { if [ "$1" = s_client ]; then cat "$T/served" 2>/dev/null; else command openssl "$@"; fi; }
    local_certificate || return 1
    rm -f "$T/served"; if site_is_live; then echo "live with nothing on port 443"; return 1; fi
    cp "$S_cert" "$T/served"; site_is_live || return 1
    local_certificate; if site_is_live; then echo "live with the old certificate"; return 1; fi
    S_ssl=none; site_is_live
}
t "a site is ready only when nginx uses its new settings and certificate" live
config_id() {
    local first; fresh; empty_site a.test; first=$CONFIG_ID; vhost a.test | grep -qF "return 200 \"$first\";" || return 1
    load_site a.test; apply_site; [ "$CONFIG_ID" != "$first" ] && vhost a.test | grep -qF "return 200 \"$CONFIG_ID\";"
}
t "every nginx configuration has its own id" config_id
dev_names() { no is_local_domain x.dev && MODE=local && is_local_domain x.dev; }
t ".dev is public on a server, local on a computer" dev_names
unreachable() { fresh; certbot() { return 1; }; cmd_new shop.com --empty --no-db --ssl; vhost shop.com | grep -q 'listen 80' && no grep -q 443 "$T/nginx/sites-available/shop.com"; }
t "a failed certificate leaves the site on HTTP" unreachable

# ----- backups -----
bk() { fresh; laravel "$T/www/shop.test"; mkdir -p "$T/www/shop.test/storage/app/public"; ln -s ../storage/app/public "$T/www/shop.test/public/storage"
    cmd_new shop.test --link "$T/www/shop.test" --no-ssl --no-db && cmd_backup shop.test && F=$(ls "$T"/backups/*.tar.gz); }
roundtrip() { bk || return 1; rm -rf "$T/www/shop.test"; cmd_restore "$F" --as shop.test && grep -q 'import shop -- dump of shop' "$T/calls" &&
    [ -f "$T/www/shop.test/resources/views/vendor/mail/a.php" ] && [ ! -e "$T/www/shop.test/vendor" ] && [ -L "$T/www/shop.test/public/storage" ]; }
t "backup and restore bring back files and database" roundtrip
bk_private() { bk && [ "$(mode "$F")" = 600 ]; }
t "backups are private" bk_private
bk_fail() { dump_database() { return 1; }; ( bk ) && return 1; [ -z "$(ls "$T/backups")" ]; }
t "a failed database dump fails the backup" bk_fail
busy() { # busy STATUS FILE: tar makes the archive, then reports that FILE changed
    BUSY=$1 BUSY_FILE=$2
    tar() { command tar "$@" || return; [ "$1" = -czf ] || return 0; echo x >> "$T/tries"
        echo "tar: $BUSY_FILE: file changed as we read it" >&2; return "$BUSY"; }
    sleep() { :; }; rm -f "$T/tries"; bk
}
bk_busy() { busy 1 shop.test/storage/logs/laravel.log && command tar -tzf "$F" | grep -q artisan && [ "$(wc -l < "$T/tries")" -eq 1 ]; }
t "a log that changes during a backup does not fail it" bk_busy
bk_sqlite() { ( busy 1 shop.test/database/database.sqlite-wal ) && return 1; [ -z "$(ls "$T/backups")" ] && [ "$(wc -l < "$T/tries")" -eq 2 ]; }
t "a SQLite database that keeps changing fails the backup" bk_sqlite
bk_error() { ( busy 2 shop.test/x ) && return 1; [ -z "$(ls "$T/backups")" ]; }
t "a real tar error fails the backup" bk_error
sqlite_header() { mkdir -p "$T/x"; printf 'SQLite format 3\0rest' > "$T/x/data"; echo 'tar: data: file changed as we read it' > "$T/m"
    sqlite_changed "$T/m" "$T/x" || return 1; echo text > "$T/x/data"; no sqlite_changed "$T/m" "$T/x"; }
t "SQLite databases are recognised without a file ending" sqlite_header
copy_as() { bk && cmd_restore "$F" --as copy.test && grep -q 'import copy_test' "$T/calls" && no grep -q 'import shop ' "$T/calls" && [ -d "$T/www/shop.test" ]; }
t "restoring under a new name uses its own database" copy_as
copy_env() { # copy_env ENV_TEXT: back up shop.test with this .env and a cached config, restore it as copy.test
    bk || return 1
    printf "$1" > "$T/www/shop.test/.env"; echo 'original password' > "$T/www/shop.test/bootstrap/cache/config.php"
    rm -f "$T"/backups/*; cmd_backup shop.test || return 1
    cmd_restore "$T"/backups/shop.test_*.tar.gz --as copy.test; RC=$?
    E="$T/www/copy.test/.env"; cat "$E"
    [ ! -e "$T/www/copy.test/bootstrap/cache/config.php" ] && [ -e "$T/www/shop.test/bootstrap/cache/config.php" ]
}
copy_no_db() {
    db_create() { return 1; }
    copy_env 'DB_CONNECTION=mysql\nDB_URL=mysql://u:p@localhost/shop\nDB_HOST=localhost\nDB_DATABASE=shop\nDB_USERNAME=u\nDB_PASSWORD=p\nDB_PREFIX=x_\n' &&
        [ "$RC" -ne 0 ] && no grep -qE '^DB_(URL|HOST|DATABASE|USERNAME|PASSWORD)=' "$E" && grep -q '^DB_PREFIX=x_' "$E"
}
t "a copy whose database fails does not use the original's" copy_no_db
copy_remote() { copy_env 'DB_CONNECTION=pgsql\n export DB_HOST=db.example.com\nDATABASE_URL=x\nDB_DATABASE=shop\n' &&
    [ "$RC" -eq 0 ] && no grep -qE '^ *(export )?(DB_HOST|DATABASE_URL|DB_DATABASE)=' "$E"; }
t "a copy of a site with a remote database is disconnected from it" copy_remote
copy_ok() { copy_env 'DB_CONNECTION=mysql\nDB_URL=x\nDB_HOST=localhost\nDB_DATABASE=shop\nDB_PASSWORD=p\n' && [ "$RC" -eq 0 ] &&
    grep -q '^DB_DATABASE=copy_test$' "$E" && no grep -qE '^DB_URL=|^DB_PASSWORD=p$' "$E"; }
t "a copy gets the settings of its own database" copy_ok
copy_sqlite() {
    copy_env "DB_CONNECTION=sqlite\nDB_DATABASE=$T/www/shop.test/database/my.sqlite\n" && grep -qx "DB_DATABASE=$T/www/copy.test/database/my.sqlite" "$E" || return 1
    copy_env "DB_CONNECTION=sqlite\nDB_DATABASE=/srv/shared.sqlite\n" && no grep -q '^DB_DATABASE=' "$E"
}
t "a copy uses its own SQLite file, never the original's" copy_sqlite
renamed_file() { bk && mv "$F" "$T/backups/mine.tar.gz" && YES=true && cmd_restore "$T/backups/mine.tar.gz" --as shop.test &&
    grep -q '^DB_DATABASE=shop$' "$T/www/shop.test/.env" && grep -q 'import shop ' "$T/calls"; }
t "a renamed backup file still restores its own site" renamed_file
worker_stubs() {
    worker_on() { echo "worker on $S_DOMAIN" >> "$T/calls"; S_worker=on; save_site; }
    worker_off() { echo "worker off $S_DOMAIN" >> "$T/calls"; S_worker=off; save_site; }
    YES=true
}
worker_kept() { worker_stubs; bk && load_site shop.test && worker_on && : > "$T/calls" && cmd_restore "$F" --as shop.test &&
    grep -q 'worker on shop.test' "$T/calls" && load_site shop.test && [ "$S_worker" = on ]; }
t "restoring over a site restarts its worker" worker_kept
worker_copy() {
    worker_stubs; bk && load_site shop.test && worker_on && rm -f "$F" && cmd_backup shop.test && : > "$T/calls" || return 1
    cmd_restore "$T"/backups/shop.test_*.tar.gz --as copy.test && no grep -q 'worker on' "$T/calls" && load_site copy.test && [ "$S_worker" = off ] || return 1
    worker_on; db_sql() { :; }; cmd_restore "$T"/backups/shop.test_*.tar.gz --as copy.test && grep -q 'worker off copy.test' "$T/calls" && load_site copy.test && [ "$S_worker" = off ]
}
t "a copy never gets a worker" worker_copy
bk_named() { bk || return 1; load_site shop.test; S_aliases="www.shop.test api.shop.test"; save_site; ssl_on > /dev/null 2>&1; S_worker=on; save_site
    rm -f "$F"; cmd_backup shop.test && F=$(ls "$T"/backups/*.tar.gz); }
gone() { rm -rf "$T/www/shop.test" "$T/etc/sites/shop.test" "$T/nginx/sites-available/shop.test"; }
back_names() {
    bk_named; gone; cmd_restore "$F" --as shop.test > "$T/x" 2>&1; cat "$T/x"; load_site shop.test
    [ "$S_aliases/$S_ssl/$S_worker" = "www.shop.test api.shop.test/self/off" ] && vhost shop.test | grep -q 'listen 443' &&
        grep -q 'worker shop.test on' "$T/x" && hosts_has api.shop.test && grep -q 'APP_URL=https://shop.test' "$T/www/shop.test/.env"
}
t "restore brings back aliases and a certificate that is still here" back_names
back_no_cert() { bk_named; gone; rm "$T/ssl/shop.test.key"; cmd_restore "$F" --as shop.test && load_site shop.test && [ "$S_ssl$S_cert" = none ] && no grep -q 443 "$T/nginx/sites-available/shop.test"; }
t "restore goes back to HTTP when the certificate is gone" back_no_cert
back_taken() { bk_named; gone; empty_site api.shop.test; cmd_restore "$F" --as shop.test && load_site shop.test && [ "$S_aliases/$S_ssl" = "www.shop.test/self" ]; }
t "restore leaves out an alias that another site uses" back_taken
back_live() {
    worker_stubs; bk_named; load_site shop.test; S_aliases=new.shop.test; save_site; ssl_on > /dev/null 2>&1
    cmd_restore "$F" --as shop.test && load_site shop.test && [ "$S_aliases/$S_ssl" = "new.shop.test/self" ]
}
t "restoring over a site keeps its present aliases and HTTPS" back_live
back_copy() { bk_named; cmd_restore "$F" --as copy.test && load_site copy.test && [ "$S_aliases/$S_ssl/$S_worker" = "/none/off" ]; }
t "a copy gets no aliases, certificate or worker" back_copy
cert_checks() {
    fresh; reset_site a.test; S_ssl=self S_cert="$T/ssl/a.test.crt" S_key="$T/ssl/a.test.key"; local_certificate && cert_usable || return 1
    S_aliases=other.com; if cert_usable; then echo "name not in it"; return 1; fi
    S_aliases=''; openssl genrsa -out "$S_key" 2048 2>/dev/null; if cert_usable; then echo "wrong key"; return 1; fi
    S_cert="$T/ssl/x;y"; no cert_usable
}
t "a certificate must match its key and names" cert_checks
v3() { fresh; laravel "$T/x/shop_1_temp/shop"; rm -rf "$T/x/shop_1_temp/shop/vendor"; echo '-- v3' > "$T/x/shop_1_temp/db_dump.sql"
    tar -czf "$T/shop_1.tar.gz" -C "$T/x" shop_1_temp; cmd_restore "$T/shop_1.tar.gz" --as s.test && grep -q 'import shop -- v3' "$T/calls" && [ -f "$T/www/s.test/artisan" ]; }
t "version 3 backups restore, database included" v3
v3_live() { db_sql() { case "$1" in *information_schema*) echo 1 ;; esac; }; YES=true; v3 && return 1
    no grep -q import "$T/calls" && [ -f "$T/www/s.test/artisan" ]; }
t "a version 3 backup never overwrites a database with only --yes" v3_live
bk_keep() { bk || return 1; local i; for i in 1 2 3; do touch -t "20200${i}010000" "$T/backups/shop.test_2020010${i}_000000.tar.gz"; done
    load_site shop.test; sleep 1; backup_one "$T/backups" 2; ls "$T/backups"; [ "$(ls "$T/backups" | wc -l)" -eq 2 ] && [ -e "$F" ]; }
t "--keep removes only older backups" bk_keep

# ----- deploy -----
commit() { ( cd "$T/up" && echo "$1" > index.php && command git add . && command git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm "$1" ); }
repo() { fresh; rm -rf "$T/up"; command git init -q "$T/up"; commit 1 && cmd_new d.test --git https://example.com/up.git --no-ssl --no-db; }
page() { cat "$T/www/d.test/index.php"; }
dep() { repo && commit 2 && cmd_deploy d.test && [ "$(page)" = 2 ]; }
t "deploy pulls new code" dep
dep_fail() { repo && commit 2 || return 1; deploy_steps() { return 1; }; cmd_deploy d.test && return 1; [ "$(page)" = 1 ]; }
t "a failed deploy goes back" dep_fail
dep_dirty() { repo && commit 2 || return 1; echo edit > "$T/www/d.test/index.php"; ( cmd_deploy d.test ) && return 1; [ "$(page)" = edit ]; }
t "deploy refuses to lose local edits" dep_dirty

# ----- setup and commands -----
setup_with() { # setup_with FAILING_FUNCTION
    local f
    fresh; YES=true; start_log setup
    for f in finish_interrupted_installs add_php_repo install_nginx install_php install_database install_node install_composer prepare_web_root setup_firewall; do
        eval "$f() { echo $f >> '$T/calls'; }"
    done
    eval "$1() { echo boom; return 1; }"
    have() { [ "$1" = apt-get ]; }; db_server() { :; }; svc_active() { false; }; needs_swap() { false; }; run() { :; }
    cmd_setup --env server --php 8.4 --db mysql --node 24 --firewall --user "$(id -un)" > "$T/setup" 2>&1 && return 1
    cat "$T/setup"; grep -q boom "$T/setup" && grep -q setup_firewall "$T/calls"
}
setup_db() { setup_with install_database && grep -q install_node "$T/calls" && grep -q '✗ Database (mysql)$' "$T/setup" && [ "$(conf php_version)" = 8.4 ]; }
t "a failed database does not stop setup, and is reported" setup_db
setup_owner() {
    setup_with nothing_fails; rm -f "$T/etc/config"; id() { case "$1" in -u) echo 1001 ;; *) echo x ;; esac; }; SUDO_USER=alice
    cmd_setup --env server --php 8.4 --db none --node none --no-firewall && [ "$(conf site_user)" = alice ]
}
t "setup records who owns the sites" setup_owner
setup_php() { setup_with install_php && grep -q '✗ PHP 8.4$' "$T/setup" && [ -z "$(conf php_version)" ]; }
t "a PHP version that failed is not made the default" setup_php
db_cleanup() {
    fresh; sleep() { :; }; finish_interrupted_installs() { :; }; write_file() { cat > /dev/null; }
    apt_get() { echo "apt $*" >> "$T/calls"; [ "$1" = remove ]; }; run() { echo "run $*" >> "$T/calls"; }
    install_database mysql && return 1
    cat "$T/calls"; grep -qF 'apt remove -y ^mysql-server.*' "$T/calls" && no grep -qE 'purge|/var/lib/mysql' "$T/calls"
}
t "a failed database is removed so apt keeps working, data untouched" db_cleanup
apt_retry() {
    fresh; sleep() { :; }
    apt_get() { echo "apt $*" >> "$T/calls"; case "$*" in *--download-only*) [ "$(grep -c download-only "$T/calls")" -ge 2 ] ;; esac; }
    apt_install rsync && cat "$T/calls" && [ "$(grep -c 'apt update' "$T/calls")" = 1 ] && [ "$(tail -n 1 "$T/calls")" = "apt install -y --no-install-recommends rsync" ]
}
t "a failed download is retried with fresh package lists" apt_retry
no_base() {
    fresh; YES=true; start_log setup
    finish_interrupted_installs() { :; }; base_packages() { return 1; }; install_nginx() { echo reached >> "$T/calls"; }
    have() { [ "$1" = apt-get ]; }; run() { :; }
    ( cmd_setup --env server --php 8.4 --db none --node none --no-firewall --user "$(id -un)" ) && return 1
    no grep -q reached "$T/calls"
}
t "setup stops early when the base tools cannot be installed" no_base
no_meminfo() { [ -e /proc/meminfo ] || [ "$(mem_mb)/$(swap_mb)" = 0/0 ]; }
t "missing memory information is handled" no_meminfo
dry() { local before; fresh; before=$(cd "$T" && find www nginx etc state | sort); DRY=true; cmd_new z.test --empty --ssl --db; [ "$before" = "$(cd "$T" && find www nginx etc state | sort)" ]; }
t "--dry-run changes nothing" dry
unknown() { SM_LIB='' bash ./site-manager.sh nonsense; [ $? -eq 2 ]; }
t "unknown commands are refused" unknown
remote_run() {
    ssh() { local last="${!#}"; case "$last" in *mktemp*) cat > "$T/sent"; echo /tmp/x ;; *install*) echo "$last" > "$T/ran" ;; esac; }
    cmd_remote -p 2222 root@192.0.2.1 new "a b" --yes && cmp "$T/sent" site-manager.sh && grep -qF 'site-manager new a\ b --yes' "$T/ran"
}
t "remote copies itself and passes arguments on" remote_run
remote_dry() {
    ssh() { local last="${!#}"; echo "ssh" >> "$T/sshs"; case "$last" in *mktemp*) cat > /dev/null; echo /tmp/x ;; *) echo "$last" >> "$T/ran" ;; esac; }
    rm -f "$T/ran" "$T/sshs"; main --dry-run remote root@192.0.2.1 list && [ ! -e "$T/sshs" ] || return 1
    DRY=false; main remote root@192.0.2.1 new a.test --dry-run && cat "$T/ran" && no grep -q 'install ' "$T/ran" && grep -q 'bash $f new a.test --dry-run' "$T/ran" || return 1
    rm "$T/ran"; main --yes remote root@192.0.2.1 setup && grep -q 'site-manager setup --yes' "$T/ran"
}
t "a remote dry run installs nothing" remote_dry
doctor_out() { cmd_doctor > "$T/x" 2>&1; cat "$T/x"; }
doctor_node() {
    fresh; empty_site a.test; have() { [ "$1" != node ] && [ "$1" != npm ] && command -v "$1" > /dev/null; }
    doctor_out; no grep -q 'Node.js is not installed$' "$T/x" || return 1
    echo '{}' > "$T/www/a.test/package.json"; doctor_out; grep -q 'Node.js is not installed$' "$T/x"
}
t "doctor asks for Node.js only when a site needs it" doctor_node
doctor_cron() {
    fresh; empty_site a.test; svc_active() { [ "$1" != cron ]; }; doctor_out; no grep -q 'cron is stopped' "$T/x" || return 1
    load_site a.test; S_worker=on; save_site; doctor_out; grep -q 'cron is stopped' "$T/x" && no grep -q 'worker is not running' "$T/x"
}
t "doctor notices that cron is stopped" doctor_cron

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
