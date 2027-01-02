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
| `gitmops adopt` | fetch, then record stacks that exist on the host as deployed, restart nothing; one that failed or has a new version waiting is left alone |
| `gitmops adopt <stack>` | the same for one stack that you have repaired or started by hand, only if it runs |

### First run

Run the Docker commands below against the same daemon as gitmops, as described at the
start of [Move a stack to another host](#move-a-stack-to-another-host).

1. For stacks that already run on the host, make sure that `container.conf/` is the
   same there and in the repository, and that the containers were started with these
   files. `adopt` without a name checks neither, and it fetches the repository first:
   do not merge anything in between.

   While the stacks still run, and before you take any of them down below, write down the
   project name of every one from `docker compose ls`, and its volumes with the command
   in step 3 of [Move a stack to another host](#move-a-stack-to-another-host). One
   without a name starts empty after the next `down`, and then nothing shows any more
   which data it held. Treat such stacks as in
   [Volumes without a name](#volumes-without-a-name).

   Also check the relative bind mounts, `./data` and all others: gitmops resolves them
   from `$STACK_ROOT/<stack>/`, so their data has to be in the intended place below that
   directory. `adopt` does not check this.
   `docker inspect -f '{{json .Mounts}}' <container>` shows which directories are in
   use. Without `-f` it also prints passwords. If a stack was started in `container.conf/`,
   `./data` is `container.conf/data`. gitmops refuses to deploy such a stack: move the
   data as in [Data in container.conf](#data-in-containerconf).

   If the project name of a stack is not the stack name without dots, gitmops refuses to
   deploy the next change, and named volumes would be empty under the new name. Take such
   a stack down with its old project name.

   For every stack you took down, copy the data of the volumes that got a new name as in
   [Named volumes](#named-volumes), with this host as source and destination. Then start
   it again, with the command from [Secrets](#secrets) and the stack name without dots
   for `-p`, before you adopt it.
2. `sudo gitmops adopt` takes them over without a restart. It prints `adopted <stack>`
   for each of them, and `skipped <stack>` for those that are not on the host yet. It
   also skips a stack whose containers have data in a volume without a name, and `run`
   does not deploy such a stack either. To find out what is on the host, `adopt` only
   looks for the directory `$STACK_ROOT/<stack>`, so do not create one for a new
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
- **Removed stacks:** a stack that leaves the repository keeps running and is reported
  as `orphan`. Stopping it and cleaning up is up to you. Once it is down, also delete
  its state file. Otherwise it stays an `orphan`, and if the same version returns to the
  repository, gitmops takes it for deployed and does not start it. This waits for a run
  that is still active, and deletes the file only if the stack is still an `orphan` then
  and has no containers left, running or stopped. An adopted stack can have another
  project name, so it also looks for containers that were started from the directory of
  the stack, and lists what it finds. It cannot find those that were started with
  another project name and another project directory: look for them with `docker ps -a`
  first. Run it in a root shell (`sudo -i`) against the same daemon as gitmops, as
  described at the start of [Move a stack to another
  host](#move-a-stack-to-another-host). `/var/lib/gitmops` is the default of `STATE_DIR`
  and `/srv/docker` that of `STACK_ROOT`:

  ```sh
  cd /var/lib/gitmops
  flock gitmops.lock sh -c \
    'jq -e ".status == \"orphan\"" state/<stack>.json &&
     p=com.docker.compose.project d=$(realpath -m /srv/docker/<stack>) &&
     all=$(docker ps -a --format "{{.Label \"$p\"}} {{.Label \"$p.working_dir\"}}") &&
     ! printf "%s\n" "$all" | while read -r name dir; do
       case $name:$(realpath -m "${dir:-/}") in
         "<stack without dots>":* | *:"$d" | *:"$d/container.conf") echo "still there: $name $dir" ;;
       esac
     done | grep . && rm state/<stack>.json'
  ```

- **Monitoring:** `check_gitmops` reports failed stacks and missing runs, see
  [docs/icinga.md](docs/icinga.md).

### Move a stack to another host

gitmops moves no data. The stack is down from step 3 to step 6.

gitmops only deploys to the Docker daemon on its own host, reached through a local
socket. With any other endpoint in `DOCKER_HOST`, `DOCKER_CONTEXT` or the current context
it deploys nothing: bind mounts and `secrets.env` would be on the wrong machine. So copy
and compare all data on the two hosts themselves.

Run all Docker commands in a root shell (`sudo -i`), so that they reach the same daemon as
gitmops. If `gitmops.conf` or the systemd unit sets Docker variables, for example for a
second daemon on the host, export the same ones there. For the unit,
`systemctl show -p Environment -p EnvironmentFiles gitmops.service` prints the variables
set in it and the paths of its environment files, but not what is in these files: look
for Docker variables there too.

1. Set up gitmops on the new host, including `gitmops adopt`. Do that before the stack
   has a directory there: `adopt` would record it as deployed. If the stack ran on this
   host before, make sure that it is down, run `gitmops run` there once, so that it is
   recorded as an `orphan`, and delete its old state file as described for removed
   stacks above. Look for `/var/lib/gitmops/inflight/<stack>` (below
   `STATE_DIR`) as well: this marker is left by a deployment that did not succeed, and
   gitmops may refuse to start the stack because of it. Check the old `container.conf/`
   and its copy in `backups/<stack>/`, and delete the marker only if you do not need
   gitmops to restore them.
2. Suspend gitmops on both hosts, on the new one until step 6 and on the old one until
   step 7. Otherwise a change in Git could start the stack again while you copy:

   ```sh
   sudo systemctl disable --now gitmops.timer
   sudo flock /var/lib/gitmops/gitmops.lock true
   ```

   The second command waits for a run that is still active. `/var/lib/gitmops` is the
   default of `STATE_DIR`: if `gitmops.conf` sets another directory, use that one, or
   the command waits for nothing. Do not start `gitmops run` by hand either.
3. On the old host, look up the project name of the stack with `docker compose ls`. An
   adopted stack can run under a name other than its own, `adopt` does not check that.
   Write down the volumes of its containers, as long as they exist:

   ```sh
   docker ps -aq --filter label=com.docker.compose.project=<project> | xargs docker inspect \
     -f '{{.Name}}{{range .Mounts}}{{if eq .Type "volume"}} {{.Name}}:{{.Destination}}{{end}}{{end}}'
   ```

   A volume with a name of 64 hexadecimal digits has no name in the Compose files, or
   only the image declares it. Once the containers are gone, nothing shows which data it
   held. Take the stack down with the command from [Secrets](#secrets), with that name for
   `-p` and `down` instead of `up -d`. Check with `docker ps` that none of its
   containers is left.
4. Copy `data/` and `secrets.env` to `$STACK_ROOT/<stack>/` on the new host, as root and
   with numeric owners, for example with `rsync -aHAX --numeric-ids`. Leave
   `container.conf/` out, it comes from Git. If the stack directory has a `.env` that is a
   file and no link, it does not come from Git: copy it as well. If both hosts use the same storage for a
   directory, such as NFS, leave it as it is and do not copy or move it. If the new host
   still has old data of the stack, move it aside first and copy into empty directories,
   so that no deleted files come back. Compare each copy before the stack starts: the
   same `rsync` command with `-nci --delete` added must print nothing. Look through
   `volumes:` in the Compose files for other data of the stack, in named volumes or bind
   mounts outside `data/`, and copy that as well. For named volumes follow [Named
   volumes](#named-volumes) before you go on. gitmops needs `secrets.env` in
   `$STACK_ROOT/<stack>/`. If a service also mounts it, or another file with secrets, from
   another path, that path needs a copy as well. A volume without a name
   always starts empty. If you need its data, give the volume a name in the Compose files
   in step 5 and copy the data from the one you wrote down in step 3. Do not copy what
   belongs to the host, such as the Docker socket.
5. In the stacks repository, move `hosts/<old>/<stack>` to `hosts/<new>/<stack>` in one
   commit or one pull request, not in two separate pushes: otherwise a run in between can
   start the stack on the new host while the old one still has it, and that is no move
   for gitmops. Adjust what depends on the host, such as values in `.env`. External
   networks, for example `proxy`, have to exist on the new host.
6. Run `gitmops run` on the new host. It does not start a stack that was moved here with
   volumes or bind mounts, also not from a timer that was left on: the stack is
   `invalid`, and the message lists which service mounts which volume or path where, also
   for volumes that only an image declares. This comes from the version in Git with the
   `.env` and `secrets.env` of this host. If a volume or path does not exist, the message
   says so.

   Compare each line with what you copied: the data for that place in the container has
   to be in exactly that volume or path. That it exists is not enough. With a
   `secrets.env` the message leaves out the volume names and paths; the command in [Named
   volumes](#named-volumes) shows them, as `source` and `target` under `mounts`. The
   `source` of a volume is its key in the Compose files, look up its real name under
   `names`; for a bind mount it is the path. Run it here with `/var/lib/gitmops/repo` for `<clone>`: this is gitmops' own clone
   (`REPO_DIR`), with exactly the version that the message is about. Your clone can
   differ from it, for example after a merge. Only if all of them are right, confirm with
   the command from the message and run `gitmops run` again: this starts the stack. If
   the stack in Git or one of these mounts changes before that, the confirmation is void
   and gitmops asks again.

   The message also names the filesystems that hold the data, such as `nfs4 nas:/export`.
   With a `secrets.env` it does not: look at them with `findmnt -T <path>`.
   The confirmation counts only for these: if one is not mounted later, only the
   directory below it is left, and gitmops does not start the stack. It knows a
   filesystem by its UUID, one from the network by its source, so a reboot changes
   nothing. Only a `tmpfs` is another one after a reboot, and empty. gitmops looks
   before `docker compose down`, before `up` and after it, and only for a move. If
   something has changed after `up`, it takes the stack down again. It does not look
   later: after a reboot Docker may start the containers before a filesystem is mounted,
   so let the Docker service wait for it, with `RequiresMountsFor=` in a systemd drop-in.

   To rule out writes below a missing mount, make the empty directory immutable while
   nothing is mounted there: `chattr +i <mount point>`, for example on ext4 or XFS.
   Without the mount, not even root in an ordinary container can write there then. The
   mounted filesystem is not affected.

   If gitmops cannot tell which filesystem it is, for example because it has no UUID, you
   cannot confirm. Then check it yourself and start the stack by hand. gitmops has put the
   old files back, or none if there were none. So first copy the version from its own
   clone, in `$STACK_ROOT/<stack>/` and with the options that gitmops uses itself:

   ```sh
   rsync -a --checksum --no-owner --no-group --delete --safe-links \
     /var/lib/gitmops/repo/hosts/<new>/<stack>/container.conf/ container.conf/
   ln -s container.conf/docker-compose.yml container.conf/.env .
   ```

   The second command makes the links that gitmops would make. `gitmops adopt` needs
   them to read the same `.env`. Leave out what is there already, and `.env` if the
   repository has none for the stack.

   Then use the command from [Secrets](#secrets), with the stack name without dots for
   `-p`, check the stack, and run `gitmops adopt <stack>`. It fetches the repository
   first and records only this stack as deployed, if `container.conf/` is the version in
   Git and all its services run. It does not notice a container that was started before
   the files changed, unless the image is another one.
7. Run `gitmops run` on the old host. The stack is an `orphan` there now: delete its
   state file as described for removed stacks above. Enable the timers again if they were
   enabled before. Keep the old `data/` until you are sure that you do not need it.

Reverting the commit is not enough to go back. Never let the stack run on both hosts,
their data would drift apart:

1. Suspend gitmops on both hosts, as in step 2 above, until step 5.
2. Take the stack down on the new host and check with `docker ps` that none of its
   containers is left. Check the same on the old host.
3. Find out which copy of the data has the latest valid changes. If the stack has
   written on the new host, that is usually the one there: copy it back to the old host.
   Move the old copy aside first and copy into an empty directory or volume, so that no
   deleted files come back. Again, leave shared storage as it is. For named volumes
   follow [Named volumes](#named-volumes), with the old host as the destination. If the
   stack was adopted there under another project name, gitmops does not use its old
   volumes. Then copy the data also if the old copy is the latest one. `secrets.env` has
   to match the data: if it was changed on the new host, for example for a new database
   password, copy it back too. The same goes for a `.env` that is not from Git.
4. Run `gitmops run` on the old host, where the stack is an `orphan` now, and delete its
   state file there. Only then revert the commit and push that. If the move gave a volume
   a name, keep the name in the files for the old host: with the old files it would have
   none again and start empty. Check the names in the files before you push them, as in
   [Named volumes](#named-volumes). Check both hosts for a marker in `inflight/`, as in
   step 1 above.
5. Run `gitmops run` on the old host. It lists the mounts there and starts nothing yet:
   compare and confirm them as in step 6 above, then run it again. Then run it on the new
   host, delete the state file of the stack there and enable the timers again if they
   were enabled before.

#### Named volumes

Compose names a volume `<project>_<volume>`, unless the Compose files give it a `name:`.
For gitmops the project is always the stack name without dots. If the data is in a
volume with another name, the stack starts with an empty one. Do this while the stack is
down on the source and on the destination:

1. Find the source. `docker volume ls` on the source host lists the volumes, those of an
   adopted stack can have another project name in front. Look at the data in the
   directory that this prints:

   ```sh
   docker volume inspect -f '{{.Mountpoint}}' <source volume>
   ```

2. Find the name that gitmops will use. It depends on the files that will be deployed on
   the destination, because a name can contain a variable from `.env` or `secrets.env`.
   For a move, prepare the commit (or the revert) in a clone of the stacks repository on
   the destination, but push it only when the volumes are filled. Then run this in
   `$STACK_ROOT/<stack>/` there. It starts nothing. `env -i` keeps out variables of your
   shell, as gitmops does. The lines above it take the same files as gitmops: only what is
   committed, without links that lead out of `container.conf/`, and the `.env` from Git, or
   else one that you put into this directory by hand:

   ```sh
   tmp=$(mktemp -d) && git clone -q <clone> "$tmp/repo"
   rsync -a --safe-links "$tmp/repo/hosts/<destination>/<stack>/container.conf/" "$tmp/conf/"
   conf=$tmp/conf
   env=$conf/.env secrets=secrets.env
   [ -e "$env" ] || env=.env
   [ -e "$env" ] && [ "$(readlink "$env")" != container.conf/.env ] || env=/dev/null
   [ -e "$secrets" ] || secrets=/dev/null
   env -i PATH="$PATH" HOME="$HOME" \
     docker compose --project-directory . -p <stack without dots> \
     --env-file "$env" --env-file "$secrets" \
     -f "$conf/docker-compose.yml" -f "$conf/production.yml" \
     config --format json 2>/dev/null |
     jq '{names: (.volumes // {} | map_values(.name)),
       mounts: (.services // {} | map_values(.volumes // [] |
         map({type, source, target, subpath: .volume.subpath})))} |
       (.. | strings) |= gsub("[$][$]"; "$")'
   rm -rf -- "${tmp:?}"
   ```

   If gitmops uses Docker variables such as `DOCKER_HOST`, add them after `HOME`. `names`
   lists the name to use for each volume. The rest of the configuration is left out, and
   so are error messages, because both can contain secrets. If nothing is printed, look
   for the mistake in the files. If you change one of the files afterwards, check the
   names again. If source
   and destination are the same host and this is the source volume itself, there is
   nothing to do for it: skip the next steps.
3. On the destination, `docker volume inspect -f '{{.Name}}' <name>` has to fail. Without
   `-f` it can also print a password from the `driver_opts`. If the volume exists, make
   sure that it does not belong to another stack, also one that is down: then keep it and
   give yours another name in the Compose files. Otherwise copy its data to another place
   first, as a recovery copy, and then remove the volume.
   Create an empty one with `docker volume create <name>`. If the Compose files set a
   `driver` or `driver_opts` for it, pass the same ones with `--driver` and `--opt`.
4. Copy the contents of the source directory to the directory of the new volume, as root
   and with `rsync -aHAX --numeric-ids`. Then run the same command again with
   `-nci --delete` added: if it prints nothing, both are the same. Only then let gitmops
   start the stack.

A volume with a `driver` or `driver_opts` can keep its data elsewhere, for example on
NFS. Its directory can then look empty while no container uses it, so look at the data and
compare it from a container that mounts the volume. If source and destination are the same
storage, there is nothing to copy: do not empty it.

Keep the source volume until you are sure that you do not need it. Compose can warn that
the volume was not created by Docker Compose, it uses it anyway.

#### Volumes without a name

A volume such as `- /var/lib/db`, or one that only the image declares, belongs to its
container. After `down` the old volume is still there, but the stack starts with a new
and empty one. So for a stack that someone else has started, `adopt` and the first `run`
look at the containers and stop if such a volume has files in it. An empty one is only
mentioned by `adopt`.

A container can still write after that look. So before the first deployment takes such a
stack down, also after `adopt`, gitmops stops its containers and looks again. If there is
data now, it starts the old containers again and the stack is `invalid`. If gitmops is
interrupted in between, the next run starts them again before it deploys anything, with two
exceptions. In both, gitmops names the containers, so that you can start them with `docker
start`:

- The stack has left the repository by then: they stay stopped, the stack is an `orphan`.
- The remote does not answer, so gitmops cannot tell: they stay stopped, the stack is
  `failed`, and the first run that reaches the remote decides.

If the host has more than one Docker daemon, do not let gitmops use another one before that
next run. It would not find the containers there and forget that it has stopped them: they
stay stopped on the old daemon until you start them, their data is kept. In general,
everything in `STATE_DIR` is about one daemon.

The state file has the full names of the volumes until a deployment succeeds.

gitmops cannot know if the files matter:

- **Nobody needs them**, for example a cache: confirm with the command from the message.
  This counts for exactly these volumes, until the stack is deployed.
- **You need them:** find the volume with the command in step 3 of
  [Move a stack to another host](#move-a-stack-to-another-host). Give it a name in the
  Compose files, in the repository and in `container.conf/`. Take the stack down, without
  `-v`, which would delete the volume. Copy the data as in
  [Named volumes](#named-volumes), with this host as source and destination. Start the
  stack again with the command from [Secrets](#secrets), check the data, and run
  `gitmops adopt <stack>`. Delete the old volume only after that.

Once gitmops has deployed a stack, it does not look any more: every later deployment
starts with new and empty volumes without a name, whatever is in the old ones. So give
every volume with data that you need a name.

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

### Data in container.conf

`container.conf/` belongs to Git: a deployment makes it the same as in the repository
and deletes the rest. So never keep data of a container there. It belongs in
`$STACK_ROOT/<stack>/data/` or a named volume. This happens by accident if Compose was
started inside `container.conf/`: then `./data` is `container.conf/data`.

Before it writes any file, gitmops looks at the mounts of all containers on the host,
running or stopped, whoever started them. The Compose files do not matter for this. It
refuses the deployment, and `dry-run` says so as well, if a container

- may write to a directory in `container.conf/`, even an empty one or one from Git: it can
  create a file there at any moment;
- may write to a file there whose content is not from Git;
- only reads something there that is not in Git.

The stack becomes `invalid`. No file is changed and no container is stopped. A file from
Git, such as `./container.conf/app.conf`, can be mounted as always. Mount a directory from
Git read-only, with `:ro`.

If a deployment is refused, the message names the containers:

1. Look at `docker inspect -f '{{json .Mounts}}' <container>`. `Source` is the path on
   the host.
2. Stop these containers with `docker stop`, but do not remove them yet. gitmops only
   knows from the containers that something is in use. Once they are gone, the next
   deployment deletes what is still in `container.conf/`.
3. Move the data to where the Compose files in the repository expect it, usually
   `$STACK_ROOT/<stack>/data/`, and check that it is complete. For a directory with files
   from Git, commit `:ro` instead, and commit files that are missing in the repository.
4. While the containers still exist, write down their project name and their volumes, as
   in step 3 of [Move a stack to another host](#move-a-stack-to-another-host). They are
   stopped now, so use `docker compose ls --all`. If the project name is not the stack
   name without dots, the stack would start with new and empty volumes.
5. Remove the containers, with `docker compose -p <project> down` or `docker rm`. Copy
   the volumes that get another name as in [Named volumes](#named-volumes), and those
   without a name as in [Volumes without a name](#volumes-without-a-name).
6. Run `gitmops run`. During the [first run](#first-run), go on with step 1 there instead.

The copy that gitmops makes of `container.conf/` before each deployment does not replace
this: files copied while a container writes to them can be damaged, and only the last few
copies are kept.

gitmops does not see containers of another Docker daemon or of Podman, and it does not
count a container that mounts a directory above `container.conf/`, such as the whole of
`$STACK_ROOT`.

A stack that was moved here is also refused if its Compose files keep data in
`container.conf/`. gitmops can only tell after it has copied the files from Git. So data
that you have put there by hand is gone from its place for a moment, until gitmops puts
the files back from the copy it made before. If gitmops is killed in between, the data
stays away until the next run, which puts it back first. A running container that gitmops
does not see, as above, can find its files missing or inconsistent meanwhile.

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
by `docker compose ls`. For an adopted stack, first check the relative bind mounts as in
[First run](#first-run): if it was started in another directory, this command would
start it with other, maybe empty, directories.

```sh
docker compose --project-directory . -p <project> \
  --env-file container.conf/.env --env-file secrets.env \
  -f container.conf/docker-compose.yml -f container.conf/production.yml up -d
```

After a deployment by gitmops that is the stack name without dots, but an adopted stack
can run under another name. With a wrong name, Compose starts a second project from the
same files, next to the running one and with the same data.
Compose stops if one of the files does not exist: leave out the `--env-file` of a
file that the stack does not have. If the repository has no `.env` for it, but you put one
into the stack directory by hand, gitmops uses that: name `.env` instead of
`container.conf/.env`. Use a fresh shell, because a variable that is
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
