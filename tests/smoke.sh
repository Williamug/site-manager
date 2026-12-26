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

# Uploads are served, but other users cannot get into Laravel's folders.
echo "an upload" > /var/www/app.test/storage/app/public/upload.txt
( cd /var/www/app.test && php artisan config:cache )
sm permissions app.test
page https://app.test/storage/upload.txt "an upload"
for path in storage/logs bootstrap/cache/config.php database; do
    if runuser -u nobody -- test -r "/var/www/app.test/$path"; then echo "Everyone can read $path"; exit 1; fi
done

if sm permissions /usr/bin; then echo "/usr/bin was accepted as a site"; exit 1; fi

# A log that grows during the backup must not make it fail.
head -c 60000000 /dev/urandom > /var/www/plain.test/busy.log
while sleep 0.1; do echo line >> /var/www/plain.test/busy.log; done &
writer=$!
sm backup plain.test 2>&1 | tee /tmp/busy.txt
kill "$writer"
grep -q "changed during the backup" /tmp/busy.txt
rm /var/www/plain.test/busy.log /var/backups/sites/plain.test_*.tar.gz

worker=site-manager-app.test
if [ -d /run/systemd/system ]; then sm worker app.test on; fi
sm backup app.test

# A copy uses its own database, and none of the original's.
sm restore "$(ls /var/backups/sites/app.test_*.tar.gz)" --as copy.test
page http://copy.test "Laravel"
grep -q '^DB_DATABASE=copy_test$' /var/www/copy.test/.env
if grep -q "^$(grep '^DB_PASSWORD=' /var/www/app.test/.env)$" /var/www/copy.test/.env; then echo "The copy has the original's password"; exit 1; fi
page https://app.test "Laravel"

# A version 3 backup must not overwrite a live database with only --yes.
old=$(mktemp -d)
mkdir -p "$old/app_1_temp/app"
cp /var/www/app.test/.env "$old/app_1_temp/app/"
echo "DROP TABLE users;" > "$old/app_1_temp/db_dump.sql"
tar -czf "$old/app_1.tar.gz" -C "$old" app_1_temp
if sm restore "$old/app_1.tar.gz" --as old.test < /dev/null; then echo "The version 3 backup was restored without asking"; exit 1; fi
[ -n "$(echo "SHOW TABLES LIKE 'users'" | mysql -N app_test)" ]
sm delete old.test --files
[ ! -e /etc/systemd/system/site-manager-copy.test.service ]
sm delete copy.test --files --drop-db

# Restoring over a site moves its worker to the new folder; delete removes it.
if [ -d /run/systemd/system ]; then
    sm restore "$(ls /var/backups/sites/app.test_*.tar.gz)" --as app.test
    sleep 3
    systemctl is-active "$worker"
    [ "$(readlink "/proc/$(systemctl show -p MainPID --value "$worker")/cwd")" = /var/www/app.test ]
fi

sm delete app.test --files --drop-db
if [ -d /run/systemd/system ]; then
    if systemctl is-active "$worker"; then echo "The worker still runs after delete"; exit 1; fi
    [ ! -e "/etc/systemd/system/$worker.service" ]
fi
[ ! -e /var/www/app.test ]
sm restore "$(ls /var/backups/sites/app.test_*.tar.gz)" --as app.test
page http://app.test "Laravel"

sm list
sm doctor
