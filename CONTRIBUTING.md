# Contributing

The program is written in `src/` and joined into one file, `site-manager.sh`, by `./build.sh`.
Change `src/`, run the build, and commit both. Never edit `site-manager.sh` directly.

| File | Contents |
|---|---|
| `00-core.sh` | Output, prompts, running commands, key=value files |
| `10-system.sh` | Environment, users, services, packages, swap, firewall |
| `20-stack.sh` | Nginx, PHP, database, Node.js and Composer installers; `setup` |
| `30-sites.sh` | Site records, Nginx files, hosts, databases, permissions |
| `40-ssl.sh` | Certificates |
| `50-commands.sh` | `new`, `delete`, `deploy`, `worker` and similar |
| `60-backup.sh` | `backup` and `restore` |
| `70-doctor.sh` | `doctor` |
| `80-remote.sh` | `remote` and `self-update` |
| `90-main.sh` | Help, menu, command dispatch |

## Rules

- Change the system only through `run`, `write_file` or `task`, so `--dry-run` stays truthful.
- Check results yourself (`|| return 1`); the program does not use `set -e`.
- Never hide an installer's error output. `task` logs it and shows it on failure.
- Nothing is deleted or overwritten without asking, and `--yes` must not widen what is deleted.
- Keep secrets out of command arguments, where other users can see them.
- Stay compatible with bash 3.2, because `remote` also runs on macOS.

## Release

1. Set `VERSION` in `src/00-core.sh`, update `CHANGELOG.md` and run `./build.sh`.
2. Create the GitHub release and attach `site-manager.sh`. The installer and `self-update` download that file.
