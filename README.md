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

Also there: the Icinga plugin `check_gitmops`.

Not implemented yet: soak time, rollback, hold, `retry`, `ack`, mail and Pushover
notifications. A stack that fails to start stays as it is, possibly down, and is
only tried again when it changes in the repository. So leave `gitmops.timer`
disabled until the automatic rollback is there.

## Requirements

- Developed on Debian 13; needs bash 4.4 or newer.
- git, jq, flock (util-linux), logger, hostname and stat (coreutils).
- For deployments: Docker with the Compose v2 plugin (2.24 or newer for the
  `env_file` syntax in the example), and rsync.
- Planned: curl (for the optional Pushover notifications).

## Installation

```
git clone https://github.com/waja/gitmops.git
cd gitmops
sudo ./install.sh
```

This copies the commands to `/usr/local/bin`, the systemd units to
`/etc/systemd/system` and the examples to `/etc/gitmops`. It enables and starts
nothing. To update, pull and run it again; your `gitmops.conf` stays as it is.

Then create the configuration:

```
sudo install -m 0600 /etc/gitmops/gitmops.conf.example /etc/gitmops/gitmops.conf
sudoedit /etc/gitmops/gitmops.conf
```

root needs read access to the stacks repository and has to know the host key of the
Git server. With SSH and a deploy key, for `REPO_URL="git@example.org:infra/stacks.git"`
in `gitmops.conf`:

1. Create a key without a passphrase on the host and tell SSH to use it:

   ```
   sudo install -d -m 0700 /root/.ssh
   sudo ssh-keygen -t ed25519 -N "" -f /root/.ssh/gitmops
   sudo tee -a /root/.ssh/config >/dev/null <<'EOF'
   Host example.org
     IdentityFile /root/.ssh/gitmops
     IdentitiesOnly yes
   EOF
   ```

2. Add the output of `sudo cat /root/.ssh/gitmops.pub` to the stacks repository as a
   deploy key, read-only. Use a separate key for every host.
3. Test the access as root:

   ```
   sudo git ls-remote git@example.org:infra/stacks.git main
   ```

   The first connection shows the fingerprint of the server. Compare it with the one
   your Git provider publishes before you answer `yes`; this writes it to
   `/root/.ssh/known_hosts`. If a commit hash and `refs/heads/main` are printed,
   gitmops can fetch too. Continue with [First run](#first-run).

## Configuration

`/etc/gitmops/gitmops.conf` is sourced by bash. gitmops refuses it unless it belongs
to root and only the owner can write it. These are the settings to look at first:

| Setting | Default | Meaning |
| --- | --- | --- |
| `REPO_URL` | none | the stacks repository |
| `BRANCH` | `main` | the branch to follow |
| `HOST_NAME` | `hostname -s` | which `hosts/<host>/` belongs to this host |
| `STACK_ROOT` | `/srv/docker` | where the stacks live |
| `STACK_ORDER_FIRST` | `traefik watchtower` | deployed first, in this order; the rest follows A-Z |
| `WAIT_TIMEOUT` | `120` | seconds a stack gets to start and become healthy |

[etc/gitmops.conf.example](etc/gitmops.conf.example) has all of them and says which
ones have no effect yet.

## Usage

| Command | What it does |
| --- | --- |
| `gitmops run` | fetch the repository, deploy changed and new stacks |
| `gitmops dry-run` | show what `run` would do with the last fetched state, change nothing |
| `gitmops status` | show the state of every stack |
| `gitmops adopt` | fetch, then record stacks that exist on the host as deployed, restart nothing |

### First run

1. For stacks that already run on the host, make sure that `container.conf/` is the
   same there and in the repository, and that the containers were started with these
   files. `adopt` checks neither, and it fetches the repository first: do not merge
   anything in between.

   Also check the relative bind mounts, `./data` and all others: gitmops resolves them
   from `$STACK_ROOT/<stack>/`, so their data has to be in the intended place below that
   directory. `adopt` does not check this. `docker inspect <container>` shows under
   `Mounts` which directories are in use. If a stack was started in `container.conf/`,
   `./data` is `container.conf/data`, and a deployment would delete it. Take such a
   stack down, move the data of every relative bind mount and check that it is complete.
   Only then start the stack again, with the command from [Secrets](#secrets), and
   adopt it.
2. `sudo gitmops adopt` takes them over without a restart. It prints `adopted <stack>`
   for each of them, and `skipped <stack>` for those that are not on the host yet. It
   only looks for the directory `$STACK_ROOT/<stack>`, so do not create one for a new
   stack before this step: it would count as deployed and never be started. If a stack
   that does not run left its directory behind, move that directory out of `STACK_ROOT`
   before this step. Otherwise `adopt` wrongly records the stack as deployed.
3. `sudo gitmops dry-run` shows what is left to deploy.
4. Create the directory and `secrets.env` for new stacks that need one. Also move
   the directories you took out of `STACK_ROOT` back to their original place, before `run`.
5. `sudo gitmops run` deploys them.

On an empty host `adopt` finds nothing to take over, but it fetches the repository,
so that `dry-run` works.

### Day to day

Change a stack in Git, then start `gitmops run`. Only changed stacks are restarted,
one after the other. `run` exits with 1 if a deployment failed.

- **Look into it:** `journalctl -t gitmops` has one line per event, `gitmops status`
  the current state. [docs/state.md](docs/state.md) explains each status.
- **Traefik:** a change to the Traefik stack takes it down for a moment, and with it
  the access to everything behind it.
- **Removed stacks:** a stack that leaves the repository keeps running and is
  reported as `orphan`. Stopping it and cleaning up is up to you. Once it is down,
  also delete `/var/lib/gitmops/state/<stack>.json` (below `STATE_DIR`). Otherwise it
  stays an `orphan`, and if the same version returns to the repository, gitmops takes
  it for deployed and does not start it.
- **Monitoring:** `check_gitmops` reports failed stacks and missing runs, see
  [docs/icinga.md](docs/icinga.md).

## Stacks

Each stack is `hosts/<host>/<stack>/container.conf/` in the stacks repository,
with `docker-compose.yml` and `production.yml`. Both are required. If there is
nothing to override, commit an empty `production.yml`.

[tests/fixtures/stacks-repo](tests/fixtures/stacks-repo/) is an example of a whole
stacks repository, with a `renovate.json` for image updates. Use it as a template.

Compose runs with `$STACK_ROOT/<stack>` as the project directory, so relative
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
Git. Restart the stack yourself then, in the stack directory. The command names the
same files as gitmops does. `-p` takes the project name the stack runs under, as shown
by `docker compose ls`:

```sh
docker compose --project-directory . -p <project> \
  --env-file container.conf/.env --env-file secrets.env \
  -f container.conf/docker-compose.yml -f container.conf/production.yml up -d
```

After a deployment by gitmops that is the stack name without dots, but an adopted stack
can run under another name. With a wrong name, Compose starts a second project from the
same files, next to the running one and with the same data.
Compose stops if one of the files does not exist: leave out the `--env-file` of a
file that the stack does not have. Use a fresh shell, because a variable that is
exported there wins over both files.
Do not edit `secrets.env` while gitmops deploys the stack: every Compose call reads
the file again, but the check for unset variables runs only once, at the start.

## Security

gitmops is designed to run as root. Anyone who can modify the branch gitmops
follows (directly or through an accepted pull request) can effectively execute
commands as root on the hosts. See [SECURITY.md](SECURITY.md) for the trust model
and how to report vulnerabilities.

**Strongly recommended:** protect the stacks repository before you use gitmops, see
[Secure your setup](SECURITY.md#strongly-recommended-secure-your-setup).

## License

This project is licensed under the [GNU General Public License v3.0 or later](LICENSE).
