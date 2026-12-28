<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Move away from temporary paths

`gitmops.service` runs with `PrivateTmp=yes`: it has its own, empty `/tmp` and
`/var/tmp`, which are deleted after every run. Files the host has there are invisible
to it.

You only have to move data if `STATE_DIR`, `REPO_DIR` or `STACK_ROOT` in
`/etc/gitmops/gitmops.conf` is below `/tmp` or `/var/tmp`, also through a symlink. With
the default paths, or any other permanent ones, only
[check for other files](#other-files-below-tmp) that the service needs. `install.sh`
warns about paths that are written out in `gitmops.conf`. It does not run that file, so it
does not see a path that comes from a variable or leads through a symlink.

The commands on this page run `gitmops.conf` as root, like gitmops does. So first make sure
that it belongs to root and that nobody else can write to it:

```sh
ls -lL /etc/gitmops/gitmops.conf
```

Then check all three paths as gitmops sees them:

```sh
sudo bash -c 'STATE_DIR=/var/lib/gitmops REPO_DIR= STACK_ROOT=/srv/docker
  . /etc/gitmops/gitmops.conf
  realpath -m "$STATE_DIR" "${REPO_DIR:-$STATE_DIR/repo}" "$STACK_ROOT"'
```

What happens if you do not move them:

- **`STATE_DIR`**: every run starts without any state, so gitmops takes all stacks for
  new ones and restarts them each time. `gitmops status` and `check_gitmops` read the
  old files on the host and do not notice.
- **`REPO_DIR`**: every run clones the repository again.
- **`STACK_ROOT`**: the files of the stacks are written to a place Docker cannot see.
- If the path is in `ReadWritePaths`, the service does not start at all
  (`status=226/NAMESPACE`).

## Other files below `/tmp`

The service does not see any other host file there either, whatever the three paths are. That
matters for files that Compose reads itself (`env_file`, `include`, `extends`, the files of
`configs` and `secrets`, a build context) and for a Docker socket in `DOCKER_HOST`. The next
deployment of such a stack would be `invalid` or could not reach Docker. This lists the files
that name such a path:

```sh
sudo bash -c 'STATE_DIR=/var/lib/gitmops REPO_DIR= STACK_ROOT=/srv/docker
  . /etc/gitmops/gitmops.conf
  grep -rlsF /tmp/ "$STACK_ROOT"/*/container.conf "$STACK_ROOT"/*/secrets.env \
    /etc/gitmops/gitmops.conf /etc/systemd/system/gitmops.service.d'
```

Move what the service needs to a permanent directory and correct the path. Volumes and paths
inside a container are not affected, because Docker handles those itself.

## Move the data

Do this before you update to a version with these restrictions, or at least before the
service runs again. You can move one, two or all three paths, to the default ones or to
others. Do not run `gitmops` by hand unless a step says so. Until you are done, do not add,
remove or rename stacks in the stacks repository.

1. Open a root shell (`sudo -i`) and stay in it for all steps. Switch the timer off, also
   for a reboot, stop a run that may be active, and store the real old directories, without
   symlinks. The first line notes in a file how the timer was set. If you have to start
   again, it adds to the file, and the first entry counts:

   ```sh
   systemctl show gitmops.timer -p ActiveState -p UnitFileState | tee -a ~/gitmops-move.txt
   systemctl disable --now gitmops.timer
   systemctl stop gitmops.service
   STATE_DIR=/var/lib/gitmops REPO_DIR= STACK_ROOT=/srv/docker
   . /etc/gitmops/gitmops.conf
   old_state=$(realpath "$STATE_DIR")
   old_repo=$(realpath "${REPO_DIR:-$STATE_DIR/repo}")
   old_stacks=$(realpath "$STACK_ROOT")
   finished=
   ```

   This shell must use the same Docker as the service, otherwise the commands below change
   the wrong one. The settings can come from `gitmops.conf`, a drop-in or your shell. So
   this starts a copy of the service that only prints its settings and the ID of its Docker,
   replaces those of this shell with them and compares the IDs, also with the Docker that
   gitmops would use from this shell. It does not start gitmops and changes nothing in Docker:

   ```sh
   probe='STATE_DIR=/var/lib/gitmops REPO_DIR= STACK_ROOT=/srv/docker
     . /etc/gitmops/gitmops.conf >/dev/null
     for v in DOCKER_HOST DOCKER_CONTEXT DOCKER_CONFIG DOCKER_CERT_PATH DOCKER_TLS \
       DOCKER_TLS_VERIFY DOCKER_API_VERSION; do
       if [ -n "${!v+x}" ]; then export "$v"; printf "export %s=%q\n" "$v" "${!v}"; fi
     done
     printf "service_docker=%q\n" "$(docker info --format "{{.ID}}")"'
   check=$(mktemp -d /run/gitmops-check.XXXXXX)
   printf '%s\n' "$probe" >"$check/probe"
   # The unit with all its drop-ins, but with another command that needs no directories.
   systemctl daemon-reload
   (systemctl cat gitmops.service && printf '%s\n' '[Service]' ExecCondition= \
     ExecStartPre= ExecStart= ExecStartPost= ExecStop= ExecStopPost= StateDirectory= \
     ReadWritePaths= "ExecStart=/bin/bash $check/probe" "StandardOutput=file:$check/out" \
     StandardError=journal) >/run/systemd/system/gitmops-check.service &&
     systemctl daemon-reload && systemctl start gitmops-check.service || :
   unset DOCKER_HOST DOCKER_CONTEXT DOCKER_CONFIG DOCKER_CERT_PATH DOCKER_TLS \
     DOCKER_TLS_VERIFY DOCKER_API_VERSION service_docker
   if [ -s "$check/out" ]; then . "$check/out"; fi
   shell_docker=$(docker info --format '{{.ID}}') || :
   gitmops_docker=$(eval "$(bash "$check/probe")"; echo "$service_docker") || :
   rm -r "$check" /run/systemd/system/gitmops-check.service
   systemctl daemon-reload
   if [ -z "$service_docker" ] || [ "$service_docker" != "$shell_docker" ] ||
     [ "$service_docker" != "$gitmops_docker" ]; then
     echo "STOP: service ${service_docker:-reaches no Docker}, shell ${shell_docker:-reaches none},"
     echo "gitmops in this shell ${gitmops_docker:-reaches none}"
   elif [ "${first_docker:=$service_docker}" != "$service_docker" ]; then
     echo "STOP: the service used $first_docker before, now $service_docker"
   else
     echo "SAME DOCKER, go on: $service_docker"
   fi
   ```

   Only go on if it prints `SAME DOCKER`. Otherwise `journalctl -u gitmops-check.service`
   says why the service does not reach its Docker, for example because the socket is below
   `/tmp`. Two different IDs mean that something else differs, such as `HOME`, which selects
   the Docker context, or a variable from a drop-in that `gitmops.conf` uses: use a shell from
   `sudo -i` and `export` that variable. Do this again in every new shell.

   Then, if none of the old directories is lost, run `gitmops run` once. It may deploy
   stacks. After it, gitmops knows what was removed from the repository before.

   Now store the new directories. These are the defaults, change them if you want others. For a
   path that does not move, use the old one, for example `new_state=$old_state`:

   ```sh
   new_state=/var/lib/gitmops
   new_repo=$new_state/repo
   new_stacks=/srv/docker
   ```

   Check the result. It must say `stays` for exactly the paths you do not want to move. If it
   says `WRONG`, the copy in step 5 would fail or mix up files: choose other paths, next to
   each other or with the others inside `STATE_DIR`:

   ```sh
   new_state=$(realpath -m "$new_state")
   new_repo=$(realpath -m "$new_repo")
   new_stacks=$(realpath -m "$new_stacks")
   show() { [ "$2" = "$3" ] && echo "$1 stays: $2" || echo "$1 moves: $2 -> $3"; }
   show STATE_DIR "$old_state" "$new_state"
   show REPO_DIR "$old_repo" "$new_repo"
   show STACK_ROOT "$old_stacks" "$new_stacks"
   # The old and the new path, then new ones that must not be inside the new path.
   clash() {
     [ "$1" != "$2" ] || return 0
     case $2/ in "$1"/*) echo "WRONG: $2 is inside $1" ;; esac
     for dir in "${@:3}"; do
       case $dir/ in "$2"/*) echo "WRONG: $dir is inside $2" ;; esac
     done
   }
   clash "$old_state" "$new_state"
   clash "$old_repo" "$new_repo" "$new_state" "$new_stacks"
   clash "$old_stacks" "$new_stacks" "$new_state" "$new_repo"
   # Two moves in the order of step 5: the first must not write into what the second copies.
   mixed() {
     if [ "$1" = "$2" ] || [ "$3" = "$4" ]; then return 0; fi
     case $2/ in "$3"/*) echo "WRONG: $2 is inside $3" ;; esac
   }
   mixed "$old_state" "$new_state" "$old_repo" "$new_repo"
   mixed "$old_state" "$new_state" "$old_stacks" "$new_stacks"
   mixed "$old_repo" "$new_repo" "$old_stacks" "$new_stacks"
   ```

2. Take the lock of gitmops, so that no run changes the files while you move them. If this
   prints `busy`, gitmops is running: wait and repeat the last line.

   ```sh
   (umask 077 && : >>"$old_state/gitmops.lock")
   exec 9>>"$old_state/gitmops.lock"
   flock -n 9 && echo locked || echo busy
   ```

   A command that somebody started before may still know the old paths. This must list
   nothing, otherwise wait for it or stop it:

   ```sh
   pgrep -af '[/ ]gitmops( |$)'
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
   They are down until step 9, or longer if one does not start in the new directory: after
   step 7 you can only repair it there, not go back.

   First look at what runs, and from which directory. The list is added to the file, too:

   ```sh
   gitmops status
   docker compose ls -a | tee -a ~/gitmops-move.txt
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

   Do not use `down -v`, it deletes volumes. Then `docker compose ls -a` must not list any of
   these stacks. If it still does, or prints an error, solve that before you copy anything.

5. Copy the directories that move, and keep the old ones for now. This skips every path
   that stays, and a clone or stacks that already came along inside `STATE_DIR`. A new
   directory must not exist yet, or must be empty, and it cannot be a mount point itself, so
   use a directory below that. It only gets its name when its copy is complete:

   ```sh
   copy_dir() {
     if [ "$1" = "$2" ]; then echo "stays: $1"; return 0; fi
     case $finished in
       *"|$1>$2|"*) echo "already copied: $2"; return 0 ;;
       *">$2|"*) echo "$2 is already used"; return 1 ;;
     esac
     # A symlink that came along with STATE_DIR can lead back to an old place.
     if [ "$(realpath -m "$2")" != "$2" ]; then
       echo "$2 is really $(realpath -m "$2"), choose another path"; return 1
     fi
     if [ ! -d "$1" ]; then echo "$1 does not exist"; return 1; fi
     case $2/ in "$1"/*) echo "$2 is inside $1"; return 1 ;; esac
     if mountpoint -q "$2"; then echo "$2 is a mount point"; return 1; fi
     if [ -e "$2.incomplete" ]; then echo "delete $2.incomplete first"; return 1; fi
     if [ -e "$2" ] && [ -n "$(ls -A "$2")" ]; then echo "$2 is not empty"; return 1; fi
     mkdir -p "$(dirname "$2")" && cp -aT "$1" "$2.incomplete" &&
       command mv -T "$2.incomplete" "$2" && finished="$finished|$1>$2|" && echo "copied: $1 -> $2"
   }
   copy_unless_in_state() {
     if [ "${1#"$old_state"/}" = "${2#"$new_state"/}" ]; then return 0; fi
     # A symlink in STATE_DIR was copied as such: replace it with the files.
     if [ "$old_state" != "$new_state" ] && [ -L "$2" ] &&
       [ -L "$old_state/${2#"$new_state"/}" ]; then rm "$2"; fi
     copy_dir "$1" "$2"
   }
   copied=no
   copy_dir "$old_state" "$new_state" && copy_unless_in_state "$old_repo" "$new_repo" &&
     copy_unless_in_state "$old_stacks" "$new_stacks" && copied=yes
   [ "$copied" = yes ] && echo "ALL COPIED, go on" || echo "STOP, do not go on"
   ```

   After `STOP`, solve the cause and run the same commands again in the same shell. They
   only repeat what is missing. The commands of steps 6 and 7 do nothing before that. If you
   lose this shell before step 7, delete the new copies and start again at step 1. The first
   list in `~/gitmops-move.txt` then has the stacks you already stopped, for steps 6 and 9.

6. Only if `STACK_ROOT` moves: delete the state of every stack you stopped, in the **new**
   `STATE_DIR`, so that gitmops deploys it again. Keep `_repo.json`, and keep the file of
   a stack that `gitmops status` showed as `orphan`:

   ```sh
   [ "$copied" = yes ] && rm "$new_state/state/<stack>.json"
   ```

   Up to here you can still give up, but not if the version with these restrictions is
   already installed: its service cannot use the old paths, so go on with the move.
   Otherwise, delete these files in `$old_state/state/`, too, because gitmops does not
   notice that you stopped the stacks. Release the lock (`exec 9>&-`) and run `gitmops run`.
   It starts the stacks in the old directories. Start orphans there by hand, check with
   `docker compose ls` that everything from step 4 runs again, and set the timer as it was
   (see the end of the next section).

7. Replace the paths in `/etc/gitmops/gitmops.conf` with the lines that this prints:

   ```sh
   [ "$copied" = yes ] && printf '%s=%q\n' STATE_DIR "$new_state" REPO_DIR "$new_repo" \
     STACK_ROOT "$new_stacks"
   ```

   Then release the lock:

   ```sh
   exec 9>&-
   ```

8. Install the new version. Make sure that
   `/etc/systemd/system/gitmops.service.d/10-paths.conf` contains exactly these paths
   (it already has the defaults), and that no other drop-in still names an old one:

   ```sh
   grep -rnE '(ReadWritePaths|StateDirectory)=' /etc/systemd/system/gitmops.service.d/
   systemctl daemon-reload
   ```

   Then repeat the Docker check of step 1 in the same shell. It now shows whether the new
   version of the service still reaches the Docker where you stopped the stacks.

9. Only if `STACK_ROOT` moved: `gitmops run` starts the stacks in their new directories.
   It waits until they are healthy and reports those that are not. gitmops does not
   deploy orphans, start them by hand. Then compare `docker compose ls` with the first list
   in `~/gitmops-move.txt`: a stack that somebody removed from the repository in the
   meantime does not run, and gitmops does not report it. Start it by hand, too, if you
   still need it.

10. If `STATE_DIR` moved, call `check_gitmops` in your monitoring with `-d` and the new one.
    Without `-d` it reads `/var/lib/gitmops`.

## Check the result

```sh
systemctl show gitmops.service -p NeedDaemonReload -p StateDirectory -p ReadWritePaths
gitmops dry-run
systemctl start gitmops.service
journalctl -u gitmops.service -n 20
gitmops status
check_gitmops -d "$new_state"
```

- `systemctl show` lists the new paths and no others.
- `dry-run` does not want to deploy stacks that have not changed. If it does, the state
  was not copied: stop here and check step 5.
- After the start, `last_ok` in `STATE_DIR/state/_repo.json` has the time of this run.
  That shows that the service and the host use the same files.
- `gitmops status` shows every stack as `ok`. Orphans stay `orphan`: check yourself that
  their containers run and are healthy.
- No container still uses an old directory. A compose file with an absolute path keeps
  using it, whatever `STACK_ROOT` says. This lists the mounted directories of all
  containers, also of stopped ones:

  ```sh
  docker inspect -f '{{.Name}}: {{range .Mounts}}{{.Source}} {{end}}' $(docker ps -aq)
  ```

  If an old one is in the list, stop that stack and copy only this one directory again. If
  the new place already has it from step 5, rename that copy first:

  ```sh
  cp -aT <old directory> <new directory> && echo copied
  ```

  If this does not print `copied`, solve the cause, delete the incomplete new directory and
  copy again before you go on. Leave the rest of the stack alone, it may already have newer
  data in the new place. Then correct the path in the stacks repository and deploy the stack.
- Nothing else needs an old directory. In the same shell as before, this says for each one
  whether you can delete it. It keeps a directory that is still in use or has a new one
  inside, and one that a file in `container.conf/`, `secrets.env` or a symlink of a stack
  names, for example as `env_file`. It only prints the names of these files:

  ```sh
  for old in "$old_state" "$old_repo" "$old_stacks"; do
    why=
    for new in "$new_state" "$new_repo" "$new_stacks"; do
      case $new/ in "$old"/*) why="$new is in use" ;; esac
    done
    files=$(
      grep -rlsF -- "$old" "$new_stacks"/*/container.conf "$new_stacks"/*/secrets.env
      find "$new_stacks" -type l -lname "$old/*"
    ) || :
    [ -z "$files" ] || why="named in: $files"
    [ -z "$why" ] && echo "can be deleted: $old" || echo "KEEP $old: $why"
  done
  ```

  Correct a path that is named there, in the stacks repository, in `secrets.env` or in the
  symlink, and deploy the stack. The service cannot read files below `/tmp` or `/var/tmp`.
  If the old path was behind a symlink, also search for the name of the symlink.

If all of this is right and the applications have their data, rename the old directories that
can be deleted, and set the timer as it was in the first entry of `~/gitmops-move.txt`:

```sh
systemctl enable gitmops.timer # only if it was UnitFileState=enabled
systemctl start gitmops.timer  # only if it was ActiveState=active
```

Then delete `~/gitmops-move.txt`, so that a later move does not find old entries.

Delete the old directories once every stack was deployed again: the check only finds the old
path as it is written, not a relative one, one put together from variables or one in an
included file elsewhere.

If a stack does not start in its new directory, repair it there instead of going back: the
service cannot use the old paths any more. The old directory still has all files as they
were before the move. gitmops does not try a failed commit again by itself. So once the
cause is gone, delete the stack's file in `STATE_DIR/state/` and run `gitmops run`.

## If the old files are already gone

This happens, for example, when `/tmp` was emptied. Open a root shell and make sure that
gitmops does not run. The first line notes how the timer was set, for the end. The last
command must list nothing, otherwise wait for it or stop it:

```sh
systemctl show gitmops.timer -p ActiveState -p UnitFileState | tee -a ~/gitmops-move.txt
systemctl disable --now gitmops.timer
systemctl stop gitmops.service
pgrep -af '[/ ]gitmops( |$)'
```

Only then create the missing directories again, empty:

```sh
STATE_DIR=/var/lib/gitmops REPO_DIR= STACK_ROOT=/srv/docker
. /etc/gitmops/gitmops.conf
mkdir -p "$STATE_DIR" "${REPO_DIR:-$STATE_DIR/repo}" "$STACK_ROOT"
```

Only if `STATE_DIR` was gone: gitmops does not know any more which compose project belongs to
which stack. As soon as you stop one, Docker does not know it either, and a stack that is
added to the repository in the meantime could take over its name. So do not add any stack
until the pin is gone, except one that `gitmops pin` reports as missing. Install the new version
now, but do not start its service yet. Then do the Docker check of step 1 in this shell. Only
if it prints `SAME DOCKER`, pin the commit before you stop anything:

```sh
gitmops pin
```

It stops nothing. If a project in `STACK_ROOT` has no stack in the repository, or a stack has
the name of another project, it lists them and does not pin. Add the missing stack, rename
one of the two, or name the projects that deliberately have no stack:
`gitmops pin <project> <project>`. Only go on when it prints `pinned`. From then on,
`gitmops run` uses exactly this commit and this Docker, checks the projects again before it
deploys, and stops without a change if something does not match.

Then do all steps above. They also move what is still there. In step 9, always run
`gitmops run`, and mind these differences:

- **`STACK_ROOT` was gone:** gitmops can only bring back `container.conf/`.
  - In step 3, an entry belongs to an unfinished deployment in the lost directory. There
    are no files left to restore, so delete the entry. The files from before that
    deployment stay in `STATE_DIR/backups/<stack>/`.
  - Do steps 4 and 6 even if `STACK_ROOT` does not move. Otherwise gitmops takes the stacks
    for deployed and does not bring the files back.
  - After step 5, restore `data/` and `secrets.env` of every stack from your backup to the
    new `STACK_ROOT`. An orphan is not in the repository any more, so restore its
    `container.conf/`, too.
- **`STATE_DIR` was gone:**
  - In step 4, only stop the projects that `gitmops pin` printed. Leave any other alone.
  - If step 6 still finds a state file, delete it. `gitmops run` deploys all stacks again.
  - In step 9, start the projects without a stack by hand and then run `gitmops run` once
    more. It says `pin removed` when everything is back: all containers of these projects
    must run, a stopped one is not enough. Delete `STATE_DIR/pin.json` only if one of them
    is meant to stay down and all else is back. While the pin exists, `gitmops run` does not
    fetch anything new. If a stack needs a fix in the repository, commit it and repeat
    `gitmops pin` and `gitmops run`. The projects you named stay reserved. Only add a stack
    for one of them after the pin is gone.
  - Only if `STACK_ROOT` was not lost and does not move, you can use `gitmops adopt` instead,
    which takes over the running stacks without a restart. It assumes that they already run
    what is in the pinned commit, and it skips stacks that have no directory in
    `STACK_ROOT`, so read its output.
- **`REPO_DIR` was gone:** `gitmops run` clones the repository again.
