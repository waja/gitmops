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
`status`, `adopt` and `pin` (only for a [recovery](docs/temporary-paths.md)).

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
deleted by a deployment, and `.env` is replaced by the one from the repository.

### Secrets

Keep secrets out of the repository, in `$STACK_ROOT/<stack>/secrets.env` on the
host (`STACK_ROOT` is `/srv/docker` by default; `root:root`, mode `0600`).
gitmops never writes this file. If it exists,
gitmops passes it to Compose together with `.env`, so placeholders such as
`${MYSQL_PASSWORD}` in the Compose files keep working. A value in `secrets.env`
wins over the same one in `.env`. Variables from the environment of gitmops do not
reach Compose, except `PATH`, `HOME` and what Docker needs to find its daemon, such
as `DOCKER_HOST`.

To move a stack, move the lines with secrets from `container.conf/.env` to
`secrets.env` unchanged, before you commit the rest of `.env`:

- Also move lines that use a secret, such as `DB_URL=mysql://app:${DB_PASSWORD}@db/app`.
  `.env` is read first and does not know the values of `secrets.env`.
- A service with `env_file: .env` no longer gets the secrets that way. Add
  `secrets.env` to its `env_file` list.
- Put values with a dollar sign in single quotes, as in `.env`.

If a variable is not set, Compose only warns and uses an empty value. gitmops
stops instead: the stack becomes `invalid` and nothing is restarted. Write `NAME=`
into `.env` if a variable may be empty. gitmops recognizes this by the text of the
warning. Before it deploys, it checks that the installed Compose still writes that
text, and otherwise deploys nothing.

With a `secrets.env`, gitmops leaves the details out when `pull`, `down` or `up`
fails, because they can quote values from the Compose files. Run the command by
hand to see them.

A changed `secrets.env` does not trigger a deployment, because nothing changes in
Git. Restart the stack yourself then. By hand, Compose reads only `.env`, so name
both files, in the stack directory. `-p` takes the stack name without dots:

```sh
export COMPOSE_ENV_FILES=.env,secrets.env
docker compose -p <stack> -f docker-compose.yml -f container.conf/production.yml up -d
```

Compose stops if one of the files does not exist: name only those that the stack has,
and do not set this for all stacks. Use a fresh shell, because a variable that is
exported there wins over both files.
Do not edit `secrets.env` while gitmops deploys the stack: every Compose call reads
the file again, but the check for unset variables runs only once, at the start.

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

**Strongly recommended:** protect the stacks repository before you use gitmops, see
[Secure your setup](SECURITY.md#strongly-recommended-secure-your-setup).

## License

This project is licensed under the [GNU General Public License v3.0 or later](LICENSE).
