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

1. Open a root shell (`sudo -i`) and stay in it for all steps. Switch the timer off, also
   for a reboot, stop a run that may be active, and note the real old directories, without
   symlinks:

   ```sh
   systemctl disable --now gitmops.timer
   systemctl stop gitmops.service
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

4. Only if `STACK_ROOT` moves: stop all its stacks. Their containers use the old paths.
   First look at what runs, and from which directory:

   ```sh
   gitmops status
   docker compose ls -a
   ```

   gitmops deploys the stacks again in step 9, so repair a stack that is not `ok` before
   you go on. An `orphan` is fine, but you have to start it again yourself. The project name
   of a stack is its directory name without dots. If another directory already uses that
   name, gitmops will refuse the stack: solve that first, too.

   Then stop each stack under the project name from the list, those in
   `STACK_ORDER_FIRST` (such as `traefik`) last, because others may use their networks:

   ```sh
   cd / && docker compose -p <project> down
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
   `$old_state`. Go on only if every copy ended without an error. If one did not, solve the
   cause, remove the incomplete copy and repeat it.

6. Only if `STACK_ROOT` moves: delete the state of every stack you stopped, in the **new**
   `STATE_DIR`, so that gitmops deploys it again. Keep `_repo.json`, and keep the file of
   a stack that `gitmops status` showed as `orphan`:

   ```sh
   rm <new STATE_DIR>/state/<stack>.json
   ```

   Up to here you can still give up. gitmops does not notice that you stopped the stacks,
   so delete these files in `$old_state/state/` too, release the lock (`exec 9>&-`) and run
   `gitmops run`. It starts the stacks in the old directories.

7. Set the new paths in `/etc/gitmops/gitmops.conf`. `REPO_DIR` is a setting of its own,
   it does not follow `STATE_DIR` if it is set. Then release the lock:

   ```sh
   exec 9>&-
   ```

8. Install the new version. Make sure that
   `/etc/systemd/system/gitmops.service.d/10-paths.conf` contains exactly the new paths
   (the defaults already do), and that no other drop-in still names an old one:

   ```sh
   grep -rnE '(ReadWritePaths|StateDirectory)=' /etc/systemd/system/gitmops.service.d/
   systemctl daemon-reload
   ```

9. Only if `STACK_ROOT` moved: `gitmops run` starts the stacks in their new directories.
   It waits until they are healthy and reports those that are not. gitmops does not
   deploy orphans, start them by hand.

10. If your monitoring calls `check_gitmops -d`, give it the new `STATE_DIR`.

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
- `gitmops status` shows every stack as `ok`. Orphans stay `orphan`: check yourself that
  their containers run.
- No container still uses an old directory. A compose file with an absolute path keeps
  using it, whatever `STACK_ROOT` says. This lists the mounted directories of all
  containers, also of stopped ones:

  ```sh
  docker inspect -f '{{.Name}}: {{range .Mounts}}{{.Source}} {{end}}' $(docker ps -aq)
  ```

  If an old one is in the list, stop that stack, copy the data again, correct the path in
  the stacks repository and deploy it.

If all of this is right and the applications have their data, switch the timer on again
(`systemctl enable --now gitmops.timer`) and delete the old directories.

If a stack does not start in its new directory, repair it there instead of going back: the
service cannot use the old paths any more. The old directory still has all files as they
were before the move. gitmops does not try a failed commit again by itself. So once the
cause is gone, delete the stack's file in `STATE_DIR/state/` and run `gitmops run`.

## If the old files are already gone

This happens, for example, when `/tmp` was emptied. Switch the timer and the service off
as in step 1, set the new paths as in steps 7 and 8, and switch the timer on again only
when all stacks run.

- **`STACK_ROOT` is gone:** gitmops can only bring back `container.conf/`.
  1. If `STATE_DIR` still exists, look into `STATE_DIR/inflight`. An entry there belongs to
     an unfinished deployment in the lost directory, and gitmops refuses the stack as long
     as it exists. There are no files left to restore, so delete the entry. The files from
     before that deployment stay in `STATE_DIR/backups/<stack>/`.
  2. Restore `data/` and `secrets.env` of every stack from your backup to the new
     `STACK_ROOT`.
  3. Stop the running containers as in step 4.
  4. If `STATE_DIR` still exists, it says that the stacks are deployed, so delete
     `STATE_DIR/state/<stack>.json` of each. Then `gitmops run` deploys them. Keep the file
     of an orphan: it is not in the repository any more, so restore its `container.conf/`
     from your backup, too, and start it by hand.
- **Only `STATE_DIR` is gone:** `gitmops adopt` takes over the running stacks without a
  restart. It assumes that they already run what is in the repository now, and it skips
  stacks that have no directory in `STACK_ROOT`, so read its output. If the stacks may
  be behind the repository, use `gitmops run` instead, which deploys all of them again. It
  refuses a stack that runs under another project name and prints the command to stop it.
