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
  it in Git, that is no move. The filesystem is checked right before the stack is
  started, not while it runs, and not for stacks that were not moved.
- Stack directories whose names do not match `^[a-z0-9][a-z0-9._-]*$` are
  ignored.
- `STATE_DIR` is `0711` and `state/` is `0755` with `0644` JSON files, so a
  monitoring user can read the status. They hold no secrets. The clone, the
  backups and the lock file are private to the owner: the lock file must not be
  openable by others, because anyone who can open it could hold the lock and
  block runs. See `docs/state.md`.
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

## What counts as a vulnerability

Examples: command injection or path traversal beyond what the Compose files
already allow, secrets written to logs, mail or notifications, files created
with unsafe permissions, or a way for a non-root user to influence a root run.
