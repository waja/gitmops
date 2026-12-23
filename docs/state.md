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
  tmp.*                  0700  exports of a running or killed file sync
  gitmops.lock           0600  run lock
```

The state files hold no secrets (stack name, status, tree and commit hashes,
times). Everything else stays private to the owner. All state files are
replaced atomically (temp file, then `mv`) and keep these modes whatever the
umask is. Backup directories left by an older version with looser modes are
set to 0700 on the next run (the root and the per-stack level only; symlinks
are skipped, never followed).

All times are UTC in the form `2026-01-31T12:00:00Z`. Readers treat any other
form as invalid.

## `state/<stack>.json`

| Field | Meaning |
| --- | --- |
| `stack` | stack name |
| `status` | missing for a new stack that was never deployed, otherwise `ok`, `failed`, `rolled_back`, `invalid`, `pull_failed`, `skipped`, `held`, `orphan` |
| `tree` | tree hash of the last successfully deployed state. It stays the running state while a newer tree fails. |
| `commit` | commit of that deployment |
| `time` | when `status` last changed |
| `failed_tree` | optional: tree hash that failed |
| `ack` | optional: `{"tree": ..., "time": ...}`, the acknowledgement of a known failure |
| `pending_since` | optional: since when a new tree waits to be deployed |

### `failed_tree`

- Set together with `status` `failed` or `rolled_back`, to the tree that failed.
- While the stack's tree in Git equals `failed_tree`, `run` does not try again
  (no endless retry loop). `gitmops retry <stack>` deploys it again on request.
- When the tree in Git changes, the next run deploys it. `failed_tree` stays
  until that attempt ends: removed on success, replaced if it fails again.
- Not set for `invalid` and `pull_failed`: nothing was restarted on the host,
  so these are tried again on every run.

### `ack`

- Written by `gitmops ack <stack>`, only while `status` is `failed` or
  `rolled_back`. `ack.tree` is the `failed_tree` at that moment, `ack.time` is
  when it happened. The deploy status itself is not changed.
- Monitoring treats the stack as OK only while `ack.tree` equals
  `failed_tree` and the status is still `failed` or `rolled_back`.
- Removed on every new failure, also for the same tree (a `retry` that fails
  again), on a successful deployment and when a new deploy attempt for a changed
  tree starts. It never applies to `invalid`, `pull_failed` or `skipped`.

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

`held` and its tree hash are defined together with `rollback` and `unhold`.

## `state/_repo.json`

| Field | Meaning |
| --- | --- |
| `status` | `ok` or `fetch_failed` |
| `head` | HEAD of the local clone |
| `time` | the last attempt, successful or not |
| `last_ok` | the last `run` or `adopt` that got to its end |

`last_ok` is set at the end of a run and kept unchanged by a run that fails to
fetch or aborts later. A run counts as completed even if stacks failed: they
have their own status. The field is missing until the first success. `status`
`ok` only says that the fetch worked. Monitoring uses `last_ok`, not `time`, for
the stale-run check, so neither failed fetches nor aborted runs look fresh.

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
