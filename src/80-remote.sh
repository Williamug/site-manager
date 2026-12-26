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
