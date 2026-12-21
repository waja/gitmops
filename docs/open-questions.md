<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Open questions

- **State file permissions.** The reconciler creates state files with `mktemp`
  (mode 0600), so the Icinga agent user cannot read them. The state holds no
  secrets (stack name, status, tree and commit hash, times). Proposal: write the
  state files with mode 0644 and keep `/var/lib/gitmops/state` at 0755 with the
  rest of `/var/lib/gitmops` closed. To be decided before the timer is enabled.
- **State fields for the plugin.** `check_gitmops` expects `failed_tree`,
  `ack.tree` and `pending_since` in the stack state, and the time of the last
  run in `_repo.json`. The reconciler must write them in the deploy PRs of #32
  (`failed_tree`/`ack` with E and F, `pending_since` when a changed tree is
  seen but not yet deployed). Names are a proposal.
- **"Last successful run".** `_repo.json` is rewritten by every run, also by a
  failed fetch. During a long `fetch_failed` streak the plugin therefore sees a
  fresh `time` and reports WARNING, never CRITICAL for a stale run. Proposal:
  also write `last_ok` into `_repo.json` and let the plugin use it.
