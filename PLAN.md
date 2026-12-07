# Implementation plan

[Project home](README.md) · [Français](PLAN.fr.md)

This plan describes the intended behavior. The first milestone delivers a
working foundation on an empty Ubuntu 24.04 VPS. Applications are added as
separate plugins.

The Scrum backlog (epics, user stories, roadmap and sprint log) lives in a
living document: [VPS Platform · Backlog SCRUM](https://claude.ai/artifact/WrgEzJcwK9ZxLxGsU6Dmay). Update it at the end
of every sprint.

## 1. Prepare a VPS with zero applications

- `init` requires administrative privileges. It creates or reuses the
  named Linux operator account, sets up access with the chosen SSH public key,
  ensures Docker and Compose are available, and prepares the platform directory
  and shared proxy network. Existing accounts, keys, file permissions and
  configuration are preserved on rerun.
- `status` runs as the operator. It checks the account's access to Docker and
  Compose, the platform directory and the proxy network. It reports “Platform
  ready · no applications installed” when the checks pass. An incomplete
  setup identifies the failed check.
- Caddy provides a common entry point when a plugin needs a published route.
  A foundation with zero applications has no application credentials, published
  routes or scheduled application jobs.

**Evidence for acceptance.** Start on a disposable Ubuntu 24.04 VM, initialize
it and reconnect over SSH as the named operator. Check the real status, then
run initialization a second time and confirm the same account identity, keys,
configuration and permissions. Verify that no application is installed.

## 2. Add CouchDB by itself

The plugin configures its own credentials, data directory and Compose service.
Its default access is private. The operator can see whether the service is
ready and how to reach it.

**Evidence for acceptance.** On a disposable VM with only CouchDB installed,
write a sample record, back it up to a dedicated S3 test repository, retrieve
that backup and restore it in isolation. Read the record from the restored
instance and report the backup identifier and source.

## 3. Add two WordPress sites

The first site starts the plugin's MariaDB service. The second uses the same
MariaDB instance with its own database, database user, files and route. The
operator completes each site's setup in the browser.

**Evidence for acceptance.** Show both sites working and verify that each uses
its own database and credentials. Show how to identify each site in the
backup inventory.

## 4. Add Odoo with PostgreSQL

Start with a fresh installation. The plugin owns PostgreSQL, the filestore
and the addons configuration. Migration from an existing Odoo installation
and recovery from a backup each have their own procedure.

**Evidence for acceptance.** Sign in to a freshly installed Odoo instance and
check that its data persists across a restart. Validate migration and recovery
separately before relying on those procedures.

## Implementation boundary

Each plugin uses a small Bash entry point and explicit Compose configuration.
The foundation coordinates scheduling, backup storage and restore tests.
Plugins define what to save and how to verify their restored data. Reuse
proven mechanisms where they fit. Manage existing installations and their
recovery procedures in their original project. [odoo-vps reference](https://github.com/guepe/odoo-vps)
