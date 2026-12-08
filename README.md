# VPS Platform

[Français](README.fr.md)

A small foundation for self-hosting on Ubuntu 24.04 with Bash and Docker Compose. Prepare the VPS once, then add the applications you need.

## Install

On a fresh Ubuntu 24.04 VPS, as root:

```bash
curl -fsSL https://raw.githubusercontent.com/guepe/vps-platform/main/install.sh | sudo bash
sudo vps-platform init --user NAME --ssh-key 'ssh-ed25519 AAAA...'
```

The script only downloads the platform and links the `vps-platform` command; it never touches Docker, users or keys. Run it again to upgrade. Pin a version with `VPS_PLATFORM_REF=TAG`. Read the script before piping it to a shell: it is short.

## Project status

The first milestone delivers a foundation that works with zero applications installed. Follow the [operator guide](OPERATOR.md).

- `init` prepares the Linux operator account, Docker Compose, and the platform directories.
- `status` tells the operator whether the foundation is ready.

CouchDB, WordPress and Odoo are the built-in plugins. [Read the plan and acceptance criteria.](PLAN.md)

[Plugin guide](PLUGINS.md) · [Project decisions and handoff](HANDOFF.md)

## Origins

VPS Platform is an independent project that draws on the experience of [odoo-vps](https://github.com/guepe/odoo-vps). The earlier repository remains the reference for existing installations and recovery procedures. See the [reuse register](REUSE.md) for what was brought over.
