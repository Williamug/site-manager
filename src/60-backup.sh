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
