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
GITMOPS OK - 4 stack(s) ok | stacks=4 ok=4 warn=0 crit=0 unknown=0 acked=0 last_run_age=120s last_ok_age=120s;;1800
GITMOPS CRITICAL - CRIT: app=failed | stacks=4 ok=3 warn=0 crit=1 unknown=0 acked=0 last_run_age=120s last_ok_age=120s;;1800
```

## What it reports

| State of a stack (or the host) | Result |
| --- | --- |
| `ok` | OK |
| `failed`, `rolled_back` | CRITICAL, unless acknowledged with `gitmops ack` (then OK) |
| `invalid`, `pull_failed`, `sync_failed` | CRITICAL |
| `skipped` (a priority stack failed) | CRITICAL |
| `held` (after a manual rollback), `orphan` (removed from the repo) | WARNING |
| repo status `fetch_failed` | WARNING |
| a new commit not deployed for longer than `--pending-warn` (default 30 min) | WARNING |
| last successful run (`last_ok`) older than `--max-age` (default 30 min) | CRITICAL |
| state directory or `_repo.json` missing, unreadable JSON, unknown status, no successful run recorded, an invalid or future `last_ok` or `pending_since` | UNKNOWN |

If several apply, CRITICAL wins over UNKNOWN, and UNKNOWN over WARNING. All
affected stacks are listed. The default of 30 minutes assumes the timer runs
every 5 minutes.

An acknowledgement belongs to the failed tree only. If the stack's tree changes
or a new failure happens, `gitmops` drops it, and the stack is CRITICAL again.
Acknowledge in gitmops and not in Icinga, so that further problems of the same
stack are not hidden.

## State fields the plugin reads

See [state.md](state.md) for the files, the fields and their lifecycle. The
plugin uses `status`, `failed_tree`, `ack.tree` and `pending_since` per stack
and `status`, `time` and `last_ok` from `_repo.json`.

The stale-run check uses `last_ok`, the last successful run, and not `time`, the
last attempt. Repeated failed fetches, runs that abort after the fetch, or runs
in which a deployment fails therefore end in CRITICAL once `last_ok` is older
than `--max-age`. A failed fetch alone is a WARNING. A stack whose failed tree is
not tried again does not make a run stale, it is reported per stack.

`rolled_back`, `skipped`, `held` and `ack` belong to parts of gitmops that are not
implemented yet. The plugin knows them already. A new stack that no deployment was
tried for yet has no `status`, only `pending_since`.

Perfdata: `last_run_age` is the age of the last attempt, `last_ok_age` the age
of the last successful run (with the CRITICAL threshold). `last_ok_age` is
left out if `last_ok` is missing or invalid.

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

`/var/lib/gitmops` is `0711` and `state/` is `0755` with `0644` files, so the
Icinga agent user can read the state without being root. The clone, the backups
and the lock file stay private (`0700`, `0700`, `0600`). Details in
[state.md](state.md).
