# Operator guide

[Project home](README.md) · [Français](OPERATOR.fr.md)

Prepare an empty Ubuntu 24.04 VPS, then check that it is ready. No application is installed at this stage.

## 1. Initialize the VPS

Copy this repository to the server, then run `init` as an administrator with the name of the operator account and its SSH public key:

```bash
sudo bin/vps-platform init --user ops --ssh-key ~/.ssh/id_ed25519.pub
```

`--ssh-key` accepts a path to a `.pub` file or the key itself. `init`:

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

## Settings

| Variable | Default | Purpose |
| --- | --- | --- |
| `VPS_PLATFORM_DIR` | `/opt/vps-platform` | Platform directory |
| `VPS_PLATFORM_NETWORK` | `vps-platform-proxy` | Shared proxy network |

Use the same values for `init` and `status`.

## Rehearsal

`tests/e1-rehearsal.sh` runs `init` and `status` in a disposable Ubuntu 24.04 container (needs Docker). It does not replace a rehearsal on a real VM, which also covers systemd and an actual SSH login.
