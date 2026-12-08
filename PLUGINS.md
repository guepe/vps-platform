# Plugin guide

[Project home](README.md) · [Français](PLUGINS.fr.md)

A plugin adds one application to the platform. The foundation owns Docker, the platform directory and the proxy network; a plugin owns its own secrets, database networks and initialization.

## Layout

```text
plugins/NAME/
  plugin.sh      entry point: `install`, `status`, `backup-paths`, and optionally `prepare-backup`, `verify-restore`, `restore`
  compose.yaml   explicit Docker Compose configuration
```

Built-in plugins are an explicit list in `lib/plugins.sh`; a directory that is not in the list is never run. Operators use:

```bash
bin/vps-platform plugin list
bin/vps-platform plugin install NAME
bin/vps-platform plugin status NAME
```

Plugins run as the operator, not as root.

## What the platform gives a plugin

| Variable | Meaning |
| --- | --- |
| `APP_DIR` | The plugin's own directory, `apps/NAME` under the platform directory |
| `PLUGIN_DIR` | The plugin's source directory |
| `PROXY_NETWORK` | The shared proxy network |
| `PLATFORM_DIR` | The platform directory |
| `VPS_PLATFORM_LIB` | The `lib/` directory, to source `settings.sh` and `compose-check.sh` |

`status` must exit non-zero, with a one-line reason on its last line, when the application is not healthy: the monitor relies on it to raise an alert.

`install` must be safe to run again and must keep existing credentials.

`plugin.sh verify-restore` checks the restored data in `RESTORED_APP_DIR` (the platform exports `RESTORE_DIR`, `RESTORED_APP_DIR` and `RESTORE_PROJECT`, a unique name to use for any isolated container); it exits 0 when the data is usable, or 64 when the plugin has no check, in which case the platform only verifies that files came back. An unknown command must exit 64.

`plugin install NAME [ARGS...]` passes the extra arguments to `install` (the WordPress plugin takes a site name and a host).

`plugin.sh prepare-backup` runs just before an application's files are saved. Use it to write a consistent export next to the files, for example a database dump: never save the live files of a database. It exits 0 when done, or 64 when there is nothing to prepare. If it fails, that application is not saved at all (a stale export is never saved as current), and the other applications are still backed up. A plugin that wants a readable inventory in the snapshot writes `inventory.txt` in `APP_DIR` and lists it in `backup-paths`; `backup inventory NAME` prints it from the repository.

`plugin.sh images` prints the image references the plugin uses (one per line; an image built by the plugin is not listed, its base is), and `plugin.sh outdated` prints `REFERENCE RUNNING_ID LOCAL_ID` for each reference whose running services are behind the image now on the server (nothing when all is current; it must exit 0 either way). `plugin.sh update` recreates the services with the images on the server, touching no data, and must be safe to repeat. `vps-platform update` uses the three; `lib/outdated.sh` has the shared comparison.

`plugin.sh remove-plan [ITEM]` prints what `remove` would do, one bullet per line. `plugin.sh remove [ITEM]` takes the application (or the item, for a plugin with several, like a WordPress site) out of service: it stops and deletes what runs, unpublishes the routes, drops its databases and users, and MOVES its files to `$REMOVED_DIR` (set by the platform), deleting nothing. The platform takes the final backup before, and after it either leaves the repository marker (whole application) or takes a new backup (item). A plugin without items exits 65 for `remove-plan ITEM` / `remove ITEM`: the platform then refuses the item.

`plugin.sh restore` runs after `vps-platform restore` put the application's files back on a new server: start the services, re-create what is not in the backup (for a database, load the dump) and publish the route. It must be safe to repeat and must never overwrite a database that already has data, unless an earlier load was cut short: load a database under a marker file kept outside the backup, and load it again when the marker is still there. It exits 64 when there is nothing to do, in which case the files are only put back. `vps-platform plugin run NAME COMMAND [ARGS]` runs any plugin command, for example to repeat `restore`.

`plugin.sh backup-paths` prints the absolute paths to back up, one per line (for example `APP_DIR` and a data directory). A plugin that does not answer is backed up as its whole `APP_DIR`, with a warning, so no data is silently skipped.

## Secrets

Keep a plugin's secrets in `APP_DIR/settings.env`: `KEY=value` lines, mode 0600, outside Git. Use `settings_load FILE "KEY1 KEY2"` and `settings_save FILE KEY...` from `lib/settings.sh`. The file is never `source`d, so a value cannot run as code; keys that are not allowed are reported by name only, a file readable by other users is refused, and writes are atomic. Never print a secret.

## Published ports

To publish a route, call `caddy_publish NAME HOST UPSTREAM` from `lib/caddy.sh` (and `caddy_unpublish NAME` on removal): the first route starts Caddy and the last removal stops it. Docker publishes ports around the host firewall. A plugin may publish a port only on a loopback or private address (for example `127.0.0.1:5984:5984`), and uses Caddy for a public route. Call `compose_check_ports compose.yaml` from `lib/compose-check.sh` during `install`: it fails and names any service whose port is open to every interface.

## Tests

`tests/e2-rehearsal.sh` checks the settings files, the port rule and the contract in a disposable container, using the fixture plugin in `tests/fixtures/plugins/hello`.
