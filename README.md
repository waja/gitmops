<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# gitmops

**Your stacks, swept into shape.**

gitmops is not a Docker orchestrator, not a management platform and not a
replacement for Portainer or Komodo. It does one thing: keep Docker Compose
stacks in line with the state defined in Git. A systemd timer runs it on each
host, it compares the host's directory in a Git repository with what was last
deployed, and redeploys what changed.

## Status

Pre-alpha, not ready for production.

Works today: `gitmops run` (fast-forward-only fetch, then for each changed or new
stack: sync the files, `config`, `pull`, `down`, `up --wait`), `dry-run`,
`status` and `adopt`.

Also there: the Icinga plugin `check_gitmops` (see [docs/icinga.md](docs/icinga.md)).

Not implemented yet: soak time, rollback, hold, `retry`, `ack`, mail and Pushover
notifications. A stack that fails to start stays as it is, possibly down, and is
only tried again when it changes in the repository. So do not enable the timer yet. See `gitmops --help` for the commands.

## Stacks

Each stack is `hosts/<host>/<stack>/container.conf/` in the stacks repository,
with `docker-compose.yml` and `production.yml`. Both are required. If there is
nothing to override, commit an empty `production.yml`.

Compose runs with `/srv/docker/<stack>` as the project directory, so relative
paths such as `./data` start there. The project always gets the name of the stack
without dots. A `name:` in the Compose files or `COMPOSE_PROJECT_NAME` is ignored,
and two stacks whose names differ only in dots are refused. So is a deployment if
the host has containers, running or stopped, that were started from the stack's
directory under another project name, or from another (or no recorded)
directory under the stack's project name: take those down by hand once. This
relies on the labels Compose puts on containers. It cannot see a project with the
same name and directory but other Compose files, containers without a project
label, or containers of the stack started with another `--project-directory` and
project name.
Everything in `container.conf/` on the host that is not in the repository is
deleted by a deployment. Keep secrets in `secrets.env` next to it.

## Requirements

- Developed on Debian 13; needs bash 4.4 or newer.
- git, jq, flock (util-linux), logger, hostname and stat (coreutils).
- For deployments: Docker with the Compose v2 plugin, and rsync.
- Planned: curl (for the optional Pushover notifications).

## Security

gitmops is designed to run as root. Anyone who
can modify the branch gitmops follows (directly or through an accepted pull
request) can effectively execute commands as root on the hosts. See
[SECURITY.md](SECURITY.md) for the trust model and how to report
vulnerabilities.

## License

This project is licensed under the [GNU General Public License v3.0 or later](LICENSE).
