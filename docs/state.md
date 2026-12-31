<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# State files

gitmops keeps its state as JSON under `STATE_DIR` (default `/var/lib/gitmops`):

```
STATE_DIR/               0711  others may pass through, not list
  state/                 0755  readable for the monitoring user
    <stack>.json         0644  one per stack
    _repo.json           0644  the host's repository status
  repo/                  0700  clone of the stacks repo
  backups/               0700  files saved before each sync
    <stack>/             0700
  inflight/              0700  markers of file syncs that are not confirmed
  moved/                 0700  confirmations for stacks moved here from another host
  unnamed/               0700  confirmations that volumes without a name are not needed
  tmp.*                  0700  exports of a running or killed file sync
  gitmops.lock           0600  run lock
  pin.json               0644  only during a recovery, see below
```

The state files hold no secrets (stack name, status, tree and commit hashes,
times). Everything else stays private to the owner. All state files are
replaced atomically (temp file, then `mv`) and keep these modes whatever the
umask is. Backup directories left by an older version with looser modes are
set to 0700 on the next run (the root and the per-stack level only; symlinks
are skipped, never followed).

All times are UTC in the form `2026-01-31T12:00:00Z`. Readers treat any other
form as invalid.

`moved/<stack>` is written by hand, with the command from gitmops' message, before a
stack that was moved here from another host may start. Its content stands for one move
and one tree in Git with the volumes and paths Compose resolves for each service, and for
the filesystems that hold them (UUID or network source, and the path in it). If any
of these changes, gitmops asks again. If a filesystem cannot be identified, no
confirmation counts. A successful deployment removes the file.

`unnamed/<stack>` is written the same way. It stands for the volumes without a name that
the containers of a stack have before gitmops takes it over. A successful deployment
removes it.

## `state/<stack>.json`

| Field | Meaning |
| --- | --- |
| `stack` | stack name |
| `status` | missing for a new stack that was never deployed, otherwise `ok`, `failed`, `rolled_back`, `invalid`, `pull_failed`, `sync_failed`, `skipped`, `held`, `orphan` |
| `tree` | tree hash of the last successfully deployed state. It stays the running state while a newer tree fails. |
| `commit` | commit of that deployment |
| `time` | when `status` last changed |
| `failed_tree` | optional: tree hash that failed |
| `ack` | optional: `{"tree": ..., "time": ...}`, the acknowledgement of a known failure |
| `restarting_since` | optional: when the stack was taken down by a deployment that has not succeeded since |
| `taken_over` | optional: `true` once a first deployment has taken down what ran before, until one succeeds. While this and `tree` are missing, or while `adopted` is set, a deployment looks for data in volumes without a name |
| `adopted` | optional: `true` if `adopt` has recorded a stack that gitmops has never taken down, until a deployment does |
| `stopped` | optional: `{"since": ..., "last": ..., "ids": [...], "gone": ...}`, the containers that a deployment has stopped for that look, until they run again or `down` has removed them. `since` is the first time, `last` the latest: `adopt <stack>` refuses a container from the list that is not running and was not started after `last`. `gone` is what `old_volumes` held before, or `null`. The next `run` that can ask the remote starts them, also if the clone cannot be fast-forwarded. With a `pin.json` its commit counts instead of the remote. Until then they stay stopped and the stack is `failed`: the remote may not have it any more. If they do not start, it stays `failed` and the run fails too. If the stack has left the repo, they stay stopped, the stack becomes an `orphan`, and this field goes, with `"left": true` only once its old files are back |
| `old_volumes` | optional: the volumes without a name that these containers use, until they run again or a deployment succeeds. If `down` has removed some of them, it stays until a deployment succeeds, also if the others run again |
| `filled` | optional: those of them that had data once the containers were stopped. They count as filled from then on |
| `pending_since` | optional: since when a new tree waits to be deployed |

### `failed_tree`

- Set together with `status` `failed` or `rolled_back`, to the tree that failed.
- While the stack's tree in Git equals `failed_tree`, `run` does not try again
  (no endless retry loop). `gitmops retry <stack>` will
  deploy it again on request (not implemented yet).
- When the tree in Git changes, the next run deploys it. `failed_tree` is removed
  right before that attempt's `down`, and set again if it fails.
- Not set for `invalid`, `pull_failed` and `sync_failed`: nothing was restarted
  on the host, so these are tried again on every run. An older `failed_tree` stays.

### `restarting_since`

- Set right before `down`, removed only by a successful deployment or by `adopt`.
  While it is set, `adopt` without a name skips the stack. `adopt <stack>` is how to say
  that it was started by hand: it looks at the files and services as described below.
  After `adopt`, `run` does not deploy that tree any more. `adopt` only looks at stacks that are in the repo and have a
  directory on the host.
- Without a name, `adopt` changes no stack that gitmops knows already, unless its status
  is `ok` or `orphan` and the tree in Git is the deployed `tree`. With a name it only
  changes that stack, if its files are those in Git and its services run.
- Also set when the containers are stopped to look at their volumes without a name, and
  removed when all of them run again.
- While it is set, the stack may be down. So the next run deploys it even if the
  tree in Git is the deployed `tree` again, but never the `failed_tree`.
- It also covers a run that was killed in the middle, and later attempts that end
  as `invalid`, `pull_failed` or `sync_failed`.

### `ack`

- Written by `gitmops ack <stack>`, only while `status` is `failed` or
  `rolled_back`. `ack.tree` is the `failed_tree` at that moment, `ack.time` is
  when it happened. The deploy status itself is not changed.
- Monitoring treats the stack as OK only while `ack.tree` equals
  `failed_tree` and the status is still `failed` or `rolled_back`.
- Removed on every new failure, also for the same tree (a `retry` that fails
  again), on a successful deployment and when a new deploy attempt for a changed
  tree starts. It never applies to `invalid`, `pull_failed`,
  `sync_failed` or `skipped`.

### `pending_since`

- Set by the first run that sees a tree in Git that differs from `tree` and
  from `failed_tree`, so a deployment will be attempted. Later runs leave it as
  it is while the stack stays pending.
- Removed when the attempt ends (any outcome: the resulting status takes over)
  and when the tree in Git equals the deployed tree again.
- Monitoring reports a stack as pending when it is older than a threshold. A
  value in the future (more than 60 s ahead) is invalid, not "fresh".
- For a new stack the file holds only `stack` and `pending_since`. It is removed
  if the stack leaves the repo before it was ever deployed.

### What ends a deploy attempt

| Step that fails | Status | Host |
| --- | --- | --- |
| no `production.yml` in the repo, two stacks with the same project name, `config`, a variable that is not set, existing containers under another project name or from another directory | `invalid` | previous files*, nothing restarted |
| a container keeps data in `container.conf/`, or Docker cannot tell | `invalid`, or `sync_failed` if that began during the backup | nothing changed, nothing restarted |
| copying the files or a link | `sync_failed` | previous files*, nothing restarted |
| `pull` | `pull_failed` | previous files*, nothing restarted |
| data in volumes without a name, found only once the containers were stopped | `invalid` | previous files*, the old containers were stopped and started again. If that fails: `failed`, without `failed_tree`, and the next run tries it again |
| for a stack that was moved here: the filesystem of its data is gone or another one after `down`, or after `up` | `failed`, without `failed_tree` | new files, the stack is down. If the second `down` fails, the message says so: containers may still run and write to the wrong place, stop them before you move any data. The next run looks again before it deploys |
| `down`, `up --wait` | `failed` | new files, the stack may be down (no rollback yet) |

\* If putting them back fails too, `container.conf/` may be inconsistent.
The marker then stays, and the next sync restores the files first.

`gitmops run` exits with 1 if a deployment failed in that run or a wrong link keeps
a stack from being `ok` again. If the tree goes
back to the deployed one after `invalid`, `pull_failed` or `sync_failed`, the
status is `ok` again without a restart, unless a link in the stack directory is
wrong. If `restarting_since` is set or an unconfirmed marker is left, the stack is
deployed again, with `down` and `up`.

If a state file cannot be written, the run stops: a stack is only taken down once
that is recorded, otherwise an interrupted deployment could not be made up for.
Other stacks are not deployed then, and `last_ok` stays, so monitoring notices.

`held` and its tree hash are defined together with `rollback` and `unhold`.

## `state/_repo.json`

| Field | Meaning |
| --- | --- |
| `status` | `ok` or `fetch_failed` |
| `head` | HEAD of the local clone |
| `time` | the last attempt, successful or not |
| `last_ok` | the last successful `run`, or `adopt` that skipped no stack for an unconfirmed or interrupted deployment or for its volumes without a name, or because of its status. `adopt <stack>` does not set it |

`last_ok` is set at the end of a run in which every attempted deployment
succeeded, also if there was nothing to deploy. A run that fails to fetch, aborts
later or cannot deploy a stack keeps the old value. A tree that failed before and
is not tried again does not count: its stack has its own status, and an
acknowledged failure must not make the runs look stale. The field is missing
until the first success. `status` `ok` only says that the fetch worked.
Monitoring uses `last_ok`, not `time`, for the stale-run check, so neither failed
fetches nor failed runs look fresh.

## `backups/` and `inflight/`

Before a stack's `container.conf` is overwritten, it is copied to
`backups/<stack>/<time>/container.conf`, with the deployed tree hash in `tree`
beside it. A backup whose `tree` file is missing or empty is incomplete and is
removed by the next sync; deleting a backup starts with that file. The marker `inflight/<stack>` names that backup until
the attempt has ended:

- **Confirmed** (the deployment succeeded and its state is written): the marker
  goes, and older backups are pruned to `BACKUP_KEEP`.
- **Reverted** (the sync failed, or the attempt ended before a restart): the
  saved files and their links are put back, marker and backup go. If only a link
  cannot be restored, that is reported as an error of its own.
- **Neither** (killed, or a failed deployment): the marker stays. The next sync
  of the stack puts the saved files back first, so unconfirmed files never
  become a backup. `gitmops adopt` skips a stack with a marker.

`gitmops run` removes `tmp.*` directories left by killed syncs once it holds the
run lock.

## `pin.json`

Written by `gitmops pin` after `STATE_DIR` was lost
([when to use it](temporary-paths.md#if-the-old-files-are-already-gone)). Without the
state, nothing says whose a compose project is once its containers are taken down.

| Field | Meaning |
| --- | --- |
| `commit` | the commit the compose projects were checked against |
| `daemon` | the ID of the Docker daemon they run on |
| `time` | when |
| `stacks` | the stacks of this host in that commit |
| `reserved` | compose projects that have no stack, named by the operator: `dirs` where they were (`./` is `STACK_ROOT`), `running` the service of each container that ran |

- While it exists, `run` and `adopt` do not fetch and only use `commit`, so a stack that
  is added meanwhile cannot take over a name. If the clone is somewhere else, they stop,
  with one exception: if `commit` is ahead of the clone, they move the clone forward to
  it, but not further. This happens when `gitmops pin` was killed after it wrote the pin
  and before it moved the clone. The new commit was already checked by then, so the
  recovery goes on with it. Only the clone in `REPO_DIR` changes, as with a normal
  fast-forward. It changes neither the pin nor when the pin is removed. If the clone is
  gone, they clone the repository again and go back to `commit`. If the branch was
  rewritten and does not contain it any more, they stop and you need a new `gitmops pin`.
- They check the projects again right before they deploy or adopt anything. Nothing is
  deployed or stopped if one in `STACK_ROOT` belongs to no stack and is not in `reserved`,
  if a stack has the name or directory of another project, wherever that is, or if it is
  another Docker daemon.
- Another `gitmops pin` keeps everything in `reserved`. Only for a project that is named
  again it records the current state. If it refuses the new commit, the pin and the clone
  stay as they were, but a lost clone is back.
- It is removed when every stack is `ok` and every project in `reserved` is back: all its
  containers belong to the recorded directory and run, and are healthy if they have a
  healthcheck, and every service in `running` is among them, with at least as many
  containers. Then a further container with `restart: "no"` may have ended with exit code
  0. A stopped, crashed or missing project keeps the pin, and so does another one with the
  same name.
- A gitmops version without `pin` ignores this file. Do not go back to one before the pin
  is gone.
- Until then every `run` checks this again and ends with an error (only not if another run
  is active, then it does nothing), and `last_ok` stays, so monitoring notices a forgotten
  pin.
