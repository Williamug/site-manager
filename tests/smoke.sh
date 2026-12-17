#!/bin/bash
# Uses a freshly set up server for real. Run as root, and only on a machine you
# can throw away: CI runs this after `site-manager setup`.
set -euo pipefail
cd "$(dirname "$0")/.."
sm() { bash ./site-manager.sh "$@" --yes; }
page() {
    local body
    body=$(curl -fsSk "$1") && [[ "$body" == *"$2"* ]] && return 0
    echo "Unexpected answer from $1:"; printf '%s\n' "$body" | head -n 30
    exit 1
}

sm new plain.test --empty --no-db --no-ssl
page http://plain.test "It works"

sm new app.test --laravel --db --ssl
page https://app.test "Laravel"
grep -q '^DB_CONNECTION=mysql' /var/www/app.test/.env
grep -q '^APP_DEBUG=false' /var/www/app.test/.env

sm backup app.test
sm delete app.test --files --drop-db
[ ! -e /var/www/app.test ]
sm restore "$(ls /var/backups/sites/app.test_*.tar.gz)" --as app.test
page http://app.test "Laravel"

sm list
sm doctor
