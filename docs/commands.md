# Commands

Run commands with `sudo`, or as root. Two options work everywhere:

- `--yes` accepts the defaults without asking. For `delete` and `restore` it also confirms the action,
  except when a version 3 backup would overwrite a database.
- `--dry-run` shows what would change without changing it.

Commands that take a domain ask which site you mean if you leave it out.

## Server

### `setup`
Installs Nginx, PHP, a database, Node.js and Composer. Safe to run again: installed parts are kept and failed parts are retried.

| Option | Values | Default |
|---|---|---|
| `--env` | `server`, `local` | Guessed, then asked |
| `--php` | Such as `8.4` | 8.4 |
| `--db` | `mariadb`, `mysql`, `none` | `mariadb`. Debian does not offer `mysql` |
| `--node` | Such as `24`, or `none` | 24 |
| `--user` | Name of the user who owns the sites; created if missing | You, or `deploy` if you are root on a server |
| `--firewall`, `--no-firewall` | | On for `server`, off for `local` |

With little memory, it offers to add a 1 GB swap file. If Apache is using port 80, it asks before stopping it.

### `doctor`
Checks software, services, disk space and every site, and gives the command that fixes each problem.

### `remote [-p port] [-i key] user@host command...`
Copies this program to another server, then runs the command there. SSH options go before the host.
Without a command it opens the menu on that server.

### `self-update`
Installs the latest release.

## Sites

### `new [domain]`
Choose where the site comes from:

| Option | Result |
|---|---|
| `--laravel` | A new Laravel project |
| `--git URL` | A clone of a repository. For private ones use the SSH address |
| `--copy DIR` | A copy of a folder; the original is unchanged |
| `--link DIR` | The folder is used where it is |
| `--empty` | A placeholder page |

| Option | Meaning |
|---|---|
| `--php 8.3` | PHP version for this site; it must be installed |
| `--alias www.example.com` | Another name for the site; can be repeated |
| `--folder NAME` | Folder name in `/var/www`; the domain by default |
| `--db`, `--no-db` | Create a database and fill in `.env` |
| `--ssl`, `--no-ssl` | Turn on HTTPS |
| `--email ADDRESS` | Email for Let's Encrypt |

It also installs Composer and npm dependencies, creates `.env`, and offers to run migrations.

### `list`
Shows every site with its type, PHP version, HTTPS and folder.

### `deploy <domain>`
Pulls the latest code, installs dependencies, builds assets and, for Laravel, runs migrations.
If a step fails, it goes back to the previous code. **Database migrations that already ran are not undone.**
It stops if files in the site folder were edited and not committed.

### `php <domain> [version]`
Changes one site's PHP version. `php install 8.3` adds a version to the server.

### `ssl`

| Command | Result |
|---|---|
| `ssl <domain>` | Turns on HTTPS. Use `--email` for Let's Encrypt |
| `ssl off <domain>` | Turns it off and deletes the certificate |
| `ssl renew <domain>` | Renews now. Let's Encrypt certificates also renew by themselves |
| `ssl status` | Shows every certificate and the days left |

Local certificates last 820 days and need `ssl renew` before then.

### `worker <domain> on|off`
Keeps Laravel's queue worker running and runs its scheduler every minute. Needs systemd.

### `permissions <domain or folder>`
Repairs ownership and permissions. System folders, such as those in `/usr`, are refused.

### `logs <domain>`
Follows the Nginx error log and Laravel's logs.

### `delete <domain>`
Removes a site from Nginx after you type its name. Files and database are asked about separately.

| Option | Meaning |
|---|---|
| `--files`, `--keep-files` | Delete or keep the files |
| `--drop-db`, `--keep-db` | Delete or keep the database |

With `--yes` alone, files and database are kept.

## Backups

### `backup <domain>` or `backup --all`

| Option | Meaning |
|---|---|
| `--keep 7` | Keep the newest 7 backups of each site and delete older ones |
| `--to DIR` | Folder for the backup; `/var/backups/sites` by default |

Includes the files and a local MySQL or MariaDB database. SQLite databases in the site folder are included too.
The top-level `vendor` and `node_modules` folders are left out, and reinstalled on restore.
Files that change during the backup, such as logs, give a warning. If a SQLite database keeps changing, the backup fails.

### `restore <file> [--as domain]`
Restores files and database. An existing site folder is kept beside the restored one.
Under a different domain, the copy gets its own database. The original's database settings are switched off in the
copy's `.env`, so if the backup has no database, such as one on another server, fill in new ones.
A running queue worker is kept when you restore over the same site; a copy never gets one.
Turn on HTTPS again afterwards with `ssl`. If the database cannot be restored, the command ends with an error.

## Files

| Path | Contents |
|---|---|
| `/var/www/<domain>` | Site files |
| `/etc/site-manager/config` | Mode, default PHP version, site owner |
| `/etc/site-manager/sites/<domain>` | The record of one site |
| `/etc/nginx/sites-available/<domain>` | Generated; your edits are overwritten |
| `/etc/nginx/site-manager/<domain>/*.conf` | **Your own Nginx rules** for a site |
| `/etc/ssl/site-manager/` | Local certificates and their authority |
| `/etc/letsencrypt/live/<domain>/` | Let's Encrypt certificates |
| `/var/backups/sites/` | Backups |
| `/var/lib/site-manager/nginx-old/` | Earlier Nginx files |
| `/var/log/site-manager/site-manager.log` | Everything it ran, with output |
| `/var/log/nginx/<domain>-error.log` | Errors from one site |
