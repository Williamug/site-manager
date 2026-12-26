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
| `--user` | Name of the user who owns new sites; created if missing | The one recorded before, or you, or `deploy` if you are root on a server |
| `--firewall`, `--no-firewall` | | On for `server`, off for `local` |

With little memory, it offers to add a 1 GB swap file. If Apache is using port 80, it asks before stopping it.

### `doctor`
Checks software, services, disk space and every site, and gives the command that fixes each problem.
Node.js is only asked for if a site has a `package.json`.

### `remote [-p port] [-i key] user@host command...`
Copies this program to another server, then runs the command there. SSH options go before the host.
Without a command it opens the menu on that server. With `--dry-run` at the end, nothing is installed there;
with `--dry-run` before `remote`, it does not connect at all.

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
| `--migrate` | Run migrations without asking, also for `--link` |

It also installs Composer and npm dependencies, creates `.env`, and offers to run migrations.
A name that another site uses is refused.

With `--link`, the folder keeps its owner, but its group becomes `www-data` and its permissions are set. Migrations on
the project's own database run only if you agree or use `--migrate`; `--yes` is not enough, because it may be in use.
The database settings in its `.env` are kept in the same way, unless you use `--db`.

### `list`
Shows every site with its type, PHP version, HTTPS and folder.

### `deploy <domain>`
Pulls the latest code, installs dependencies, builds assets and, for Laravel, runs migrations.
If a step fails, it goes back to the previous code. **Database migrations that already ran are not undone.**
It stops if files in the site folder were edited and not committed.

### `php <domain> [version]`
Changes one site's PHP version. `php install 8.3` adds a version to the server.
A version that the site's Composer packages do not support is refused. If the site worked before and answers with a
server error afterwards, the change is undone.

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
Repairs ownership and permissions. The owner of the folder is kept, unless that is root or a service. System folders, such as those in `/usr`, are refused.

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

| Restored to | Aliases | HTTPS | Queue worker |
|---|---|---|---|
| A site that exists | Its present ones | Kept | Kept |
| The same domain, on a new server or after `delete` | Restored, unless another site uses them | Restored if the certificate is still there | Start it with `worker` |
| Another domain (a copy) | None | Turn on with `ssl` | None |

Your own Nginx rules in `/etc/nginx/site-manager/<domain>/` are not in the backup. If the database cannot be restored, the command ends with an error.

## Files

| Path | Contents |
|---|---|
| `/var/www/<domain>` | Site files |
| `/etc/site-manager/config` | Mode, default PHP version, owner of new sites |
| `/etc/site-manager/sites/<domain>` | The record of one site |
| `/etc/nginx/sites-available/<domain>` | Generated; your edits are overwritten |
| `/etc/nginx/site-manager/<domain>/*.conf` | **Your own Nginx rules** for a site |
| `/etc/ssl/site-manager/` | Local certificates and their authority |
| `/etc/letsencrypt/live/<domain>/` | Let's Encrypt certificates |
| `/var/backups/sites/` | Backups |
| `/var/lib/site-manager/nginx-old/` | Earlier Nginx files |
| `/var/log/site-manager/site-manager.log` | Everything it ran, with output |
| `/var/log/nginx/<domain>-error.log` | Errors from one site |
