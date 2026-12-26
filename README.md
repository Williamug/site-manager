# Site Manager

[![Tests](https://img.shields.io/github/actions/workflow/status/Williamug/site-manager/ci.yml?branch=main&style=flat-square&logo=github&label=tests)](https://github.com/Williamug/site-manager/actions/workflows/ci.yml)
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

You never need to log in to the server. From Linux, macOS or WSL:

```bash
curl -fsSLO https://github.com/Williamug/site-manager/releases/latest/download/site-manager.sh
bash site-manager.sh remote root@203.0.113.10 setup
bash site-manager.sh remote root@203.0.113.10 new example.com --laravel --db --ssl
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

## Everyday use

```bash
sudo site-manager new example.com --git git@github.com:you/app.git --db --ssl
sudo site-manager deploy example.com
sudo site-manager backup example.com
sudo site-manager doctor
```

`sudo site-manager` on its own opens a menu with the same actions.
Add `--dry-run` to any command to see what it would change.

A site belongs to the user who owns its folder, whichever administrator runs `sudo`.

| To do this | Use |
|---|---|
| Add a site | `new` from Laravel, Git, a folder or nothing |
| Update its code | `deploy`, which goes back if it fails |
| Turn on HTTPS | `ssl` |
| Change its PHP version | `php` |
| Run queues and the scheduler | `worker` |
| Save and restore | `backup`, `restore` |
| Find and fix problems | `doctor`, `logs`, `permissions` |
| Remove it | `delete` |

## Documentation

- [Guides](docs/guides.md): set up a VPS, develop locally, deploy, schedule backups, move servers
- [Commands](docs/commands.md): every command, option and file location
- [Troubleshooting](docs/troubleshooting.md): what to do when something fails
- [Upgrading from version 3](docs/upgrading.md)
- [Changelog](CHANGELOG.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md)

## Uninstall

```bash
sudo rm /usr/local/bin/site-manager
```

Your sites keep running.

## Help

Open an [issue](https://github.com/Williamug/site-manager/issues). MIT licensed; see [LICENSE](LICENSE).
