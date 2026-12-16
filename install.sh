#!/bin/bash
# Install site-manager on Debian, Ubuntu or a derivative:
#   curl -fsSL https://raw.githubusercontent.com/Williamug/site-manager/main/install.sh | bash
# Works as root (usual on a new VPS) or as a user with sudo.
set -euo pipefail

URL="https://github.com/Williamug/site-manager/releases/latest/download/site-manager.sh"
TARGET=/usr/local/bin/site-manager

fail() { echo "Error: $*" >&2; exit 1; }

main() {
    local sudo="" tmp
    if [ "$(id -u)" -ne 0 ]; then
        command -v sudo >/dev/null || fail "run this as root, or install sudo first"
        sudo=sudo
    fi
    command -v apt-get >/dev/null || fail "site-manager needs Debian, Ubuntu or a derivative"
    tmp=$(mktemp)
    # shellcheck disable=SC2064
    trap "rm -f '$tmp'" EXIT

    echo "Downloading site-manager..."
    if command -v curl >/dev/null; then curl -fsSL --retry 3 -o "$tmp" "$URL" || fail "download failed"
    elif command -v wget >/dev/null; then wget -qO "$tmp" "$URL" || fail "download failed"
    else fail "curl or wget is needed"; fi
    { head -n 1 "$tmp" | grep -q '^#!/bin/bash' && bash -n "$tmp"; } || fail "the downloaded file is damaged"

    # Owned by root: this program runs with sudo, so no other user may edit it.
    $sudo install -o root -g root -m 755 "$tmp" "$TARGET"
    echo "Installed. Next:"
    echo "  ${sudo:+sudo }site-manager setup    set up this machine"
    echo "  ${sudo:+sudo }site-manager          open the menu"
}

main "$@"
