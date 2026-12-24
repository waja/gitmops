<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# gitmops

**Your stacks, swept into shape.**

gitmops is not a Docker orchestrator, not a management platform and not a
replacement for Portainer or Komodo. It does one thing: keep Docker Compose
stacks in line with the state defined in Git. A systemd timer runs it on each
host, it compares the host's directory in a Git repository with what was last
deployed, and (once implemented) redeploys what changed.

## Status

Pre-alpha, not usable for deployments yet.

Works today: `gitmops dry-run`, `status` and `adopt`, and `gitmops run` up to
the planning step (fast-forward-only fetch, per-stack change detection, orphan
detection).

Also there: the Icinga plugin `check_gitmops` (see [docs/icinga.md](docs/icinga.md)).

Not implemented yet: deploy, health gate, rollback, hold, mail and Pushover
notifications. `gitmops run` exits with an error as soon as
a stack would need deploying, so do not enable the timer yet. See
`gitmops --help` for the commands.

## Requirements

- Developed on Debian 13; needs bash 4.4 or newer.
- Today: git, jq, flock (util-linux), logger, hostname and stat (coreutils).
- Planned for deployment: Docker with the Compose v2 plugin, rsync, and curl (for the optional Pushover notifications).

## Security

gitmops is designed to run as root. Once deployment is implemented, anyone who
can modify the branch gitmops follows (directly or through an accepted pull
request) can effectively execute commands as root on the hosts. See
[SECURITY.md](SECURITY.md) for the trust model and how to report
vulnerabilities.

**Strongly recommended:** protect the stacks repository and restrict the service
before you use gitmops, see
[Secure your setup](SECURITY.md#strongly-recommended-secure-your-setup).

## License

This project is licensed under the [GNU General Public License v3.0 or later](LICENSE).
