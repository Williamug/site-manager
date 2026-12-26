# Security Policy

## Supported Versions

We actively support the following versions of Site Manager:

| Version | Supported          |
| ------- | ------------------ |
| 4.x     | :white_check_mark: |
| < 4.0   | :x:                |

## Reporting a Vulnerability

We take security seriously. If you discover a security vulnerability, please follow these steps:

### 1. Do NOT open a public issue
Security vulnerabilities should not be reported publicly to avoid potential exploitation.

### 2. Report privately
- **Email**: Send details to the repository owner via GitHub
- **GitHub Security**: Use GitHub's private vulnerability reporting feature
- **Include**: Detailed description, steps to reproduce, potential impact

### 3. What to include in your report
- Description of the vulnerability
- Steps to reproduce the issue
- Potential impact and exploitation scenarios
- Suggested fix (if you have one)
- Your contact information

### 4. Response timeline
- **Acknowledgment**: Within 48 hours
- **Initial assessment**: Within 1 week
- **Fix timeline**: Varies based on severity and complexity
- **Disclosure**: After fix is released (coordinated disclosure)

## How Site Manager protects a server

- **Files:** you own a site's files and the web server can read them. It can write only to Laravel's `storage`,
  `bootstrap/cache` and `database` folders. Those folders and `.env` are closed to other users.
- **Other administrators:** Composer, npm and Git run as the owner of the site's folder, whoever runs `sudo`.
- **Databases:** each site can have its own database and user with a random password. Passwords are not put in
  command arguments, where other users could see them.
- **Backups:** readable by root only. They contain `.env` and the database, so treat copies as secrets.
- **Firewall:** optional. Opens HTTP, HTTPS and every port SSH is using.
- **Laravel:** debug mode is turned off in `.env` files created on a server.

## Good to know

### Root access
Site Manager runs as root, because it installs packages and configures services. Composer, npm and Git run as
the user who owns the sites. Only clone repositories you trust: their install scripts run on your server.

### Network access
It downloads from your distribution's package servers, packages.sury.org (PHP), deb.nodesource.com and nodejs.org
(Node.js), getcomposer.org, Let's Encrypt and GitHub.

### Installer
The installer downloads over HTTPS from GitHub Releases, checks that the file is a complete script,
and installs it owned by root. It does not verify a signature.

### Local certificate authority
Local HTTPS uses a private authority in `/etc/ssl/site-manager/`. A computer that trusts it accepts any
certificate signed by `ca.key`, so never copy that file to another machine.

## Security Updates

Security updates will be released as:
1. **Critical**: Immediate patch release
2. **High**: Within 1 week
3. **Medium**: Next minor version
4. **Low**: Next major version

Subscribe to releases on GitHub to stay informed about security updates.

## Acknowledgments

We appreciate security researchers who help improve Site Manager's security. Contributors will be acknowledged in release notes (with permission).

## Questions

For questions that are not vulnerabilities, open an [issue](https://github.com/Williamug/site-manager/issues).
