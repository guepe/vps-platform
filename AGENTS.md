# Project instructions

Build a small self-hosting platform for an Ubuntu 24.04 VPS using Bash and Docker Compose. The platform must work with zero installed applications. CouchDB, WordPress and Odoo are separate plugins with their own configuration and dependencies.

## Working on this repository

- Read [HANDOFF.md](HANDOFF.md) and [PLAN.md](PLAN.md) before changing code. Work on one milestone at a time and keep each commit focused on one change.
- Keep the Scrum backlog alive: at the end of every sprint, update [VPS Platform · Backlog SCRUM](https://claude.ai/artifact/WrgEzJcwK9ZxLxGsU6Dmay) (story statuses, sprint log with checks run and what still needs a live rehearsal, roadmap, open questions) before planning the next sprint.
- Aim for an operator workflow with sensible defaults and explicit choices for access and application settings.
- Check whether a small existing script or Compose file can be reused before introducing a new abstraction. Use `odoo-vps` as a reference and review each piece before bringing it over.
- Keep scripts idempotent and ShellCheck clean. Preserve existing users, SSH keys, permissions and data on repeat runs. Keep secrets out of Git and command output.
- Write documentation in English first and put the French translation beside it as `X.fr.md`. Update both when the operator workflow changes.
- Coordinate parallel work by assigning distinct files to each agent. Have a separate agent review the operator workflow and its acceptance evidence when practical.
- Run provisioning and restore rehearsals on a disposable VM and use a dedicated test backup repository. Report which checks ran and which still need a live rehearsal.
- Obtain explicit approval before pushing, publishing a release, changing a live server or migrating an existing installation.
