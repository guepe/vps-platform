# VPS Platform

[Français](README.fr.md)

A small foundation for self-hosting on Ubuntu 24.04 with Bash and Docker Compose. Prepare the VPS once, then add the applications you need.

## Project status

The first milestone delivers a foundation that works with zero applications installed. Follow the [operator guide](OPERATOR.md).

- `init` prepares the Linux operator account, Docker Compose, and the platform directories.
- `status` tells the operator whether the foundation is ready.

CouchDB is the first plugin, followed by WordPress and Odoo (planned). [Read the plan and acceptance criteria.](PLAN.md)

[Plugin guide](PLUGINS.md) · [Project decisions and handoff](HANDOFF.md)

## Origins

VPS Platform is an independent project that draws on the experience of [odoo-vps](https://github.com/guepe/odoo-vps). The earlier repository remains the reference for existing installations and recovery procedures. See the [reuse register](REUSE.md) for what was brought over.
