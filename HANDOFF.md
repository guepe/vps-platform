# Project handoff

[Français](HANDOFF.fr.md) · [Plan and acceptance criteria](PLAN.md)

## Decisions to carry forward

VPS Platform is a new, independent repository. `odoo-vps` stays the reference for existing deployments and their recovery procedures. Review and reuse proven code in small pieces, with the original MIT attribution. Use tracked examples as references and keep local configuration, credentials and data in their original environment.

The legacy workflow was easy to understand because one step provisioned Ubuntu and another deployed the application. Keep that split, with Bash and Docker Compose. Initialization manages a Linux operator account and an explicit SSH public key. Plugins manage their own app and database users. On rerun, preserve existing SSH keys, ownership, permissions and configuration. [Legacy bootstrap](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/legacy/scripts/bootstrap.sh) · [Legacy deployment](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/legacy/scripts/deploy.sh)

The foundation must work with zero installed applications. It owns Docker, the platform directory and the shared proxy network. Caddy is available when a plugin publishes a route. Application secrets, database networks and initialization belong to each plugin. Use a short, explicit list of built-in plugins. The older checks and default Caddy route assumed Odoo, which is the dependency this project removes. [Previous configuration check](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/scripts/check-platform.sh) · [Previous Caddy example](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/platform/caddy/Caddyfile.example)

## Decisions for the backup and operations work

- The foundation coordinates backup scheduling, locking, checksums, Restic storage and isolated restore tests. Each plugin defines its data and the evidence that it can be restored. Keep stopped applications with existing data in the backup inventory.
- Show the latest successful off-server copy and the latest successful restore from S3 as separate results. The legacy scheduled `latest` test selects the local copy. A test of remote recovery must retrieve the chosen backup from the remote repository before testing it. [Backup script](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/scripts/platform-backup.sh) · [Restore test](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/scripts/platform-restore-test.sh)
- Check each expected component independently of the archive manifest so an omitted application cannot silently pass. Use project-specific Docker names and a dedicated repository for test backups. [Original completeness check](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/scripts/platform-restore-test.sh#L108-L150)
- CouchDB recovery includes both data and `local.d`. The HTTP health check confirms the service responds. Read the restored test record with authentication as the acceptance proof. [CouchDB Compose file](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/platform/couchdb/compose.yaml)
- Keep recovery on a replacement VPS distinct from the test that reads restored data. For adoption or migration later, check the old snapshots and secrets from the documented recovery path, with a read-only key for any real backup repository used in a rehearsal. [Original recovery guide](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/platform/REPRISE.md)
- Establish the operator workflow in the CLI first. Document it in English and French side by side. Revisit a terminal UI or translated command output after the CLI has been demonstrated.
- Access hardening (SSH, firewall, Fail2ban, Tailscale) is an optional epic with Could priority, outside the first milestones. Komodo and Periphery are out of scope. Reuse the MiniSh post-install ideas with two corrections: check the named operator's key before disabling password and root login, and write the SSH drop-in with a `00-` prefix so it wins over cloud-init. Add `--dry-run` to `init` later.

## Where to resume

The foundation (`init`, `status`), the plugin framework, Restic backup to S3 with the restore test, Caddy on demand and the three plugins (CouchDB, WordPress, Odoo) are coded, rehearsed in containers and validated on a disposable VM with a test S3 bucket. The backlog and sprint log are in the living document linked from [PLAN.md](PLAN.md). Recovery on a replacement VPS is rehearsed (`vps-platform restore`). Still open: a real Let's Encrypt certificate, a real run of the nightly timer, browser-based setup of WordPress and Odoo, and the optional access-hardening epic. Follow [AGENTS.md](AGENTS.md); report the operator experience, the checks actually run and any remaining VM validation.
