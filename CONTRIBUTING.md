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

## Tests

| Command | What it does |
|---|---|
| `./tests/run.sh` | Fast tests in a temporary folder, safe on any machine. Run before every commit |
| `tests/container.sh ubuntu:24.04 mysql` | Runs a real setup and the smoke test in a Docker container, then removes it |
| `tests/smoke.sh` | Creates, backs up and restores real sites. **Only for a server you can throw away** |

Pull requests run both on GitHub, after a real setup on clean Debian and Ubuntu systems. Add a test for every bug you fix.

## Release

1. Set `VERSION` in `src/00-core.sh`, update `CHANGELOG.md` and run `./build.sh`.
2. Merge, and wait for the checks to pass.
3. Create a GitHub release tagged with the version, such as `4.0.0`, and attach `site-manager.sh` and `install.sh`.
   The installer and `self-update` download `site-manager.sh` from the latest release.
