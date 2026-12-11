# Operator guide

[Project home](README.md) · [Français](OPERATOR.fr.md)

Prepare an empty Ubuntu 24.04 VPS, then check that it is ready. No application is installed at this stage.

> **Who runs what.** `init` and the `schedule` commands need root (`sudo`). Everything else runs as the **operator** account that `init` created. As root, `status`, `plugin list|status` and `plugin run wordpress wp ...` work, but commands that write (`plugin install`, `backup run`, `restore`, `monitor run`...) refuse and print the command to use, for example `sudo -u ops vps-platform backup run`: files and containers created by root could not be changed by the operator afterwards.

## 1. Initialize the VPS

Copy this repository to the server, then run `init` as an administrator with the name of the operator account and its SSH public key:

```bash
sudo bin/vps-platform init --user ops --ssh-key ~/.ssh/id_ed25519.pub
```

`--ssh-key` accepts a path to a `.pub` file or the key itself. To see what `init` would do without changing anything, add `--dry-run` (no `sudo` needed): it lists each step as "Would …" or "… kept as is".

`init`:

- creates the Linux account, or reuses it if it exists, and authorizes the key;
- installs Docker and Compose if they are missing, and adds the account to the `docker` group;
- creates `/opt/vps-platform` and the Docker network `vps-platform-proxy`.

Running `init` again is safe. It keeps the existing account, keys, permissions and directories, and adds the key only if it is not already authorized. A new key is added next to the existing ones; none is removed.

`init` does not upgrade packages or configure a firewall or SSH daemon. Do those separately.

## 2. Check the platform

Reconnect over SSH as the operator so the `docker` group applies, then run:

```bash
bin/vps-platform status
```

When every check passes, it prints `Platform ready · no applications installed`. If a check fails, the line starting with `[FAIL]` names it and says what to do.

## 3. Back up

Backups use [Restic](https://restic.net). The repository lives off the server, in S3, and nothing is kept locally. One snapshot is made per application, tagged `app:NAME`. An application that is stopped but still has its directory under `apps/` is backed up too. With no application, a run does nothing and succeeds.

Put the repository settings in a file readable only by you (mode 0600), outside Git:

```text
S3_ENDPOINT=https://s3.eu-west-1.amazonaws.com
S3_BUCKET=my-backup-bucket
S3_ACCESS_KEY_ID=...
S3_SECRET_ACCESS_KEY=...
```

`S3_REGION` (default `eu-west-1`) and `S3_PREFIX` (default `restic`) are optional. Then, as the operator:

```bash
bin/vps-platform backup setup --from-file ~/s3.env   # creates the password and the repository
bin/vps-platform backup run                          # back up every application now
bin/vps-platform backup status                       # last run, last success, latest snapshots
sudo bin/vps-platform backup schedule --user ops     # daily at 03:00 (--time HH:MM to change)
```

Delete the import file afterwards. `setup` stores the settings and a generated repository password in `/opt/vps-platform/backup/backup.env` (0600). **Keep a copy of `RESTIC_PASSWORD` outside the server: without it no backup can be restored.** A run holds a lock, so two runs never overlap, and it checks the repository afterwards. A failed run is recorded and never erases the date of the last success. Run `schedule` from a copy of the repository that the operator can read, not from `/root`.

### Test a restore

```bash
bin/vps-platform backup restore-test              # every application
bin/vps-platform backup restore-test --app NAME   # one application (add --snapshot ID for a given snapshot)
```

The test fetches the latest snapshot of each application **from the repository** (never from a local cache), restores it into an isolated directory under `/opt/vps-platform/backup/` with Restic's content verification, then asks the plugin to verify its own data. An application with no snapshot fails, so none can be skipped silently. The report names the snapshot and the repository it came from, and the directory is removed afterwards (`--keep` leaves it). `backup status` shows the last successful off-server copy and the last successful restore test as two separate results.

### Retention: how many backups are kept

Without a policy the repository would grow forever. After **every full backup that succeeded**, the platform forgets the old snapshots and prunes the repository, as `odoo-vps` did: for **each application**, it keeps the newest snapshot of each of the last **7 days**, **4 weeks** and **12 months**. Nothing is pruned after a failed backup, after a partial one (`backup run --app`), or while a backup is running. Before pruning, the repository is checked (a damaged one is never pruned), then locks left by a crashed backup (stale for more than 30 minutes) are removed; the lock of a backup that is really running is left alone. The newest snapshot of every application is always kept, and so are the removal markers that `vps-platform remove` leaves.

To change the numbers, add them to `/opt/vps-platform/backup/backup.env` (the settings file, mode 0600):

```
BACKUP_KEEP_DAILY=7        # at least 1
BACKUP_KEEP_WEEKLY=4
BACKUP_KEEP_MONTHLY=12
```

```bash
vps-platform backup retention --dry-run   # show what would be removed; strictly read-only
vps-platform backup retention             # apply the policy now
vps-platform backup status                # shows the policy and when it last ran
```

**Pruning cannot be undone.** On a repository that already holds many snapshots, run `backup retention --dry-run` before the first nightly backup after an upgrade. If the pruning itself fails, the backup is still saved, `backup status` says so, and the monitor raises a problem so the repository does not grow unnoticed. Snapshots of an application you removed are cut down by the same policy, but their last few days are kept: to erase them from the repository, forget them with Restic directly.

### Keep a copy of the Restic password off the server

Without the password nothing in the repository can be read, even with the S3 keys, so losing the server and the password together loses the backups. Two commands make the copy and prove it:

```bash
vps-platform backup export-key --to ~/recovery.env   # a 0600 copy of the settings; never overwrites a file
# move it off the server (a password manager, an encrypted drive), delete it here, then:
vps-platform backup confirm-key                      # paste your copy (hidden); or: --file recovery.env
```

`confirm-key` compares **your copy** with the real password and records the date only if they match, so the confirmation is a check, not a promise. The password is never printed. `backup status` shows `Password copy: confirmed ...` or `NOT confirmed`, and the monitor raises a problem until it is confirmed. A server set up with `backup setup --from-file` from a settings file that already holds the password (a recovery) is confirmed at once: that password came from outside.

## 4. Publish an application

Caddy is the public entry point and runs only while a route exists. With no route there is no Caddy and ports 80 and 443 stay closed. Plugins publish their own route; to do it by hand:

```bash
bin/vps-platform caddy publish NAME app.example.org container-name:8080
bin/vps-platform caddy status
bin/vps-platform caddy unpublish NAME
```

The upstream is a container name and port on the `vps-platform-proxy` network. The first route starts Caddy, further routes reload it, and removing the last one stops it. Optional settings go in `/opt/vps-platform/caddy/settings.env` (mode 0600): `CADDY_EMAIL` for the certificate contact, and `CADDY_TLS_INTERNAL=yes` to use Caddy's own certificate authority on a test or private network. The host name must already point to the server.

## 5. CouchDB

```bash
bin/vps-platform plugin install couchdb
bin/vps-platform plugin status couchdb
```

`install` creates an administrator account with a generated password in `/opt/vps-platform/apps/couchdb/settings.env` (mode 0600, never printed) and starts CouchDB. It is private: it listens on `127.0.0.1:5984` of the server only (change it with `COUCHDB_ADDRESS` in that file, never to a public address). To reach it from a browser or from Obsidian LiveSync, publish a route: `bin/vps-platform caddy publish couchdb HOST couchdb-app:5984`. Running `install` again keeps the credentials and the data.

The data lives in `/opt/vps-platform/apps/couchdb/data`, so the nightly backup covers it. The restore test starts the restored copy in an isolated container with no network, signs in with the restored credentials and reports how many databases and documents it read back.

## 6. WordPress

```bash
bin/vps-platform plugin install wordpress SITE HOST     # SITE: lowercase letters, digits, hyphens
bin/vps-platform plugin status wordpress
```

The first site also starts the shared MariaDB. Each further site reuses it with its own database, its own database user (rights on that database only, no administrator rights), its own password file and its own files. `HOST` publishes the site through Caddy (HTTPS); without it the site runs with no public route, and running `install` again with a host adds one. You finish each site's setup in the browser. Running `install` again keeps the passwords and the files.

MariaDB has no published port: only the sites reach it, on a private network.

**Import an existing site.** Bring a site from another host: its database dump and its files.

```bash
vps-platform plugin install wordpress SITE HOST        # an empty site first
vps-platform plugin run wordpress import SITE export.sql.gz site.tar.gz
# an export split in two files: list the dumps in order, the archive last
vps-platform plugin run wordpress import SITE structure.sql.bz2 data.sql.bz2 site.tar.bz2
vps-platform plugin run wordpress wp SITE search-replace 'https://old.example' 'https://new.example' --skip-columns=guid
```

Put the files on the server where the operator can read them (for example `/home/ops/import`). The dump can be plain, `.gz`, `.bz2` or `.xz` (give several dumps, in order, when the host split the export into a structure file and a data file), and so can the tar archive (zip is refused: convert it to tar). The formats are checked from the file contents, **before** anything is touched: a file that is not SQL, not a tar or a zip never empties a database. The import then:

- detects the **table prefix** of the dump (`wp_`, `xyz_`...) and keeps it in the site's settings, so backups and recoveries use it too;
- loads the database as the **site's own database user**, without the `CREATE DATABASE`, `USE` and `DEFINER` clauses of the old host;
- takes a **complete site** (WordPress core, plugins, themes, uploads) from the archive, found even inside a folder such as `public_html/`, but keeps this platform's `wp-config.php`, so the old host's database credentials never arrive. If the archive has only a `wp-content` folder, only that is replaced;
- warns about old-host paths in `.htaccess` and `.user.ini`.

A site that already has data is **refused** unless you add `--replace`. Even then nothing is lost: the current database and files are kept in `apps/wordpress/import-previous/SITE-DATE/` (delete it when you no longer need it), and if the database import fails the previous database is put back. The site is stopped while it imports, and the next backup includes the imported site. Change the address afterwards with the `search-replace` command above (try it with `--dry-run` first).

**WP-CLI.** Run any WP-CLI command on one site:

```bash
vps-platform plugin run wordpress wp SITE plugin list
vps-platform plugin run wordpress wp SITE option get siteurl
vps-platform plugin run wordpress wp SITE search-replace 'https://old.example' 'https://new.example' --skip-columns=guid
vps-platform plugin run wordpress wp SITE core update
```

Each command runs in a short-lived `wordpress:cli` container, as the operator, with that site's files and its own database user only: it cannot read another site's database, publishes no port and is not on the proxy network. The command's exit code is passed on, so it works in scripts. Change the image with `WORDPRESS_CLI_IMAGE` in `apps/wordpress/settings.env`.

**Backup.** The live MariaDB files are never copied (a copy of a running database is not consistent). Before each backup the plugin writes one consistent dump per site (`apps/wordpress/dumps/SITE/db.sql`, with the user's grants), then the platform saves the dumps, the site files and `inventory.txt`. If a dump fails, WordPress is not saved that night and `backup run` reports it; other applications are still saved. Each site has its own dump, so one site can later be restored without touching the others; that recovery procedure is not written yet.

```bash
bin/vps-platform backup inventory wordpress   # sites, hosts, databases in the latest snapshot, read from the repository
```

The restore test imports each restored dump into a throwaway MariaDB with no network and reports the tables and the address it read back for every site.

## 7. Odoo

```bash
bin/vps-platform plugin install odoo [HOST]
bin/vps-platform plugin status odoo
```

This installs a fresh Odoo (image `odoo:19.0`) with its own PostgreSQL (`postgres:16`). It is private (`127.0.0.1:8069`, change it with `ODOO_ADDRESS` in `apps/odoo/settings.env`); give a `HOST` to publish it through Caddy (HTTPS). Open the address and create the database in the browser with the **master password** that `install` generated in `apps/odoo/settings.env` (never printed). Running `install` again keeps the passwords, the databases and the files.

To stop anyone creating, copying, dropping or downloading databases from the browser once yours exists, set `ODOO_LIST_DB=no` in `apps/odoo/settings.env` and run `install` again (Odoo restarts; the manager page stays visible but its operations are refused).

**Your own addons.** Put them in `/opt/vps-platform/apps/odoo/addons` (inside the container this folder is `/mnt/extra-addons`, which is the path you see in `odoo.conf`). A repository of modules can simply be cloned there, as the operator:

```bash
cd /opt/vps-platform/apps/odoo/addons
git clone URL my-addons                 # each module is a folder with a __manifest__.py
vps-platform plugin install odoo        # adds the folder to addons_path and restarts Odoo
```

Every folder under `addons/` that holds modules is added to `addons_path` automatically (hidden folders such as `.git`, folders with no module and names with spaces are left out, and the skipped ones are reported). A module placed directly in `addons/` works too. After a `git pull` that adds modules to a repository already listed, restart Odoo; after a new clone, run `plugin install odoo` again. Then, in Odoo with developer mode on, use "Update Apps List". A module that needs a Python package (for example `openai`) needs it in the **image**: add it to the requirements file the image is built from, and build the image again; cloning does not install packages. Whatever is in `addons/` is part of the nightly backup, including the `.git` folders (so their remote addresses).

**A custom Odoo image.** If your addons need Python packages (`openai`, `lxml`...), build an image of your own. Its recipe lives in `apps/odoo/image/` (a `Dockerfile` and `addons-requirements.txt`), so it is part of the backup:

```bash
vps-platform plugin run odoo image-init       # creates apps/odoo/image/ from a template
# edit apps/odoo/image/addons-requirements.txt (the packages your addons need)
vps-platform plugin install odoo              # builds the image, then restarts Odoo with it
vps-platform plugin run odoo image-pins       # prints the lines that make a rebuild repeatable
```

The platform builds the image when it is missing on the server or when the folder changed, and names it after the content (`odoo-local:3f9a1c2d4e5b`): change a package, and the name and the build change; leave it alone, and nothing is rebuilt. Odoo's data is untouched by an image change. When the folder has a `Dockerfile`, it replaces the `ODOO_IMAGE` setting.

**Repeatable builds.** A rebuild on a new server downloads the base image and the packages again, so unpinned versions may differ from the first build. The platform warns about it; `image-pins` prints the base image digest to put after `FROM` and the installed version of each package to pin with `==`. The inventory of each backup records the image name, the recipe and its base, and the version of every addon module (`backup inventory odoo`).

**Recovery.** `vps-platform restore` puts the recipe folder back, builds the same image and starts Odoo with it. A server with no internet access cannot build: the base image and the packages must be reachable. The restore check refuses a backup that ran a built image but lost its recipe.

The filestore is in `apps/odoo/filestore`. PostgreSQL has no published port and keeps its data in a Docker volume.

**Backup.** PostgreSQL's live files are never copied. Before each backup the plugin writes one consistent dump per database (`apps/odoo/dumps/DATABASE.dump`), then the platform saves the dumps, the filestore, the addons, the settings and `inventory.txt` (databases, host, Odoo and PostgreSQL versions, addon commits). If a dump fails, Odoo is not saved that night and `backup run` reports it. `backup inventory odoo` shows the inventory of the latest snapshot, read from the repository. The restore test loads each dump into a throwaway PostgreSQL with no network and reports the users, partners, installed modules and company it read back.

Migrating an existing Odoo and recovering one from backups stay in `odoo-vps`.

## 8. Recover a server

When a server is lost, rebuild it from the backup repository on a new Ubuntu 24.04 VPS:

```bash
# 1. As root on the new VPS
curl -fsSL https://raw.githubusercontent.com/guepe/vps-platform/main/install.sh | sudo bash
sudo vps-platform init --user NAME --ssh-key 'ssh-ed25519 AAAA...'

# 2. As the operator: give it the repository settings of the old server
vps-platform backup setup --from-file backup.env     # the copy of the old backup.env you kept
vps-platform restore --list                          # what the repository holds
vps-platform restore                                 # rebuild every application
```

You need the old server's `backup.env` (the Restic password and the S3 keys): **keep a copy outside the server**, because without the password nothing can be read back. Restore also needs the Caddy settings if you changed them (`caddy/settings.env` is not part of the backup).

`restore` reads each application's latest snapshot from the repository, puts the files back and lets the plugin finish: CouchDB starts again, WordPress starts a new MariaDB, re-creates each site's database user and imports its dump, Odoo does the same with PostgreSQL. Public routes are published again. It **never overwrites**: an application whose directory already holds files is skipped. Use `--app NAME` for a single application and `--snapshot ID` (with `--app`) for an older snapshot. If one step fails, fix the cause and run `vps-platform plugin run NAME restore`: it is safe to repeat, and a database that already has data is not touched. A recovery that was **interrupted** while loading a database (power cut, killed process) is detected on the next run: the half-loaded database is dropped and loaded again from its dump, so the data is complete.

`restore` ends with the list of what a recovery does not bring back and that is still missing on this server: the nightly backup and monitor timers (`sudo vps-platform backup schedule --user NAME`, `sudo vps-platform monitor schedule --user NAME`), the monitor settings and Telegram token, the Caddy settings, and the DNS of the published hosts. Nothing is listed that already exists. DNS must point to the new server before the HTTPS certificates can be issued. After a recovery, run `backup run` and `backup restore-test` to prove that the new server is itself a good source.

## 9. Monitor

```bash
vps-platform monitor run --details          # every check, now
sudo vps-platform monitor schedule --user NAME   # every 5 minutes, from systemd
vps-platform monitor status                 # the problems open right now
```

Each run checks the disk, memory and load; every installed application through its own `plugin status`; every published route over HTTPS (any answer below 400, or 401/403, is fine; no answer or 5xx is a problem); that Caddy runs while routes exist; the age and result of the last backup and restore test; and that the nightly backup timer is active.

It alerts **only when something changes**: one message when a problem appears, one when it is resolved, and `still open` lines in the terminal in between, so a long outage is not a stream of messages. Once a day (07:30 by default) a short report says how many checks passed. If that report stops arriving, the monitor itself has stopped.

Notifications use a short event title, a `Server:` line and a plain explanation.
For example, `🔴 CouchDB stopped` includes a status-check command;
`✅ CouchDB recovered` describes the cleared incident without repeating the
old failure as if it were current. Missing backup scheduling is a configuration
warning (`⚠️ Nightly backups not scheduled`) with a command including the
operator's `--user` argument. It does not claim that a manual backup succeeded.
The daily report counts **passed** checks separately from open issues (for
example, `8 checks passed · 1 issue`), followed by short issue summaries.
`monitor test` is explicitly labelled `🧪 Telegram notification test` and
`Test message only — no incident.` These messages remain in English; detailed
CLI checks and saved incident diagnostics remain available for troubleshooting.

Alerts always print; to also receive them on Telegram, put these keys in a `0600` file and load it:

```bash
# monitor.env
TELEGRAM_BOT_TOKEN=123456:ABC...        # from @BotFather
TELEGRAM_CHAT_ID=123456789
# optional: MONITOR_DISK_THRESHOLD=85  MONITOR_RAM_THRESHOLD=90  MONITOR_LOAD_FACTOR=1.0
#           MONITOR_BACKUP_MAX_AGE_HOURS=26  MONITOR_RESTORE_MAX_AGE_DAYS=35
#           MONITOR_DAILY_REPORT=07:30 (or off)  MONITOR_TIMEZONE=Europe/Brussels
vps-platform monitor setup --from-file monitor.env
vps-platform monitor test
```

The token goes to Telegram through a curl configuration read from standard input, so it never appears in a command line or in the output. `sudo vps-platform backup schedule` installs the nightly backup and a restore test on the 1st of each month; without a scheduled restore test, the "restore test too old" alert would have no way to clear. A restore test that never ran is shown as a note, not an alert.

**Delivery failures.** A Telegram notification is acknowledged only after a
successful HTTP response containing JSON `"ok": true`. Transport errors, HTTP
errors and invalid or rejected API responses make `monitor test` fail.
`monitor run` continues its checks but exits nonzero if any notification fails;
`monitor status` shows both the actual open problems and the last run's delivery
failure. Pending alerts, resolutions and daily reports are retried on the next
run (automatically only if the monitor is scheduled). Successful notifications
are not resent just because another notification failed.

The monitor reconciles current health with acknowledged incidents, rather than
keeping an event history: an incident that clears before its first alert is
accepted produces no orphan resolution. On upgrade, the old incident state seeds
acknowledgements once to avoid resending every existing alert. With no Telegram
configured, terminal-only operation is unchanged. Delivery is not exactly-once:
if Telegram accepts a message but the response is lost, a retry can duplicate it.

## 10. Update the images

```bash
vps-platform update --check          # pull the images and say what is out of date; recreate nothing
vps-platform update                  # update every application that is behind
vps-platform update wordpress        # one application
```

For each application the plugin lists its images and the platform pulls them. What matters is whether the **running** services use an older image than the one now on the server: that comparison survives a `--check`, so an update you only looked at is still reported afterwards. For an application that is behind, the platform checks that it is healthy, **takes a backup of it**, lets the plugin recreate its services, and checks the status again. Before recreating, it keeps the image being replaced under the tag `vps-platform-previous:NAME` (one per image, the latest; Docker deletes an untagged, unused image at once, so the ID alone would not be enough). It prints the previous image IDs, with the command to go back (`docker tag vps-platform-previous:NAME REF`, then `vps-platform plugin run APP update`; for an Odoo image recipe, for an Odoo image recipe, `vps-platform plugin run odoo image-rollback sha256:DIGEST`, which pins the recipe back to the base image it had; the digest is in `updates.log`), and logs them in `updates.log` in the platform directory. Without backups set up it refuses unless you add `--no-backup`.

Tags such as `postgres:16`, `mariadb:11.4` and `wordpress:6-apache` only move within their series, so this never crosses a major version: PostgreSQL, MariaDB or Odoo major upgrades need their own procedure and are not done here. WordPress core, plugins and themes are updated from WordPress or with WP-CLI, not by this command. For Odoo with an image recipe, the update pins the recipe to the new base image and rebuilds (`vps-platform plugin run odoo image-update` does the same by hand); after an Odoo image update, check that your modules still load, and update them from Odoo if needed. The previous image stays under its `vps-platform-previous` tag until you remove that tag (`docker rmi vps-platform-previous:NAME`), which is what makes the way back possible.

## 11. Remove an application or a WordPress site

```bash
vps-platform remove wordpress blog              # only shows the plan
vps-platform remove wordpress blog --confirm blog
vps-platform remove couchdb --confirm couchdb   # a whole application
```

Without `--confirm` nothing changes: the platform describes what it would do and prints the exact command. With it, the platform first takes a **final backup** of the application (refused without one unless you add `--no-backup` and no backups are set up), then the plugin stops and deletes what runs (containers, the Odoo database volume, a WordPress site's database and user) and unpublishes the routes. **Files are moved, not deleted**, to `removed/NAME-DATE/` in the platform directory: delete that folder yourself when you are sure.

Removing a whole application also saves a small **marker** in the repository, so a later `vps-platform restore` does not bring it back: `restore --list` shows it as removed, and `restore --history NAME` lists its snapshots, any of which can still be restored with `restore --app NAME --snapshot ID`. Removing one WordPress site needs no marker: the platform takes a new backup of WordPress right after the removal, so its newest snapshot no longer contains the site and a recovery does not bring it back. Only WordPress has items: `remove odoo foo` or `remove couchdb foo` is refused (these applications go whole, with `remove NAME`). The earlier snapshots of what you removed stay in the repository and are only cut down by the retention policy (see "Retention" in the backup section), which keeps the last few days of each application: removing something here does not erase it from the backups at once.

## 12. Harden access (optional)

`harden` hardens the server's own access, one step at a time. A step shows its plan and changes nothing unless you add `--apply`, and it refuses whenever it could lock you out.

```bash
sudo vps-platform harden status                       # what sshd applies now
sudo vps-platform harden ssh --user ops               # the plan
sudo vps-platform harden ssh --user ops --apply       # forbid passwords and root login
sudo vps-platform harden ssh --undo --apply           # put it back
```

`harden ssh` needs a valid authorized key for the named operator and, to forbid root login, a `sudo` right for that operator (or `--keep-root-key` to let root in with a key only). It writes `/etc/ssh/sshd_config.d/00-vps-platform.conf`, which is read before cloud-init's files, runs `sshd -t`, checks that the setting is really the one sshd applies, and only then reloads SSH. If anything fails, the file is taken back. Keep a second session open and log in again as the operator before closing the first.

### Sudo, Tailscale, firewall

```bash
sudo vps-platform harden sudo --user ops --apply           # passwordless sudo (also: init --sudo)
sudo vps-platform harden tailscale --hostname my-vps --apply   # the auth key is typed hidden
sudo vps-platform harden firewall --apply                  # UFW + Fail2ban, SSH/HTTP/HTTPS open
sudo vps-platform harden firewall --close-public-ssh --confirm close-ssh --apply
```

- `harden sudo` writes `/etc/sudoers.d/90-vps-platform-NAME`, checked by `visudo -c`. It is off by default; `--undo --apply` removes it.
- `harden tailscale` installs Tailscale from its official repository if needed. The auth key is typed hidden (or read from `--auth-key-file`), kept in a `0600` file, never printed, and deleted afterwards. The host name is validated.
- `harden firewall` allows SSH, HTTP and HTTPS **before** switching UFW on, denies the rest, and sets a Fail2ban jail for SSH (Tailscale addresses are never banned). Closing the public SSH port needs Tailscale connected and `--confirm close-ssh`; SSH then stays open on the Tailscale interface only. Ports published by Docker bypass UFW: the platform publishes only Caddy's 80 and 443.
- To open the public SSH port again (from the console or over Tailscale): `sudo ufw delete allow in on tailscale0 to any port 22 proto tcp` then `sudo ufw allow 22/tcp`. Fail2ban bans an address after 5 failed logins; `sudo fail2ban-client unban ADDRESS` lifts it.
- A sensible order on a new server: `init --sudo`, `harden tailscale`, check you can log in over the tailnet, `harden ssh`, `harden firewall`, then `--close-public-ssh` if you want.

## Settings

| Variable | Default | Purpose |
| --- | --- | --- |
| `VPS_PLATFORM_DIR` | `/opt/vps-platform` | Platform directory |
| `VPS_PLATFORM_NETWORK` | `vps-platform-proxy` | Shared proxy network |

Use the same values for `init` and `status`.

## Rehearsal

`tests/e11-rehearsal.sh` rehearses `update` (with a stub Docker); `tests/e10-rehearsal.sh` rehearses the monitor with a fake Telegram API and fake routes.

`tests/e9-rehearsal.sh` rehearses `restore` in a container; `tests/e8-install.sh` rehearses `install.sh`.

`tests/e7-odoo.sh` does the same for Odoo (create a database, sign in, restart, dump, restore).

`tests/e6-wordpress.sh` does the same for two WordPress sites on one MariaDB.

`tests/e5-couchdb.sh` runs the CouchDB plugin against the local Docker daemon, in a temporary directory with its own network (needs Docker).

`tests/e1-rehearsal.sh` runs `init` and `status` in a disposable Ubuntu 24.04 container (needs Docker). It does not replace a rehearsal on a real VM, which also covers systemd and an actual SSH login.
