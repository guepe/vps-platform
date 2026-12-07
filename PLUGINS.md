# Plugin guide

[Project home](README.md) · [Français](PLUGINS.fr.md)

A plugin adds one application to the platform. The foundation owns Docker, the platform directory and the proxy network; a plugin owns its own secrets, database networks and initialization.

## Layout

```text
plugins/NAME/
  plugin.sh      entry point: `install`, `status`, `backup-paths`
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

`install` must be safe to run again and must keep existing credentials.

`plugin.sh backup-paths` prints the absolute paths to back up, one per line (for example `APP_DIR` and a data directory). A plugin that does not answer is backed up as its whole `APP_DIR`, with a warning, so no data is silently skipped.

## Secrets

Keep a plugin's secrets in `APP_DIR/settings.env`: `KEY=value` lines, mode 0600, outside Git. Use `settings_load FILE "KEY1 KEY2"` and `settings_save FILE KEY...` from `lib/settings.sh`. The file is never `source`d, so a value cannot run as code; keys that are not allowed are reported by name only, a file readable by other users is refused, and writes are atomic. Never print a secret.

## Published ports

Docker publishes ports around the host firewall. A plugin may publish a port only on a loopback or private address (for example `127.0.0.1:5984:5984`), and uses Caddy for a public route. Call `compose_check_ports compose.yaml` from `lib/compose-check.sh` during `install`: it fails and names any service whose port is open to every interface.

## Tests

`tests/e2-rehearsal.sh` checks the settings files, the port rule and the contract in a disposable container, using the fixture plugin in `tests/fixtures/plugins/hello`.
