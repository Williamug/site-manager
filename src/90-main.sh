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
