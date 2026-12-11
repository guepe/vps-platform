<div align="center">

# 🗄️ VPS Platform

**Your own server, ready in minutes. Backed up, and proven restorable.**

A small foundation for self-hosting on Ubuntu 24.04, in plain Bash and Docker Compose. Prepare the VPS once, then add the applications you need.

<a href="LICENSE"><img src="https://img.shields.io/github/license/guepe/vps-platform?style=for-the-badge&labelColor=1c1f26&label=License&color=2a56db" alt="License: MIT"></a>
<a href="https://github.com/guepe/vps-platform/stargazers"><img src="https://img.shields.io/github/stars/guepe/vps-platform?style=for-the-badge&labelColor=1c1f26&label=Stars&color=265a89" alt="GitHub stars"></a>
<img src="https://img.shields.io/badge/Ubuntu-24.04-e95420?style=for-the-badge&labelColor=1c1f26&logo=ubuntu&logoColor=white" alt="Ubuntu 24.04">
<img src="https://img.shields.io/badge/ShellCheck-clean-3fb950?style=for-the-badge&labelColor=1c1f26" alt="ShellCheck clean">

[Français](README.fr.md) &nbsp;·&nbsp; [Quick start](#quick-start) &nbsp;·&nbsp; [What it runs](#what-it-runs) &nbsp;·&nbsp; [Features](#features) &nbsp;·&nbsp; [Commands](#commands) &nbsp;·&nbsp; [Roadmap](#roadmap)

</div>

> [!NOTE]
> **AI disclosure:** this project is built with substantial help from Claude (Anthropic): code, documentation and commit history. A human owns the decisions, reviews the work and runs every rehearsal on a real VM.

## What it runs

| Category | Built in |
|---|---|
| **Applications** | <kbd><img src="docs/assets/couchdb.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;CouchDB</kbd> <kbd><img src="docs/assets/wordpress.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;WordPress</kbd> <kbd><img src="docs/assets/odoo.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Odoo</kbd> |
| **Databases** | <kbd><img src="docs/assets/mariadb.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;MariaDB</kbd> shared by all WordPress sites, <kbd><img src="docs/assets/postgresql.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;PostgreSQL</kbd> for Odoo |
| **Platform** | <kbd><img src="docs/assets/ubuntu.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Ubuntu&nbsp;24.04</kbd> <kbd><img src="docs/assets/docker.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Docker&nbsp;Compose</kbd> <kbd><img src="docs/assets/caddy.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Caddy</kbd> <kbd><img src="docs/assets/gnubash.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Bash</kbd> |

**Where backups go:** <kbd><img src="docs/assets/s3.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;S3&nbsp;or&nbsp;any&nbsp;S3-compatible&nbsp;storage</kbd>, through Restic: encrypted and deduplicated, with no local copy.

The platform works with **zero applications**. Each application is a small plugin that owns its secrets, its database and its restore check. See the [plugin guide](PLUGINS.md).

## Quick start

On a fresh Ubuntu 24.04 VPS, as root:

```bash
curl -fsSL https://raw.githubusercontent.com/guepe/vps-platform/main/install.sh | sudo bash
sudo vps-platform init --user NAME --ssh-key 'ssh-ed25519 AAAA...'
```

Then, as that operator:

```bash
vps-platform status                              # "Platform ready · no applications installed"
vps-platform plugin install couchdb              # private by default
vps-platform plugin install wordpress blog blog.example.org
vps-platform plugin install odoo erp.example.org

vps-platform backup setup --from-file s3.env     # S3 keys, 0600 file; creates the repository
vps-platform backup run                          # back up every application now
vps-platform backup restore-test                 # restore from S3 and verify, in isolation
# on a replacement server: backup setup, then vps-platform restore (see the operator guide)
sudo vps-platform backup schedule --user NAME    # nightly systemd timer
```

The install script only downloads the platform and links the command; it never touches Docker, users or keys. Run it again to upgrade, or pin a version with `VPS_PLATFORM_REF=TAG`. Read it before piping it to a shell: it is short. The full walkthrough is in the [operator guide](OPERATOR.md).

## Features

<table>
  <tr>
    <td width="50%" valign="top">
      <b>Zero applications first</b><br>
      <code>init</code> prepares the operator account, Docker and the shared network. <code>status</code> tells you if the foundation is ready. Rerun both safely: existing keys, files and permissions are kept.
    </td>
    <td width="50%" valign="top">
      <b>Plugins, one per application</b><br>
      CouchDB, WordPress (any number of sites on one MariaDB, with import of an existing site) and Odoo. Each plugin generates its own credentials and says what to back up and how to check a restore.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <b>Backups straight to S3</b><br>
      One Restic snapshot per application, tagged by name, sent directly to the bucket. Databases are dumped consistently first; their live files are never copied. Old snapshots are pruned per application (7 daily, 4 weekly, 12 monthly by default).
    </td>
    <td width="50%" valign="top">
      <b>Restores that are actually tested</b><br>
      <code>restore-test</code> fetches the latest snapshot <i>from the repository</i>, restores it in isolation, checks every expected component, and starts the data in a throwaway database with no network.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <b>Caddy on demand</b><br>
      The first published route starts Caddy with automatic HTTPS; the last removal stops it. With no route, nothing listens on ports 80 and 443.
    </td>
    <td width="50%" valign="top">
      <b>Private by default</b><br>
      A plugin may publish a port only on loopback or a private address; only Caddy may be public. Secrets live in <code>0600</code> files, are never put in Git and never printed.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <b>Nothing is skipped silently</b><br>
      An application with no snapshot fails the restore test. A failed database dump stops that application's backup, so a stale dump never passes as current. The last success and the last restore test are reported separately.
    </td>
    <td width="50%" valign="top">
      <b>Alerts without noise</b><br>
      The monitor checks the server, each application, each public route and the freshness of backups and restore tests. It speaks only when something changes, and a daily report proves it still runs.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <b>Plain and checked</b><br>
      Bash and Compose files you can read. ShellCheck-clean, idempotent, rehearsed in a clean container and then on a real VM. Documentation in English and French.
    </td>
    <td width="50%" valign="top">
      <b>A lost server comes back</b><br>
      Install the platform on a new VPS, give it the repository settings, and <code>restore</code> rebuilds every application from S3, importing each database dump and republishing the routes. It never overwrites existing data.
    </td>
  </tr>
</table>

## Commands

| Command | What it does |
|---|---|
| `init [--sudo] [--dry-run]` | Prepare the VPS (sudo): operator account, SSH key, Docker, Restic, directories, network; optional passwordless sudo; preview without changes or sudo |
| `harden status \| ssh \| sudo \| tailscale \| firewall` | Optional access hardening: plan first, changes only with `--apply` (see the operator guide) |
| `status` | Check that the platform is ready |
| `plugin list \| install NAME [ARGS] \| status NAME \| run NAME COMMAND` | Add, inspect or drive an application (for example `run wordpress wp SITE plugin list`, `run wordpress import SITE dump.sql.gz site.tar.gz`) |
| `caddy publish \| unpublish \| status` | Manage public HTTPS routes |
| `monitor run \| status \| setup \| test \| schedule` | Check everything, alert only on changes, daily report, optional Telegram |
| `restore [--list] [--app NAME]` | Rebuild applications from the repository on a new server |
| `backup setup \| run [--app] \| status \| inventory \| restore-test \| schedule` | Back up, inspect and prove restores |
| `backup retention [--dry-run]` | Apply or preview the retention policy (per application: 7 daily, 4 weekly, 12 monthly) |
| `backup export-key \| confirm-key` | Keep a copy of the Restic password off the server, and prove it matches |
| `update [NAME] [--check]` | Bring the images up to date, with a backup first and a way back |
| `remove NAME [ITEM] [--confirm WORD]` | Take an application or a WordPress site out of service: plan first, final backup, files moved not deleted |

## Roadmap

- [x] Foundation with zero applications
- [x] Plugin framework, Restic backup to S3, restore test, Caddy on demand
- [x] CouchDB, WordPress and Odoo plugins
- [x] One-line install
- [x] Recovery of a whole server from S3 on a replacement VPS
- [x] Monitoring with state-change alerts and a daily report
- [x] WP-CLI for the WordPress sites
- [x] Updates, removal and a proven copy of the Restic password
- [x] Optional access hardening (SSH, sudo, firewall, Fail2ban, Tailscale); end-to-end VM acceptance still to record
- [x] Initialization preview with `init --dry-run`

The [v0.1.0 release](https://github.com/guepe/vps-platform/releases/tag/v0.1.0) is published.
The installer still defaults to `main`; use `VPS_PLATFORM_REF=v0.1.0` to select the tag.
See [the handoff](HANDOFF.md#v010-closure-checks) for checks run and outstanding rehearsals.

## Documentation

[Operator guide](OPERATOR.md) &nbsp;·&nbsp; [Plugin guide](PLUGINS.md) &nbsp;·&nbsp; [Plan](PLAN.md) &nbsp;·&nbsp; [Decisions and handoff](HANDOFF.md) &nbsp;·&nbsp; [Reuse register](REUSE.md)

## Origins

VPS Platform is an independent project that draws on the experience of [odoo-vps](https://github.com/guepe/odoo-vps). The earlier repository remains the reference for existing installations and their recovery procedures. The [reuse register](REUSE.md) records what was brought over.

## License

[MIT](LICENSE)
