# Upgrading from version 3

1. Back up the server, or at least your sites. Most VPS providers have snapshots.
2. Install the new version:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/Williamug/site-manager/main/install.sh | bash
   ```
3. Check that your sites are found:

   ```bash
   sudo site-manager list
   sudo site-manager doctor
   ```

Nothing about your sites changes until you change one. Then its Nginx file is replaced by a generated one, and the old
file is saved in `/var/lib/site-manager/nginx-old/`. If you had added your own rules, move them to
`/etc/nginx/site-manager/<domain>/`.

You do not have to run `setup` again. Doing so records whether this is a server or your own computer, and keeps
the programs you have.

## Changed commands

| Version 3 | Version 4 |
|---|---|
| `check` | `doctor` (the old name works) |
| `configure` | `new <domain> --link <folder>` |
| `fix-permissions` | `permissions <domain>` (the old name works) |
| `check-ssl` | `ssl status` (the old name works) |
| `update-ssl` | `ssl renew <domain>` (the old name works) |
| `remove-ssl` | `ssl off <domain>` (the old name works) |
| Move Project | `new <domain> --copy <folder>` |

## Worth knowing

- **Old backups:** version 4 restores them, including the database, which version 3 saved but did not restore.
  If the database already has tables, you must type its name in a terminal; `--yes` is not enough.
  They may lack `resources/views/vendor` and `public/vendor`, which version 3 left out. Make new backups.
- **Databases:** version 4 only knows a database if it created it or finds it in `.env`. Check that `backup` mentions yours.
- **New sites** go in a folder named after the domain, not the project.
- **Local certificates** from version 3 keep working. `ssl renew` replaces them with ones your browser can trust.
