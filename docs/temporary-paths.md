<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Move away from temporary paths

`gitmops.service` runs with `PrivateTmp=yes`: it has its own, empty `/tmp` and
`/var/tmp`, which are deleted after every run. Files the host has there are invisible
to it.

You only need this page if `STATE_DIR`, `REPO_DIR` or `STACK_ROOT` in
`/etc/gitmops/gitmops.conf` is below `/tmp` or `/var/tmp`, also through a symlink. With
the default paths, or any other permanent ones, there is nothing to move. To check:

```sh
sudo bash -c '. /etc/gitmops/gitmops.conf
  realpath -m "${STATE_DIR:=/var/lib/gitmops}" "${REPO_DIR:-$STATE_DIR/repo}" "${STACK_ROOT:-/srv/docker}"'
```

What happens if you do not move them:

- **`STATE_DIR`**: every run starts without any state, so gitmops takes all stacks for
  new ones and restarts them each time. `gitmops status` and `check_gitmops` read the
  old files on the host and do not notice.
- **`REPO_DIR`**: every run clones the repository again.
- **`STACK_ROOT`**: the files of the stacks are written to a place Docker cannot see.
- If the path is in `ReadWritePaths`, the service does not start at all
  (`status=226/NAMESPACE`).

## Move the data

Do this before you update to a version with these restrictions, or at least before the
service runs again. The examples move everything to the default paths. Leave out what
is not below a temporary path, and do not run `gitmops` by hand unless a step says so.

1. Stop the timer. Open a root shell (`sudo -i`), stay in it for all steps, and note the
   real old directories, without symlinks:

   ```sh
   systemctl stop gitmops.timer
   . /etc/gitmops/gitmops.conf
   old_state=$(realpath "${STATE_DIR:=/var/lib/gitmops}")
   old_repo=$(realpath "${REPO_DIR:-$STATE_DIR/repo}")
   old_stacks=$(realpath "${STACK_ROOT:-/srv/docker}")
   ```

2. Take the lock of gitmops, so that no run changes the files while you move them. If this
   prints `busy`, gitmops is running: wait and repeat the second line.

   ```sh
   exec 9>>"$old_state/gitmops.lock"
   flock -n 9 && echo locked || echo busy
   ```

3. Look for unfinished deployments, also if only `STACK_ROOT` moves. This must list
   nothing (or say that the directory does not exist), because the entries only work with
   the old paths:

   ```sh
   ls -A "$old_state/inflight"
   ```

   If it lists a stack, release the lock (`exec 9>&-`) and run `gitmops run`. It restores
   the files of that stack or finishes its deployment. Then start again at step 2. If the
   entry stays, repair the stack first and do not move anything.

4. Only if `STACK_ROOT` moves: stop every stack in its **old** directory. Its containers
   use the old paths, and gitmops refuses to deploy a stack that still has containers
   from another directory. `-p` takes the stack name without dots. If `docker compose ls`
   shows the stack under another name, use that one here. If the stack has a
   `secrets.env`, run `export COMPOSE_ENV_FILES=.env,secrets.env` first, and
   `unset COMPOSE_ENV_FILES` afterwards.

   ```sh
   cd "$old_stacks/<stack>"
   docker compose -p <stack> -f docker-compose.yml -f container.conf/production.yml down
   ```

   Do not use `down -v`, it deletes volumes.

5. Copy the data and keep the old directories for now. The targets must not exist yet, or
   `cp` puts the copy inside them. Remove empty ones with `rmdir`, and do not mix the data
   with files that are already there:

   ```sh
   cp -a "$old_state" /var/lib/gitmops
   cp -a "$old_stacks" /srv/docker
   ```

   Copy `$old_repo` to `/var/lib/gitmops/repo` in the same way if it is not inside
   `$old_state`.

6. Set the new paths in `/etc/gitmops/gitmops.conf`. `REPO_DIR` is a setting of its own,
   it does not follow `STATE_DIR` if it is set.

7. Install the new version. Make sure that
   `/etc/systemd/system/gitmops.service.d/10-paths.conf` contains exactly the new paths
   (the defaults already do), and that no other drop-in still names an old one:

   ```sh
   grep -rnE '(ReadWritePaths|StateDirectory)=' /etc/systemd/system/gitmops.service.d/
   systemctl daemon-reload
   ```

8. Only if `STACK_ROOT` moved: start every stack in its new directory, with the command
   from step 4, the stack name without dots, and `up -d` instead of `down`. gitmops does
   not do it, because nothing changed in Git.

9. If your monitoring calls `check_gitmops -d`, give it the new `STATE_DIR`.

10. Release the lock:

    ```sh
    exec 9>&-
    ```

## Check the result

```sh
systemctl show gitmops.service -p NeedDaemonReload -p StateDirectory -p ReadWritePaths
gitmops dry-run
systemctl start gitmops.service
journalctl -u gitmops.service -n 20
gitmops status
check_gitmops
```

- `systemctl show` lists the new paths and no others.
- `dry-run` does not want to deploy stacks that have not changed. If it does, the state
  was not copied: stop here and check step 5.
- After the start, `last_ok` in `STATE_DIR/state/_repo.json` has the time of this run.
  That shows that the service and the host use the same files.

Then start the timer again (`systemctl start gitmops.timer`) and delete the old
directories.

## If the old files are already gone

This happens, for example, when `/tmp` was emptied. Set the new paths as in steps 6 and 7.

- **`STACK_ROOT` is gone:** gitmops can only bring back `container.conf/`. Restore `data/`
  and `secrets.env` of every stack from your backup to the new `STACK_ROOT` first, and
  take the running containers down by hand. If `STATE_DIR` still exists, it says that the
  stacks are deployed, so delete `STATE_DIR/state/<stack>.json` of each. Then
  `gitmops run` deploys them.
- **Only `STATE_DIR` is gone:** `gitmops adopt` takes over the running stacks without a
  restart. It assumes that they already run what is in the repository now, and it skips
  stacks that have no directory in `STACK_ROOT`, so read its output. If the stacks may
  be behind the repository, use `gitmops run` instead, which deploys all of them again.
