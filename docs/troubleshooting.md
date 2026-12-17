# Troubleshooting

Start with these two:

```bash
sudo site-manager doctor
sudo tail -n 50 /var/log/site-manager/site-manager.log
```

`doctor` names each problem and the command that fixes it. The log has the full output of everything that was run.

## Setup

**Part of setup failed.** The other parts are installed. Run `sudo site-manager setup` again to retry.
Package servers sometimes fail for a few minutes, so waiting often helps.

**The database did not install.** The usual cause is too little memory. Accept the swap file when setup offers it,
or choose MariaDB, which needs less than MySQL. Existing data in `/var/lib/mysql` is never deleted.

**Nginx did not start.** Another program is probably using port 80. Find it with `sudo ss -ltnp 'sport = :80'`.

**Setup waits for a long time at the start.** A new cloud server runs its own updates first. Setup waits for them.

## Sites

**502 Bad Gateway.** PHP is not running for this site. Run `sudo site-manager doctor`.

**403 Forbidden or 404.** Check the folder shown by `sudo site-manager list`. For a linked project in your home folder,
the web server may not be allowed in: see [Develop on your own computer](guides.md#develop-on-your-own-computer).

**Laravel shows a 500 error.** Run `sudo site-manager logs example.com` and reload the page. If it cannot write to
`storage`, run `sudo site-manager permissions example.com`.

**The domain does not open.** On your own computer, check that it is in `/etc/hosts`. On a server, check the DNS.

## HTTPS

**"does not reach this server on port 80".** Let's Encrypt must be able to open the site. Check that:
- the domain, and every `--alias`, has a DNS record pointing to this server
- ports 80 and 443 are open in your provider's firewall too

Some networks cannot reach their own public address. If the site opens from your phone, answer yes to **Try anyway?**

**The browser warns about a local site.** Import `/etc/ssl/site-manager/ca.crt` into the browser's certificate
authorities. Never share the `ca.key` file beside it.

**A `.dev` domain does not work.** `.dev` is a real public ending, and browsers only open it over trusted HTTPS.
On your own computer, `.test` is easier.

## Deploys

**"There are uncommitted changes".** Someone edited files on the server. See them with `git status` in the site folder,
then commit or discard them.

**A migration failed.** The code went back to the previous version, but migrations that had finished were not undone.
Check the database before you deploy again.

## Still stuck?

Open an [issue](https://github.com/Williamug/site-manager/issues) with the output of `doctor` and the end of the log.
Remove passwords, domains and addresses you do not want to share.
