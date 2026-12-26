# Guides

- [Set up a VPS](#set-up-a-vps)
- [Develop on your own computer](#develop-on-your-own-computer)
- [Use a private repository](#use-a-private-repository)
- [Deploy](#deploy)
- [Back up every night](#back-up-every-night)
- [Move a site to another server](#move-a-site-to-another-server)
- [Add your own Nginx rules](#add-your-own-nginx-rules)
- [Use a different PHP version](#use-a-different-php-version)

## Set up a VPS

1. Create a server with a supported Debian or Ubuntu version. 1 GB of memory is enough to start.
2. In your domain's DNS, add an `A` record that points to the server's IP address.
3. If your provider has its own firewall, open ports 22, 80 and 443 there.
4. Log in as root and run:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/Williamug/site-manager/main/install.sh | bash
   site-manager setup
   ```

   Choose **VPS or cloud server**. After the questions, the rest needs no attention.
5. Add your site:

   ```bash
   site-manager new example.com --alias www.example.com --laravel --db --ssl
   ```

   HTTPS needs the DNS from step 2 to be working. If it is not yet, the site still works over HTTP, and
   `site-manager ssl example.com` finishes the job later.

## Develop on your own computer

```bash
sudo site-manager setup --env local
sudo site-manager new myapp.test --laravel --db --ssl
```

The domain is added to `/etc/hosts`, so `https://myapp.test` opens at once. The first time, you are asked whether to
trust local certificates. Say yes and restart your browser to avoid security warnings.

To use a project where it already is:

```bash
sudo site-manager new myapp.test --link ~/code/myapp
```

The web server must be able to enter that folder, and home folders usually block it. If you are warned about this, run
the `setfacl` command shown, or keep projects in `/var/www`.

## Use a private repository

Use the SSH address:

```bash
sudo site-manager new example.com --git git@github.com:you/app.git
```

If the site owner has no SSH key, one is created and shown. Add it to the repository under
**Settings > Deploy keys**, then press Enter. Read-only access is enough.

## Deploy

Push your code, then:

```bash
sudo site-manager deploy example.com
```

Or from your own computer:

```bash
bash site-manager.sh remote root@203.0.113.10 deploy example.com
```

For queues and scheduled jobs, run `sudo site-manager worker example.com on` once. Deploys restart the worker.

## Back up every night

Create `/etc/cron.d/site-backups` with this line:

```
0 3 * * * root /usr/local/bin/site-manager backup --all --keep 7
```

These backups are on the same server, so also copy them somewhere else.
Try a restore now and then, under another name:

```bash
sudo site-manager restore /var/backups/sites/example.com_20261217_030000.tar.gz --as copy.test
```

## Move a site to another server

1. On the old server: `sudo site-manager backup example.com`
2. Copy the file it names to the new server, for example with `scp`.
3. On the new server, after `setup`: `sudo site-manager restore <file>`
   If you have your own Nginx rules, also copy `/etc/nginx/site-manager/example.com/`.
4. Point the domain's DNS at the new server.
5. When the DNS has changed: `sudo site-manager ssl example.com`
6. If it uses queues: `sudo site-manager worker example.com on`

## Add your own Nginx rules

Put them in a file such as `/etc/nginx/site-manager/example.com/extra.conf`. It is included in the site and never overwritten:

```nginx
location /downloads/ { autoindex on; }
```

Then run `sudo nginx -t && sudo systemctl reload nginx`.

## Use a different PHP version

```bash
sudo site-manager php install 8.3
sudo site-manager php example.com 8.3
```

Other sites keep their version. If the site's packages do not support that version, nothing is changed: update them first.
