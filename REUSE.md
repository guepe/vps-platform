# Reuse register

[Project home](README.md) · [Français](REUSE.fr.md)

VPS Platform draws on earlier work. This register records, piece by piece, what came from where, what was reviewed before it was brought over, and what was changed. `odoo-vps` and this project are both MIT licensed with the same copyright holder; the original MIT notice stays with any code taken from it.

## Code brought over

| Piece here | Origin | Review | Changes |
| --- | --- | --- | --- |
| `init_ensure_docker` in `lib/init.sh` (official Docker apt repository, Compose plugin) | [`legacy/scripts/bootstrap.sh`](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/legacy/scripts/bootstrap.sh) at `8ac72c0` | 2026-12-07. Kept: the apt repository setup and the `docker` group. Defects found: it copies `/root/.ssh/authorized_keys` over the operator's file, runs a full `apt upgrade` unasked, configures UFW and Fail2ban (outside the first milestone), and only checks that `docker` exists, not Compose. | Adds one explicit key only when it is missing and never overwrites; no upgrade; no firewall (planned as the optional access epic); installs when Compose is missing; apt runs non-interactively. |

## Ideas only, no code copied

- **Backup and restore tests** (`scripts/platform-backup.sh`, `scripts/platform-restore-test.sh` in `odoo-vps`): the lessons recorded in [HANDOFF.md](HANDOFF.md) were kept — a restore test must fetch from the remote repository, and each expected component is checked independently of the archive manifest. `lib/backup.sh` implements them from scratch: the repository is directly in S3, restores use `--no-cache`, and expected paths come from the platform.
- **Settings and access hardening** (a post-install script from the MiniSh project, same holder): reading a settings file line by line without `source`, input validators and lock-out guards. `lib/settings.sh` reimplements the first. Two defects were noted for the access epic: the SSH hardening checks for a key of any user rather than the operator's, and its configuration file is read after cloud-init's.

## Not reviewed yet

Review each of these on its own before bringing it over: `platform/couchdb/compose.yaml` (CouchDB plugin), `scripts/check-platform.sh`, `platform/caddy/Caddyfile.example` (the Caddy configuration here is generated on demand instead), and `platform/REPRISE.md` (recovery of an existing installation stays in `odoo-vps`).

When a new piece is reused, add a row to the first table in the same commit.
