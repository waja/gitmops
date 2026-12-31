<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Security policy

## Status and supported versions

gitmops is pre-alpha and has no releases yet. Security fixes go to the
`development` branch. Once releases exist, this section will name the supported
ones.

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub: open the repository's
**Security** tab and choose **Report a vulnerability**
(<https://github.com/waja/gitmops/security/advisories/new>). Do not open a
public issue or pull request for it.

This is a small project maintained in spare time, so there is no guaranteed
response time. Reports are acknowledged and handled on a best-effort basis.

## Trust model

gitmops is designed to run as root and apply whatever the stacks repository
contains; its systemd unit does not drop privileges. A Compose file can mount
host paths, publish ports and run privileged containers. Therefore:

- Anyone who can modify the branch gitmops follows (directly or through an
  accepted pull request) can effectively execute commands as root on every host
  that follows it. This is by design, not a vulnerability in gitmops.
- Protect that branch (pull requests required, restricted write access) and
  keep secrets out of the repository.
- gitmops does not itself verify commit signatures. It relies on the transport
  you configure and on who is allowed to write to the branch. Use SSH or HTTPS
  for `REPO_URL`: gitmops passes the URL to Git unchanged and does not reject
  unauthenticated schemes such as `http://` or `git://`.
- The config file is sourced as shell code. gitmops refuses it unless it is
  owned by root (or by the user running it) and not writable by group or others.
  The check runs on the opened file, so swapping the path between check and
  use does not help. It assumes that the file's owner is trusted and that only
  trusted users can write the file itself, as with `/etc/gitmops` owned by root.
  The trusted owner is root or the *effective* user of the gitmops process. When
  gitmops runs as root, including via `sudo` or the systemd unit, only files
  owned by root are accepted, also with `-c`. The user who called `sudo` is not
  trusted (`SUDO_USER` is ignored).
- The stack directories below `STACK_ROOT` and their `container.conf/` must be
  writable only by trusted users. Compose runs as root and reads the files there,
  so whoever can change them can execute commands as root, just like with the
  branch. gitmops does not check these permissions.
- gitmops deploys only to a Docker daemon that it reaches through a local socket
  (`unix://`). It writes the files of a stack and reads `secrets.env` on its own host,
  but bind mounts are paths on the host of the daemon, so any other endpoint is refused.
  It cannot tell if a local socket is forwarded to another machine: do not do that.
- A stack that is new on a host does not start with a volume that Compose has labelled
  for another project or that a container of another project uses, unless the Compose
  file declares it as `external`. Volumes without a label that no container uses and bind
  mounts have no owner that gitmops could check.
- A stack that was moved here from another host in Git starts only after someone has
  confirmed which service mounts which volume or path where, and on which filesystem
  (`STATE_DIR/moved/<stack>`). gitmops checks that they exist, not that they hold the right
  data and all of it. If the stack is started on the new host while the old one still has
  it in Git, that is no move. The filesystems are checked before `down`, right
  before `up` and right after it. In between, gitmops keeps these directories open, so
  that a normal `umount` is refused, also if gitmops is killed while Compose still runs.
  Not prevented are `umount -l`, a mount on top, the unmount of a filesystem further
  below such a directory, and the unmount of one that root may not read, such as an NFS
  share with `root_squash` (gitmops reports that it cannot keep it open): gitmops takes the stack down again if it sees a change after
  `up`, but until then the stack may have written to the wrong place. If the mount is back
  by then, or the run was killed, that goes unnoticed. A network share that only stops
  answering stays mounted, so nothing is written below it. gitmops cannot close this gap,
  because Docker and not gitmops mounts the directory into the container. An immutable
  mount point does, except for a mount on top: see "Move a stack to another host" in the
  README. One case goes unnoticed in any case: the filesystem is mounted below a mount that
  someone has made private (`mount --make-private`, systemd makes all mounts shared), and
  it is unmounted while `gitmops.service` starts the stack. The unmount is not refused
  then, and the service, which has its own view of the mounts, still sees the filesystem
  while Docker does not. The immutable mount point helps here as well. Nothing is
  checked later, for example when Docker starts the containers after a reboot, and not for
  stacks that were not moved.
- Stack directories whose names do not match `^[a-z0-9][a-z0-9._-]*$` are
  ignored.
- `STATE_DIR` is `0711` and `state/` is `0755` with `0644` JSON files, so a
  monitoring user can read the status. They hold no secrets. The clone, the
  backups and the lock file are private to the owner: the lock file must not be
  openable by others, because anyone who can open it could hold the lock and
  block runs. See `docs/state.md`.
- File sync makes `container.conf/` the same as in Git, so data of a container in there
  would be lost. gitmops looks at the mounts of all containers before it writes, and again
  right before `rsync`, also when it puts old files back. It refuses if a container may
  write to a directory there, or if a file in use is not from Git. In the moment between
  the last look and `rsync`, a container that is only just being created is not seen, and
  neither is a change to a single file from Git that a container may write to. Mount such
  files read-only. For a moved stack, gitmops reads the mounts from the Compose files only
  after the sync: if it refuses then, files in `container.conf/` that are not from Git were
  away until it has put them back, after an interruption until the next run. See "Data in
  container.conf" in the README.
- File sync writes with `rsync --delete`, so it refuses a symlinked
  `STATE_DIR`, `STATE_DIR/backups`, `STATE_DIR/backups/<stack>`, stack
  directory or `container.conf`.
  `STACK_ROOT` itself may be a symlink (for example `/srv/docker` pointing to
  another disk). That is a deliberate choice: it is set in the root-owned
  config, which is trusted code anyway, and everything below it is checked.
  If it changes while an interrupted sync is pending, nothing is restored.
  The same applies if `container.conf` was replaced at the same path (other
  storage mounted, directory created anew) or is missing: the sync marker records
  its inode and birth time. This is a check against accidents, with limits: on
  file systems without birth times a reused inode number goes unnoticed, and so
  does a block-level copy or snapshot of the same file system. File systems
  whose inode numbers change on remount are refused although nothing was replaced.

## Strongly recommended: secure your setup

gitmops runs as root on purpose. A separate user would need access to the Docker
socket, and that is as good as root: it can start a container that mounts the
whole host. It would also need to write to the stack directories, which would only
add a second way to become root. Do the following instead.

### 1. Protect the stacks repository

This matters most, because write access to the branch gitmops follows is root
access to the hosts.

- Protect the branch: changes only through pull requests, no force pushes, no
  exceptions for administrators. On GitHub, a private repository needs a paid plan
  for this. Without it, every account with write access can push directly.
- Give write access to as few accounts, apps and tokens as possible, and require
  two-factor authentication for the accounts. A bot that may merge, such as
  Renovate with automerge, counts as well.
- Give each host its own deploy key, read-only. A host that is broken into can then
  not change the repository, and its key can be revoked on its own. It can still
  read the configuration of all hosts, one more reason to keep secrets out.

### 2. Keep the restrictions of the service

By default, `gitmops.service` can only write to `/var/lib/gitmops`, `/srv/docker` and
a private `/tmp` and `/var/tmp`. Everything else is read-only for it, apart from
`/dev`, `/proc` and `/sys`, which `ProtectSystem=strict` leaves out. The two paths are
in `/etc/systemd/system/gitmops.service.d/10-paths.conf`, and without that file they are
read-only as well. `install.sh` creates it once and then leaves it alone.

- If you changed `STATE_DIR`, `REPO_DIR` or `STACK_ROOT` in `gitmops.conf`, **replace**
  the paths in `10-paths.conf`. systemd adds up the paths of all drop-ins, so with
  `systemctl edit` the defaults would stay writable. For example, with
  `STATE_DIR=/data/gitmops`, `REPO_DIR=/data/gitmops/repo` and `STACK_ROOT=/srv/stacks`,
  this is the whole file:

  ```ini
  [Service]
  ReadWritePaths=/data/gitmops /srv/stacks
  ```

  `StateDirectory=` is only for a `STATE_DIR` in `/var/lib`, which systemd then creates.
  Create all other directories yourself. If one is missing, the service fails with
  `status=226/NAMESPACE`, or skips it if the path starts with `-`.
- If you already have another drop-in with `ReadWritePaths=` for these directories, add
  the paths to `10-paths.conf` and delete them from the other drop-in.
- After every change or update, run `sudo systemctl daemon-reload`. Until then, systemd
  may keep using an older unit without these restrictions. A run that is already active
  keeps the old ones until it ends. Then check what is loaded
  (`systemctl cat` only shows the files on disk):

  ```sh
  systemctl show gitmops.service -p NeedDaemonReload -p ProtectSystem -p StateDirectory -p ReadWritePaths
  ```

  It should say `NeedDaemonReload=no` and `ProtectSystem=strict`, and list your paths
  and **no others**.
- Do not put these directories under `/tmp` or `/var/tmp`. The service has its own
  private version of both, so it either fails with `status=226/NAMESPACE` or appears
  to work while nothing it writes reaches the host. If you have done so, see
  [Move away from temporary paths](docs/temporary-paths.md).
- `STACK_ROOT` (default `/srv/docker`) must exist before the first deployment, because the
  service cannot create it.
- Only if a stack builds images (`build:`), Docker has to write to `/root/.docker`.
  Before you commit such a stack, create the directory
  (`sudo mkdir -p -m 700 /root/.docker`), run `sudo systemctl edit gitmops.service`
  and add it (if gitmops has its own `DOCKER_CONFIG`, use that directory instead). This
  path is meant to come on top of the others:

  ```ini
  [Service]
  ReadWritePaths=/root/.docker
  ```

  Without it, the build fails with "read-only file system", and gitmops only tries
  again once the files of the stack change in the repository.

  Do this deliberately: it lets the service, which runs as root, change the Docker
  client configuration, registry logins and CLI plugins that root uses. Stacks without
  `build:` do not need it.
- Connect to the Git server once as root by hand, because the service cannot add
  its host key to `/root/.ssh/known_hosts`.
- This limits the damage of a bug in gitmops. It does **not** protect against a
  malicious Compose file: the Docker daemon runs outside these limits. It also does
  not apply when you run `gitmops` by hand.

### Rootless Docker

Only [rootless Docker](https://docs.docker.com/engine/security/rootless/) really
separates the containers from root. It is a larger change, for example for ports
below 1024 and the file ownership of existing volumes, and gitmops has not been
tested with it.

## What counts as a vulnerability

Examples: command injection or path traversal beyond what the Compose files
already allow, secrets written to logs, mail or notifications, files created
with unsafe permissions, or a way for a non-root user to influence a root run.
