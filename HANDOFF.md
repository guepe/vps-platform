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
- Access hardening remains optional, but is implemented through `harden ssh`, `sudo`, `tailscale` and `firewall` (UFW and Fail2ban). Changes require `--apply`. Check the named operator's key before disabling password and root login, and use the `00-` SSH drop-in so it wins over cloud-init. `init` now supports `--dry-run` and optional passwordless sudo with `--sudo`. Komodo and Periphery remain out of scope.

## Where to resume

### Next session — pause after 2026-12-11 activation

Start here; the detailed rehearsal log below is chronological, so earlier
"not tested", "uncommitted" or "timers disabled" statements may have been superseded.

- **Repository:** published release baseline `v0.1.0` is `b9f3c94`. Telegram
  fixes, wording, tests and operator guides are committed as `028a490`.
  The README/handoff reconciliation is recorded in the accompanying documentation
  commit. The operator explicitly authorized pushing these commits to
  `origin/main` (GitHub); no new release or tag movement was requested.
  Check `git status` and the remote branch when resuming rather than assuming
  the old eight-file uncommitted state still exists.
- **Test VM:** `ubuntutemplate`, Ubuntu 24.04.5, operator `phde`,
  LAN `192.168.0.211`, Tailscale `100.77.77.110`. Use an already authorized SSH
  key from the execution environment; never put private keys in the thread.
  Verified ED25519 host fingerprint:
  `SHA256:LskVgnoV1fYy9Y+nbczR/q+KUpvk4jd2o3U+kkUGIVs`.
- **Access:** key-only SSH, root login forbidden; UFW and Fail2ban active.
  LAN and Tailscale SSH are allowed. The tailnet-only experiment was rolled
  back: do not assume port 22 is restricted to Tailscale. Sudo is now managed by
  `/etc/sudoers.d/90-vps-platform-phde`; the temporary rehearsal grant is gone.
- **Applications:** only CouchDB is installed, healthy, bound to
  `127.0.0.1:5984`. No public application route/certificate was configured.
- **Backup:** dedicated test repository `s3://vps-test-platform/restic`,
  `eu-west-1`. Last verified full backup/retention and restore succeeded through
  systemd; restored snapshot `cf48539f`. These are last verified results,
  not a claim about future scheduled runs.
- **Secrets stay on the VM:** input `/opt/vps-platform/backup.env`,
  operational `/opt/vps-platform/backup/backup.env`, Telegram input
  `/opt/vps-platform/telegram.env`, operational
  `/opt/vps-platform/monitor/settings.env` (all checked/protected as `0600`).
  Do not print, source as shell code, or copy their contents into Git.
- **Running schedules, explicitly authorized:** daily backup at 03:00 UTC
  (+0–15 min), monthly restore on day 1 at 04:30 UTC (+0–1 h), monitor every
  five minutes. VM timezone `Etc/UTC`. They remain active during the pause,
  writing/pruning the test repository and sending Telegram notifications.
  The first natural monitor tick at 16:15:01 UTC passed with no open problems.
- **Monitor version:** VM and workspace use the delivery fix plus clearer
  English messages from `028a490`, not the untouched `v0.1.0` code. Current SHA-256:
  `8f525857453756e856e81abeaffedaf3c2fa7a83fb5a8cdba7f3f1e9fd6e8792`.
  The operator validated the new format. Rollback copies and live test evidence
  are in the `/var/tmp/vps-platform-monitor-*` directories named below; retained
  restored application data also contains secrets and is not an off-server backup.
- **Checks:** 119 monitor checks passed locally and in a VM-hosted container;
  real Telegram outage/recovery and retries passed on the VM; all 41 shell files
  passed syntax/ShellCheck. The full 12-script pass predates these monitor
  changes; the other 11 scripts were not rerun afterwards. Handoffs, operator
  guides and the living Scrum backlog have been updated.

Next session, inspect state before making changes: `vps-platform status`,
`vps-platform backup status`, `vps-platform monitor status`,
`systemctl list-timers --all --no-pager 'vps-platform*'` and the backup/restore/
monitor service results and timestamps. Check whether the real overnight run
succeeded and which snapshot was restored; do not rerun a pruning backup just
to discover its status. Then review commits since `v0.1.0` and any later local
changes. The requested publication covers this monitor/documentation work only;
further changes, releases or deployment to any other server need their own approval.
Still open: sustained scheduling observation/reboot, the monthly calendar
trigger, a test domain for real Let's Encrypt, Tailscale package installation
on a VM without it, and the Fail2ban-readiness follow-up. Do not reset the VM,
disconnect Tailscale or disable the now-authorized schedules without a new request.

The foundation (`init`, `status`), the plugin framework, Restic backup to S3 with retention and restore tests, whole-server recovery (`restore`), Caddy on demand, monitoring, and the three plugins are implemented. The previous handoff reports container rehearsals and validation on a disposable VM with a test S3 bucket; these are historical results, not checks rerun during the closure review.

The review fixes cover invalid item removal, a new backup after site removal, retrying interrupted database imports, Odoo `image-rollback`, and read-only retention previews with a repository check before pruning. Later commits add `init --dry-run`, `init --sudo`, optional access hardening and recovery instructions for public SSH and Fail2ban bans. Commit `0cf823e` records a VM-discovered SSH SIGPIPE fix. Commit `b9f3c94` records a Docker 29 VM finding: updates now tag the replaced image as `vps-platform-previous:NAME` so it survives for rollback.

The local `v0.1.0` tag points to `b9f3c94`. GitHub confirms the [published release](https://github.com/guepe/vps-platform/releases/tag/v0.1.0), published at `2026-12-10T07:26:10Z` (`gh release view v0.1.0 --repo guepe/vps-platform`). The installer still defaults to `main` and accepts `VPS_PLATFORM_REF` to select a tag. Do not move the existing tag to include documentation changes.

## v0.1.0 closure checks

Checks run during this documentation reconciliation:

- `bash -n`: passed on all 41 shell entry points, libraries, plugins and test scripts, including `install.sh`.
- `shellcheck -x`: passed on the same 41 files.
- All 12 local rehearsals exited 0 on Docker Desktop server `29.10.1`, invoked with `bash`: `tests/e1-rehearsal.sh`, `tests/e2-rehearsal.sh`, `tests/e3-rehearsal.sh`, `tests/e4-rehearsal.sh`, `tests/e5-couchdb.sh`, `tests/e6-wordpress.sh`, `tests/e7-odoo.sh`, `tests/e8-install.sh`, `tests/e9-rehearsal.sh`, `tests/e10-rehearsal.sh`, `tests/e11-rehearsal.sh`, `tests/e12-rehearsal.sh`. E5–E7 exercised real application containers, imports, recovery, updates and removal using disposable resources. The other scripts include local Restic repositories and simulated external services; none of this pass used S3, a real Telegram API or a real Ubuntu VPS.
- The living backlog linked from [PLAN.md](PLAN.md) is now accessible. Its epic summary, roadmap summary and closure question have been reconciled with the detailed story statuses; PO acceptance has not been inferred.

### Tag-pinned foundation rehearsal on the disposable VM

On 2026-12-10, the operator provided SSH access and temporary passwordless sudo on
`ubuntutemplate` (Ubuntu 24.04.5, operator `phde`). The machine initially had no
platform or Docker; Tailscale was already connected and `ufw status` was inactive.
An active `ufw` systemd unit alone does not mean packet filtering is enabled.

- Downloaded `install.sh` from the public `v0.1.0` tag, checked its SHA-256 against
  the reviewed workspace copy, and ran it with `VPS_PLATFORM_REF=v0.1.0`.
  The installed `.installed` marker reports that tag.
- Ran `vps-platform init --user phde --ssh-key FILE --dry-run` without sudo before
  provisioning. Account identity, authorized-key hash, home/SSH permissions,
  package inventory and platform paths matched before and after the preview.
- Ran `sudo vps-platform init --user phde --ssh-key FILE`, then opened a new SSH
  session as `phde`. `vps-platform status` passed all four checks and reported
  `Platform ready · no applications installed`.
- A second initialization preserved the account identity, authorized-key hash,
  permissions, installed package versions, proxy network ID, Docker repository
  configuration and temporary sudoers-file hash. A further non-root dry run on
  the ready platform preserved the same checked state. The original
  `authorized_keys` file was unchanged across both initialization runs.
- Confirmed zero Docker containers, an empty applications directory, no Caddy
  configuration and no `vps-platform*` systemd timers. Docker is `29.10.1`,
  Compose `v5.8.1`, Restic `0.16.4`. Tailscale remains connected and UFW inactive.

Comparison evidence is on the test VM in
`/var/tmp/vps-platform-rehearsal.BPUqI1`; it is not an off-server backup.
The operator's temporary `/etc/sudoers.d/90-vps-platform-rehearsal` grant remains
in place for subsequent rehearsals and must be removed when they finish.
Docker-group membership also grants administrative-equivalent access.
At this foundation stage, no application, S3 repository, Telegram token, public
route or access-hardening step was configured. The subsequent Tailscale test is
recorded below.
The runner used for that stage could not edit the backlog. These rehearsal
results were subsequently transferred to its Delta journal row alongside the
Telegram fix, with story statuses, roadmap and open questions reconciled.

### Tailscale reauthentication on the VM

With explicit operator approval and a supplied `0600` auth-key file, verified
a new LAN SSH session and passwordless sudo, then ran `sudo tailscale logout`.
The backend became `NeedsLogin`. The platform preview announced joining without
applying it; `sudo vps-platform harden tailscale --hostname ubuntutemplate
--auth-key-file FILE --apply` then succeeded. The backend returned to `Running`
with no health warnings and IPv4 `100.77.77.110`. Repeating the platform command
reported the existing connection kept as is. The supplied key file was removed
and its absence checked; its contents were never printed.

A fresh LAN SSH session and the zero-application platform status still pass.
SSH listens on all IPv4/IPv6 addresses, and UFW remains inactive. A fresh SSH
connection to the Tailscale IP from the current runner timed out; this runner
has no `tailscale` executable. The operator subsequently confirmed a successful
SSH connection from their Mac to `100.77.77.110`. This is operator-reported
end-to-end tailnet evidence, not a successful connection from the runner.
This test proves reauthentication after logout, not package
installation on a machine without Tailscale.

### SSH and firewall rehearsal on the VM

With operator approval, applied SSH hardening and the default firewall workflow,
without closing public/LAN SSH. Held a separate SSH control connection during
each first apply, with rollback through that connection on command failure.

- SSH preview left the platform drop-in absent. Apply passed `sshd -t`, reloaded
  the real SSH service and produced effective settings `PasswordAuthentication
  no`, `KbdInteractiveAuthentication no`, `PermitRootLogin no`. Existing
  `authorized_keys` was unchanged. Reapply succeeded. Fresh LAN SSH sessions as
  `phde`, passwordless sudo and platform status passed afterwards.
- Firewall preview kept UFW inactive. Apply installed Fail2ban, activated UFW
  with incoming denied and outgoing allowed, and allowed TCP 22, 80 and 443 in
  IPv4/IPv6. A second apply left the UFW rule-file and Fail2ban jail-file hashes
  unchanged. Fresh LAN SSH sessions passed after both applies.
- Fail2ban's configuration test passed; the real `sshd` jail reports maxretry 5,
  findtime 600 seconds, bantime 3600 seconds, and ignored loopback/Tailscale
  ranges. No brute-force or real ban/unban test was run.
- A query immediately after the second Fail2ban restart briefly failed because
  its control socket was not ready. A subsequent fresh-session check confirmed
  an active service, `pong` and the expected jail settings. The command does
  not currently wait for Fail2ban readiness; this is a follow-up, not hidden
  by the successful configuration/idempotency checks.

Current VM state: SSH hardened, UFW and Fail2ban active, TCP 22 still allowed
on all interfaces, Tailscale connected, temporary rehearsal sudo still present,
zero applications. The operator confirmed a fresh SSH connection from their Mac
over Tailscale after these changes; the runner did not test that path.
No `--close-public-ssh`, SSH
undo, sudo lifecycle, packet-filtering probe or Internet reachability test was
performed in this pass. Transfer these results to the living backlog as well.

### Restricting SSH to Tailscale: tested, then rolled back

The operator then authorized completing access hardening. Applied
`harden sudo --user phde --apply`, verified root-owned mode `0440`, idempotence
and `visudo -c`, then removed the temporary rehearsal sudoers file. That old
file initially failed `visudo -c` due to its permissions; they were corrected
before removing it. Passwordless sudo now comes from the platform-managed
`/etc/sudoers.d/90-vps-platform-phde`, not the temporary grant.

Applied `harden firewall --close-public-ssh --confirm close-ssh --apply` after
its preview. UFW shows TCP 22 allowed only on `tailscale0` in IPv4/IPv6; 80/443
remain allowed. A fresh LAN SSH connection timed out as expected, while the
retained control connection and Tailscale `Running` status still pass.

Armed transient timer `vps-platform-ssh-rehearsal-rollback.timer` to reopen TCP 22
after ten minutes unless the operator confirmed a **new** Mac tailnet SSH
connection under the restricted rules. No confirmation arrived before the
check-in. The timer had not fired (`LastTriggerUSec` empty, next execution still
in the future), so the retained control session was used to explicitly run
`sudo ufw allow 22/tcp` and stop the timer. Do not treat the timer itself as a
proven automatic rollback.

Final checked state: new LAN SSH and platform-managed passwordless sudo pass;
TCP 22 is open again in IPv4/IPv6, with the additional tailscale0 rules retained.
SSH remains key-only with root login forbidden; UFW, Fail2ban and Tailscale are
active, and the zero-application platform status passes. The temporary sudo grant
is absent. The runner's rehearsal SSH master was closed and
`.vps-rehearsal-ssh.sock` was removed. Tailnet-only restriction is **not** the
current state; repeating it needs a new controlled test and operator confirmation.

### CouchDB and real S3 recovery on the rebuilt VM

On 2026-12-11, inspected `/opt/vps-platform/backup.env` without displaying
credentials: operator-owned mode `0600`, target bucket `vps-test-platform`,
existing Restic password. `backup setup --from-file` reused the initialized test
repository and wrote the operational file to
`/opt/vps-platform/backup/backup.env` (`0600`).

- Installed CouchDB with default private access (`127.0.0.1:5984`), then wrote
  and authenticated a read of `delta_rehearsal_20261211135637/sample`.
- `backup run --app couchdb` succeeded. This is intentionally a partial backup:
  no retention/prune and no update to the full-backup `BACKUP_LAST_OK` indicator.
  The command's repository check against real S3 also passed.
- `backup restore-test --app couchdb --keep` retrieved snapshot `65d03e4c`
  from `s3://vps-test-platform/restic` (`eu-west-1`), without Restic cache,
  verified restored content and authenticated a restored instance: one database,
  one document. Then a separate disposable container using those restored files
  read the exact witness document with restored credentials and compared its
  fields against the original witness. That container had `--network none`
  and no published port, and was removed afterwards.
- `backup retention --dry-run` succeeded against the real test repository and
  reported no removal. It saw the historical test snapshots too; no `forget`,
  prune or full-backup-triggered retention was applied. A read-only preview is
  not proof of the check-before-prune write path.
- Final live status: one healthy CouchDB application, one live application
  container, loopback-only host binding, restore result `ok` for
  `couchdb@65d03e4c`. No backup schedule was enabled.

The retained restored copy is under
`/opt/vps-platform/backup/restore-PDX78j` (restricted backup directory, includes
application secrets); the nonsecret expected witness is
`/var/tmp/vps-platform-rehearsal.BPUqI1/couchdb-witness.json`.
No credentials were printed or copied into Git. Transfer this result to the
living sprint log. Real pruning, Telegram on this rebuilt VM and Let's Encrypt
are still separate acceptance work.

### Full S3 backup, retention and Telegram rehearsal

With explicit operator approval, ran `backup run` against the confirmed test
bucket on 2026-12-11. The repository check and real retention path succeeded:
`BACKUP_LAST_RESULT=ok`, `RETENTION_LAST_RESULT=ok`, full-copy timestamp
`2026-12-11T14:12:43Z`. A subsequent
`backup restore-test --app couchdb` retrieved and verified snapshot `2131263e`
from S3: one database and one document; `RESTORE_LAST_RESULT=ok`.
Unlike the earlier partial run, this establishes the full-backup success
indicator and exercises real retention after a repository check. It does not
rehearse corruption of a remote repository.

The supplied Telegram file was `/opt/vps-platform/telegram.env`, not `.ev`.
It used lowercase variable names and mode `0664`. Restricted it to `0600`,
normalized only the two variable names in a temporary `0600` file and used
`monitor setup --from-file`; the temporary copy was removed afterwards.
The operational settings are `/opt/vps-platform/monitor/settings.env` (`0600`).
Neither token nor chat ID was printed. Real Telegram `getMe` and `getChat`
returned success; a test send was observed with HTTP 200.

For the real incident rehearsal, stopped only CouchDB, ran the monitor twice,
restarted CouchDB through its plugin, and ran the monitor twice again.
An exported test-only `curl` wrapper called the real `/usr/bin/curl` with the
same arguments/stdin and recorded only exit/HTTP statuses to observe delivery.
The final complete cycle recorded one outage request accepted with HTTP 200,
zero duplicate requests for the unchanged outage, one resolution accepted with
HTTP 200 and zero duplicate resolution requests. This is instrumented transport
evidence; the operator subsequently confirmed receipt of these messages.
CouchDB is healthy again.

The first instrumented incident attempt failed at transport level (HTTP `000`);
safety cleanup restarted CouchDB, and a subsequent cycle passed as above.
Defect found in the released code: `monitor_telegram` neither checks HTTP/API success nor
propagates delivery failure reliably, while incident state is persisted even
when sending fails. A failed alert may therefore be suppressed on the next run;
the daily-report marker has a similar delivery concern. Do not equate the
successful second cycle with reliable retry behavior during an outage.

The subsequent fix and its acceptance evidence are recorded below.

No recurring timers were installed. The monitor intentionally still reports
`no nightly backup is scheduled` and exits 1 for that open issue; it no longer
reports a CouchDB failure. Nightly backup, monthly restore-test and monitor
scheduling need a separate decision for this test VM. Real Let's Encrypt remains
open; receipt of the original Telegram cycle was confirmed by the operator.
Transfer these results and the follow-up defect to the living backlog.

### Telegram delivery fix after v0.1.0

Implemented HTTP plus JSON `ok: true` acknowledgement, nonzero delivery failures,
separate observed/acknowledged incident state, retries on subsequent runs and
daily-report markers written only after successful delivery. Status stays true
to current application health and separately reports a delivery failure.
Successful notifications are not replayed because another send failed.
An unsent incident that clears is coalesced; this is not an event-history queue.
Old incident state seeds acknowledgements once on upgrade.

Validation:

- Bash syntax and `shellcheck -x` passed across all 41 shell files; documentation
  links/anchors and `git diff --check` passed.
- `bash tests/e10-rehearsal.sh` passed on Docker Desktop and on the Ubuntu VM.
  The final staged VM run passed **100 checks**, including transport/HTTP/API
  failures, malformed/empty responses, nonboolean `ok`, alert and resolution
  retries, independent acknowledgements, migration, daily retry and terminal-only
  operation. The other eleven rehearsals were not rerun for this fix.
- Installed the checked monitor file on the disposable VM, preserving its original
  at `/var/tmp/vps-platform-monitor-fix.ZHkB1M/monitor.sh.original`.
  This VM now runs `v0.1.0` plus the uncommitted monitor fix, not an unchanged
  published release. Installed file SHA-256:
  `41ecd65c7951c89993691905ba7981278bb8eccc615dbf2410e9fcbc03edd351`.
- Real VM cycle: stopped CouchDB, forced sending to an unused loopback port
  (curl exit 7/HTTP `000`), confirmed the incident observed but unacknowledged,
  retried against real Telegram (HTTP 200 plus API acceptance), then confirmed
  no duplicate. After restarting CouchDB, forced a resolution send failure,
  confirmed healthy observed state with pending resolution, retried successfully,
  and confirmed no duplicate. A test-only curl wrapper preserved stdout/exit
  status and logged only event kind and status in the staged directory.

CouchDB is healthy, no delivery failure remains pending and recurring timers
are still absent (the expected nightly-backup warning remains). No S3 operation
was run during this fix. No push or release was made. Delivery is not exactly-once:
an accepted message whose response is lost, or a crash before local acknowledgement
is saved, can be retried and duplicated. Daily retry failure coverage used the
fake API, not a manipulated live daily-report marker.

The living Scrum backlog was updated and checked after reload: US 9.3 status,
the Delta rehearsal/fix journal row, roadmap and open questions. Formal PO
acceptance of the code change has not been inferred from approval to implement it.

### Clearer operator notifications

Applied the operator-approved wording in English: short event titles, a server
line, plain app status and a diagnostic command; positive recovery messages
without repeating the old error; a scheduling warning with the operator's
`--user`; an explicit no-incident test label. Daily reports count passed checks
separately from issues (`8 checks passed · 1 issue` on this VM).
Formatting is shared by terminal notifications and Telegram; incident keys,
diagnostics, acknowledgements and retry behavior are unchanged.

`bash tests/e10-rehearsal.sh` passed locally and on the VM with **119 checks**,
including the delivery regressions. All 41 shell files passed syntax and
ShellCheck. Installed the tested wording on the disposable VM; its monitor
SHA-256 is now `8f525857453756e856e81abeaffedaf3c2fa7a83fb5a8cdba7f3f1e9fd6e8792`.
The preceding delivery-only version is preserved at
`/var/tmp/vps-platform-monitor-wording.MOovUQ/monitor.sh.before-wording`.

Real Telegram accepted the new test message and explicitly labelled scheduling/
daily previews; the real daily marker was unchanged. Then an intentional
CouchDB stop/restart produced `CouchDB stopped` and `CouchDB recovered`,
both API-accepted, with no repeated outage/recovery request on subsequent runs.
CouchDB is healthy again. No S3 operation or timer installation was performed.
Only the absent nightly schedule remains an open monitor issue. The other
eleven rehearsals were not rerun for wording. No push/release was made;
operator documentation and the living backlog were updated.

### Recurring tasks enabled on operator request

The operator explicitly requested activation after validating the notification
format. Ran `sudo vps-platform backup schedule --user phde` and
`sudo vps-platform monitor schedule --user phde` on the test VM.
All three timers are enabled/active and their six service/timer definitions
passed `systemd-analyze verify`. The VM timezone is `Etc/UTC`:

- Daily full backup at 03:00 UTC, with up to 15 minutes randomized delay;
  this writes to `vps-test-platform` and applies retention.
- Monthly isolated restore test on the first day at 04:30 UTC, with up to
  one hour randomized delay.
- Monitor every five minutes. Timers are persistent across missed runs/reboots.

Explicitly started each service through systemd: all ran as `phde`, returned
`ExecMainStatus=0` and `Result=success`. Full backup and retention succeeded at
`2026-12-11T16:14:25Z`; restore test succeeded at `2026-12-11T16:14:32Z`,
snapshot `couchdb@cf48539f`. Monitoring then reported `No problem open.`
CouchDB remains healthy. These are service-execution checks; a reboot, the
overnight/monthly calendar triggers and sustained operation were not rehearsed
in this activation step. The previous decision to leave schedules off is now
superseded by this explicit request.
The first natural monitor trigger was then observed at
`2026-12-11T16:15:01Z` (`LastTriggerUSec` and service start match), with exit 0
and no open problems. Its next calendar trigger was 16:20 UTC.

Evidence recovered from the living backlog (historical, not rerun here):

- US 1.6 (`init --dry-run`): implemented, PO acceptance pending. US 7.1, 7.2 and 7.4 (SSH, firewall, sudo): VM validation recorded, PO acceptance pending. US 7.3: implemented, but installation and initial Tailscale join with a key were not tested on the VM, which was already connected; container tests use fakes.
- The latest review log records all 12 tests passing on the Docker 29 VM, and a fresh-server recovery with operator `ops2` and an older CouchDB snapshot: three applications restored, matching data, subsequent backup and restore test successful. These are no longer untested scenarios.
- `tests/e12-rehearsal.sh` covers real SSH configuration and sudo in a disposable Ubuntu container; Tailscale, UFW and Fail2ban commands are faked. It does not prove a real tailnet connection, packet filtering, SSH reconnection or service reload under systemd.
- The new local pass above confirms the scripts at `b9f3c94` with documentation-only working changes. It does not replace the historical VM evidence or close the remaining live acceptance work.

Remaining acceptance evidence and optional regression rehearsals:

- Obtain PO acceptance for US 1.6 and the recorded SSH, firewall and sudo VM validations.
- Tailscale reauthentication with a key now passes on the VM and tailnet SSH was confirmed by the operator both before and after hardening; installation from an absent package remains open. Keep a second session open. Any repeat of initialization, SSH hardening, firewall, undo or unban flows is a regression rehearsal, not proof that the recorded VM validations never happened.
- Obtain a real Let's Encrypt certificate on a test domain.
- Full S3 backup/retention, Telegram receipt, delivery-failure handling and enabled recurring timers are recorded above. Sustained scheduled operation, reboot behavior and overnight/monthly calendar triggers remain unobserved in this activation step.
- Tag-pinned installation and the zero-application foundation have now been rehearsed as recorded above. Do not republish the existing release or change the default installation reference as part of this review. Any new publication needs explicit approval.

Follow-ups, not promises of `v0.1.0`: major-version PostgreSQL, MariaDB and Odoo upgrades (`update` does not perform them), and WordPress imports other than tar (zip, `.wpress`). Follow [AGENTS.md](AGENTS.md); report actual checks and remaining VM work.
