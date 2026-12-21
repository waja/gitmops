<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Icinga

`check_gitmops` is a plain Nagios-style plugin. It runs on the host itself
(Icinga agent, `command_endpoint`), reads `/var/lib/gitmops/state/*.json` and
changes nothing. It needs `bash` and `jq`, no root, no Docker, no Git.

```
check_gitmops [-d STATE_DIR] [--max-age MINUTES] [--pending-warn MINUTES]
```

Output is one line plus perfdata, for example:

```
GITMOPS OK - 4 stack(s) ok | stacks=4 ok=4 warn=0 crit=0 unknown=0 acked=0 last_run_age=120s;;1800
GITMOPS CRITICAL - CRIT: app=failed | stacks=4 ok=3 warn=0 crit=1 unknown=0 acked=0 last_run_age=120s;;1800
```

## What it reports

| State of a stack (or the host) | Result |
| --- | --- |
| `ok` | OK |
| `failed`, `rolled_back` | CRITICAL, unless acknowledged with `gitmops ack` (then OK) |
| `invalid`, `pull_failed` | CRITICAL |
| `skipped` (a priority stack failed) | CRITICAL |
| `held` (after a manual rollback), `orphan` (removed from the repo) | WARNING |
| repo status `fetch_failed` | WARNING |
| a new commit not deployed for longer than `--pending-warn` (default 30 min) | WARNING |
| last run older than `--max-age` (default 30 min) | CRITICAL |
| state directory or `_repo.json` missing, unreadable JSON, unknown status | UNKNOWN |

If several apply, CRITICAL wins over UNKNOWN, and UNKNOWN over WARNING. All
affected stacks are listed. The default of 30 minutes assumes the timer runs
every 5 minutes.

An acknowledgement belongs to the failed tree only. If the stack's tree changes
or a new failure happens, `gitmops` drops it, and the stack is CRITICAL again.
Acknowledge in gitmops and not in Icinga, so that further problems of the same
stack are not hidden.

## State fields the plugin reads

Per stack, `state/<stack>.json`:

| Field | Meaning |
| --- | --- |
| `status` | one of the states above |
| `failed_tree` | tree hash that failed (set with `failed` and `rolled_back`) |
| `ack.tree` | tree hash that was acknowledged; counts only if equal to `failed_tree` |
| `pending_since` | ISO time since when a new commit waits to be deployed (optional) |

`state/_repo.json` has `status` (`ok` or `fetch_failed`) and `time` of the last
run, written as `2026-01-31T12:00:00Z` (UTC). Any other time format is UNKNOWN.

`failed_tree`, `ack` and `pending_since` are written by the deploy parts of
gitmops (build-order step 3), which are not merged yet. Until then the plugin
reports `ok`, `orphan` and the repo state.

## Icinga 2 example

Install the plugin on every host (`install.sh` puts it into `/usr/local/bin`).

```
object CheckCommand "gitmops" {
  command = [ "/usr/local/bin/check_gitmops" ]
  arguments = {
    "--max-age" = "$gitmops_max_age$"
    "--pending-warn" = "$gitmops_pending_warn$"
  }
  vars.gitmops_max_age = 30
  vars.gitmops_pending_warn = 30
}

apply Service "gitmops" {
  check_command = "gitmops"
  command_endpoint = host.vars.agent_endpoint
  assign where host.vars.gitmops
}
```

```
object Host "host01.example.org" {
  vars.agent_endpoint = name
  vars.gitmops = true
}
```

## Permissions

The state files are written with mode 0600 for now, so only root can read them.
Run the check as root (for example through a sudo rule that allows exactly
`/usr/local/bin/check_gitmops`) or see `docs/open-questions.md`.
