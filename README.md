# Site Manager

![License](https://img.shields.io/badge/license-MIT-blue)
![Version](https://img.shields.io/github/v/release/Williamug/site-manager?style=flat-square&logo=github)
![Downloads](https://img.shields.io/github/downloads/Williamug/site-manager/total?style=flat-square&logo=github&color=brightgreen&cacheSeconds=300)

Set up a web server and run PHP and Laravel sites on it, with one command-line tool.
It works on a fresh VPS or cloud server and on your own Linux computer.

It needs Debian, Ubuntu or a derivative (such as Mint), because it installs packages with `apt`.

## Start

```bash
curl -fsSL https://raw.githubusercontent.com/Williamug/site-manager/main/install.sh | bash
sudo site-manager setup
sudo site-manager
```

The installer works as root, which is how most new servers start, or as a user with sudo.

`setup` asks its questions first and then installs without stopping. If one part fails, the
others still install, the failed part is named at the end, and running `setup` again retries it.
The log is `/var/log/site-manager/site-manager.log`.

To skip the questions:

```bash
sudo site-manager setup --yes --env server --php 8.4 --db mariadb --node 24 --firewall
```

### Set up a server from your own computer

With site-manager on your computer (Linux, macOS or WSL), you never need to log in to the server:

```bash
site-manager remote root@203.0.113.10 setup
site-manager remote root@203.0.113.10 new example.com --git git@github.com:you/app.git --ssl
```

It copies itself over SSH and runs the command there.

## Server or local

`setup` asks where it is running. This changes the defaults:

| | `server` | `local` |
|---|---|---|
| HTTPS | Let's Encrypt for public domains | Certificates from a private authority your browser can trust |
| `/etc/hosts` | Only `.test`, `.local` and `.localhost` names | Every site |
| Composer | `--no-dev`, optimized | With development packages |
| New Laravel `.env` | `production`, debug off | Unchanged |
| Firewall | Suggested | Not suggested |

## Commands

| Command | What it does |
|---|---|
| `setup` | Install Nginx, PHP, a database, Node.js and Composer |
| `doctor` | Check the server and every site, and say how to fix problems |
| `new [domain]` | Add a site from `--laravel`, `--git URL`, `--copy DIR`, `--link DIR` or `--empty` |
| `list` | Show all sites |
| `deploy <domain>` | Pull, install, build and migrate; returns to the previous code if it fails |
| `php <domain> [version]` | Change one site's PHP version (`php install 8.3` adds a version) |
| `ssl <domain>` | Turn on HTTPS (also `ssl off`, `ssl renew`, `ssl status`) |
| `worker <domain> on\|off` | Laravel queue worker and scheduler |
| `permissions <domain>` | Repair file permissions |
| `logs <domain>` | Follow a site's logs |
| `backup <domain>` or `backup --all` | Save files and database (`--keep 7`, `--to DIR`) |
| `restore <file>` | Restore a backup (`--as other-domain` to make a copy) |
| `delete <domain>` | Remove a site; files and database stay unless you say otherwise |
| `remote user@host <command>` | Run any command on another server |
| `self-update` | Update site-manager |

Add `--dry-run` to see what a command would change, or `--yes` to accept the defaults.
`site-manager help` lists every option.

## Where things are

| Path | Contents |
|---|---|
| `/etc/site-manager/config` | Mode, default PHP version, site owner |
| `/etc/site-manager/sites/<domain>` | One small record for each site |
| `/etc/nginx/site-manager/<domain>/*.conf` | **Your own Nginx rules.** The main site file is generated and gets overwritten |
| `/etc/ssl/site-manager/` | Local certificates and their authority |
| `/var/backups/sites/` | Backups |
| `/var/lib/site-manager/nginx-old/` | Previous Nginx files |

Backups leave out the top-level `vendor` and `node_modules`, which are reinstalled on restore.
They contain `.env`, so keep them private.

## Coming from version 3

- Existing sites appear in `site-manager list` as they are. Their Nginx file is only replaced when
  you change the site, and the old file is kept.
- Version 3 backups can be restored, including the database that version 3 itself did not restore.
- `check`, `fix-permissions`, `remove-ssl`, `update-ssl` and `check-ssl` still work.
  `configure` is now `new <domain> --link <folder>`.

## Uninstall

```bash
sudo rm /usr/local/bin/site-manager
```

Your sites keep running.

## More

[Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Changelog](CHANGELOG.md) · [Issues](https://github.com/Williamug/site-manager/issues)
