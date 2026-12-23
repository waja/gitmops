<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Open questions

Decisions that are not made yet. They are settled before the code is written,
not guessed.

## Per-stack `data/` copy (#42)

1. **Tool.** `rsync -a --delete`, `cp -a --reflink=auto`, `tar`, or a
   filesystem snapshot (LVM, btrfs, ZFS) where available? How ownership, ACLs,
   extended attributes, hard links, sparse files and symlinks inside `data/` are
   handled; links are never followed out of `data/`.
2. **Location.** Under `/var/lib/gitmops/` next to the configuration backups, or
   a separate path in the local config (another filesystem or disk)? The path
   comes only from the local config.
3. **Retention.** How many copies per stack, and whether a copy is only removed
   once a later deploy of the stack has been confirmed good (the same question
   as for the configuration backups, see #32).
4. **Space check.** Free space (data size plus margin) is checked before `down`,
   so a stack is never stopped for a copy that cannot succeed. What happens when
   the check fails: skip the deploy, or deploy without a copy?
5. **Activation.** How a stack opts in: the local config on the host (a list of
   stack names), a marker inside the stacks repository, or both. A marker in the
   repository lets a repository change cause large copies on a host.
6. **Downtime and timeouts.** The copy runs while the stack is down. Whether a
   limit on size or duration is needed (timer interval, `flock`, service
   timeout).
7. **Scope.** Whether Docker named volumes are out of scope (proposal: yes, only
   `data/` bind mounts).
8. **Failed copy.** The status when the copy fails after `down` (the stack is
   brought back up on its previous files).

## Veto hook (#41)

1. What a missing or badly permissioned hook means for monitoring: the run stops
   before any stack is touched; which status and which `check_gitmops` result.
2. What the "old commit" argument is for a new stack without a previous
   deployment (proposal: `none`).
3. Whether the hook runs after a manual `rollback` (proposal: no), and whether
   it runs again after an automatic rollback (proposal: no; `retry` runs it).
4. The execution environment (working directory `/`, stdin from `/dev/null`, a
   minimal fixed environment without secrets, lock descriptor closed) and how
   its output is truncated into the journal; never into mail or Pushover.
5. The window between the permission check and the `exec` of the hook; how far
   the directory check narrows it and how it is documented in `SECURITY.md`.

## Soak time (#40)

1. How one-shot containers that exit with code 0 on purpose are recognised
   (proposal: exited with 0 and restart policy `no`), and how `up --wait` treats
   them; to be checked with real Docker.
2. Whether the default `GRACE_SECONDS=15` stays, and the polling interval.
3. The service timeout and timer interaction when a run takes `GRACE_SECONDS`
   per changed stack.

## Stacks in a nested directory (nextcloud-docker-multiinstance)

[nextcloud-docker-multiinstance](https://github.com/waja/nextcloud-docker-multiinstance)
puts each instance into `/srv/docker/nextcloud/<instance>/`, one level deeper
than gitmops expects. Until this is settled, keep such stacks out of the stacks
repository; what is not in there is never touched.

1. **Path.** Proposal: the repository stays flat (`hosts/<host>/<instance>/`),
   and the local config maps a stack name to another directory below
   `STACK_ROOT`. In the code only `stack_dir` knows the path. The checks for
   symlinks would have to cover the extra level.
2. **Secrets used for interpolation.** The instances keep passwords in
   `container.conf/.env`, for `${MYSQL_PASSWORD}` in the compose file. They must
   not be committed, and a sync deletes files that are not in the repository.
   `env_file` does not help, it only sets variables inside the container.
   Proposal: also pass `secrets.env` to compose as an `--env-file`. This
   concerns every stack with secrets in `.env`.
3. **Shared compose file.** The instances link to one `docker-compose.yml`
   outside their directory. The sync does not copy such links. Proposal: one
   copy per instance in the stacks repository.
