#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# The Icinga plugin only reads state files; no Docker, no Git.

load test_helper

PLUGIN="$BATS_TEST_DIRNAME/../bin/check_gitmops"

chk() {
  "$PLUGIN" -d "$STATE_DIR" "$@"
}

# ago MINUTES: ISO time that long ago
ago() {
  date -u -d "$1 minutes ago" +%Y-%m-%dT%H:%M:%SZ
}

# repo STATUS [MINUTES_AGO [LAST_OK_MINUTES_AGO]]: time is the last attempt;
# last_ok defaults to the same time for status ok; "none" leaves it out.
repo() {
  mkdir -p "$STATE_DIR/state"
  jq -n --arg s "$1" --arg t "$(ago "${2:-1}")" '{status: $s, head: "abc", time: $t}' >"$STATE_DIR/state/_repo.json"
  local ok=${3:-}
  [[ -n $ok || $1 != ok ]] || ok=${2:-1}
  if [[ -n $ok && $ok != none ]]; then
    jq --arg t "$(ago "$ok")" '. + {last_ok: $t}' "$STATE_DIR/state/_repo.json" >"$T/r.json"
    mv "$T/r.json" "$STATE_DIR/state/_repo.json"
  fi
}

# stack NAME STATUS [JSON merged into the file]
stack() {
  mkdir -p "$STATE_DIR/state"
  jq -n --arg n "$1" --arg s "$2" --arg t "$(ago 1)" \
    '{stack: $n, status: $s, tree: "t1", commit: "c1", time: $t}' |
    jq --argjson extra "${3:-{\}}" '. + $extra' >"$STATE_DIR/state/$1.json"
}

@test "--help prints usage and exits 0" {
  run "$PLUGIN" --help
  [ "$status" -eq 0 ]
  [[ $output == *"Usage: check_gitmops"* ]]
}

@test "a missing state directory is UNKNOWN" {
  run chk
  [ "$status" -eq 3 ]
  [[ $output == "GITMOPS UNKNOWN"* ]]
}

@test "no run yet or no stacks is UNKNOWN" {
  mkdir -p "$STATE_DIR/state"
  run chk
  [ "$status" -eq 3 ]
  repo ok
  run chk
  [ "$status" -eq 3 ]
  [[ $output == *"no stack state files"* ]]
}

@test "healthy stacks are OK, with one line and perfdata" {
  repo ok
  stack app ok
  stack traefik ok
  run chk
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ $output == "GITMOPS OK - 2 stack(s) ok | stacks=2 ok=2 warn=0 crit=0 unknown=0 acked=0 last_run_age="* ]]
  [[ $output =~ last_run_age=[0-9]+s\ last_ok_age=[0-9]+s\;\;1800$ ]]
}

@test "failed, rolled_back, invalid, pull_failed, sync_failed and skipped are CRITICAL" {
  repo ok
  for st in failed rolled_back invalid pull_failed sync_failed skipped; do
    stack app "$st"
    run chk
    [ "$status" -eq 2 ]
    [[ $output == "GITMOPS CRITICAL - CRIT: app=$st"* ]]
  done
}

@test "held and orphan are WARNING" {
  repo ok
  for st in held orphan; do
    stack app "$st"
    run chk
    [ "$status" -eq 1 ]
    [[ $output == "GITMOPS WARNING - WARN: app=$st"* ]]
  done
}

@test "a failed fetch is WARNING" {
  repo fetch_failed 1 5
  stack app ok
  run chk
  [ "$status" -eq 1 ]
  [[ $output == *"repo=fetch_failed"* ]]
}

@test "a last run older than --max-age is CRITICAL" {
  repo ok 31
  stack app ok
  run chk
  [ "$status" -eq 2 ]
  [[ $output == *"last successful run 31 min ago"* ]]
  run chk --max-age 60
  [ "$status" -eq 0 ]
  repo ok 5
  run chk
  [ "$status" -eq 0 ]
}

@test "an acknowledged failure is OK for the same failed tree only" {
  repo ok
  stack app failed '{"failed_tree": "bad1", "ack": {"tree": "bad1", "time": "2026-01-01T00:00:00Z"}}'
  run chk
  [ "$status" -eq 0 ]
  [[ $output == *"1 acknowledged"* ]]
  stack app rolled_back '{"failed_tree": "bad1", "ack": {"tree": "bad1"}}'
  run chk
  [ "$status" -eq 0 ]
  # the tree changed since: the ack no longer applies
  stack app failed '{"failed_tree": "bad2", "ack": {"tree": "bad1"}}'
  run chk
  [ "$status" -eq 2 ]
  # no failed tree recorded: an ack cannot match it
  stack app failed '{"ack": {"tree": "bad1"}}'
  run chk
  [ "$status" -eq 2 ]
  stack app failed '{"failed_tree": "bad1"}'
  run chk
  [ "$status" -eq 2 ]
}

@test "an ack does not hide other problems" {
  repo ok
  stack app failed '{"failed_tree": "bad1", "ack": {"tree": "bad1"}}'
  stack db invalid
  run chk
  [ "$status" -eq 2 ]
  [[ $output == *"db=invalid"* && $output != *"app="* ]]
}

@test "an ack on a state that is not failed or rolled_back does not turn it OK" {
  repo ok
  stack app invalid '{"failed_tree": "bad1", "ack": {"tree": "bad1"}}'
  run chk
  [ "$status" -eq 2 ]
}

@test "a new commit that waits longer than --pending-warn is WARNING" {
  repo ok
  stack app ok "{\"pending_since\": \"$(ago 45)\"}"
  run chk
  [ "$status" -eq 1 ]
  [[ $output == *"app=pending 45 min"* ]]
  run chk --pending-warn 60
  [ "$status" -eq 0 ]
  stack app ok "{\"pending_since\": \"$(ago 5)\"}"
  run chk
  [ "$status" -eq 0 ]
}

@test "an unknown status or an unreadable file is UNKNOWN" {
  repo ok
  stack app weird
  run chk
  [ "$status" -eq 3 ]
  stack app ok
  echo '{not json' >"$STATE_DIR/state/db.json"
  run chk
  [ "$status" -eq 3 ]
  [[ $output == *"db=unreadable"* ]]
}

@test "an unreadable repo file or time is UNKNOWN" {
  stack app ok
  echo '{not json' >"$STATE_DIR/state/_repo.json"
  run chk
  [ "$status" -eq 3 ]
  echo '{"status": "ok"}' >"$STATE_DIR/state/_repo.json"
  run chk
  [ "$status" -eq 3 ]
}

@test "CRITICAL beats UNKNOWN beats WARNING, and everything is listed" {
  repo ok
  stack a held
  stack b weird
  run chk
  [ "$status" -eq 3 ]
  stack c failed
  run chk
  [ "$status" -eq 2 ]
  [[ $output == *"CRIT: c=failed; UNKNOWN: b=weird; WARN: a=held"* ]]
}

@test "bad options are UNKNOWN" {
  run "$PLUGIN" --nope
  [ "$status" -eq 3 ]
  run "$PLUGIN" --max-age abc
  [ "$status" -eq 3 ]
  run "$PLUGIN" --max-age 0
  [ "$status" -eq 3 ]
  run "$PLUGIN" --max-age
  [ "$status" -eq 3 ]
  run "$PLUGIN" -d
  [ "$status" -eq 3 ]
}

@test "the plugin never changes anything" {
  repo ok
  stack app failed
  stack db ok
  before=$(snapshot)
  chk || true
  after=$(snapshot)
  [ "$before" = "$after" ]
}

@test "only the ISO time that gitmops writes is accepted" {
  stack app ok
  for bad in "" yesterday "2026-13-45T99:99:99Z" "now"; do
    jq -n --arg t "$bad" '{status: "ok", time: $t}' >"$STATE_DIR/state/_repo.json"
    run chk
    [ "$status" -eq 3 ]
  done
}

@test "repeated fetch failures turn CRITICAL once last_ok is stale, however fresh time is" {
  stack app ok
  repo fetch_failed 1 10
  run chk
  [ "$status" -eq 1 ]
  [[ $output == *"last_ok_age=6"* ]]
  repo fetch_failed 1 45
  run chk
  [ "$status" -eq 2 ]
  [[ $output == *"CRIT: last successful run 45 min ago"* && $output == *"WARN: repo=fetch_failed"* ]]
  # --max-age applies to last_ok
  run chk --max-age 60
  [ "$status" -eq 1 ]
}

@test "last_ok decides, not time: a recent attempt does not hide an old success" {
  stack app ok
  repo ok 1 90
  run chk
  [ "$status" -eq 2 ]
  [[ $output =~ last_run_age=6[0-9]s\ last_ok_age=54[0-9][0-9]s\;\;1800 ]]
}

@test "a failed fetch without any recorded success is UNKNOWN" {
  stack app ok
  repo fetch_failed 1
  run chk
  [ "$status" -eq 3 ]
  [[ $output == *"no successful run recorded"* ]]
  [[ $output != *"last_ok_age"* ]]
}

@test "a fetch without a completed run does not count as a success" {
  stack app ok
  repo ok 1 none
  run chk
  [ "$status" -eq 3 ]
  [[ $output == *"no successful run recorded"* ]]
}

@test "a new stack without a status is pending, not unknown" {
  repo ok
  stack app ok
  jq -n --arg t "$(ago 5)" '{stack: "new", pending_since: $t}' >"$STATE_DIR/state/new.json"
  run chk
  [ "$status" -eq 0 ]
  jq -n --arg t "$(ago 31)" '{stack: "new", pending_since: $t}' >"$STATE_DIR/state/new.json"
  run chk
  [ "$status" -eq 1 ]
  [[ $output == *"new=pending 31 min"* ]]
}

@test "an invalid or future last_ok is UNKNOWN" {
  stack app ok
  jq -n --arg t "$(ago 1)" '{status: "ok", time: $t, last_ok: "yesterday"}' >"$STATE_DIR/state/_repo.json"
  run chk
  [ "$status" -eq 3 ]
  [[ $output == *"last_ok is not a valid time"* ]]
  jq -n --arg t "$(ago 1)" --arg f "$(date -u -d '10 minutes' +%Y-%m-%dT%H:%M:%SZ)" \
    '{status: "ok", time: $t, last_ok: $f}' >"$STATE_DIR/state/_repo.json"
  run chk
  [ "$status" -eq 3 ]
  [[ $output == *"last_ok is in the future"* ]]
}

@test "a pending_since in the future is UNKNOWN, a small clock skew is not" {
  repo ok
  stack app ok "{\"pending_since\": \"$(date -u -d '10 minutes' +%Y-%m-%dT%H:%M:%SZ)\"}"
  run chk
  [ "$status" -eq 3 ]
  [[ $output == *"app=pending_since in the future"* ]]
  stack app ok "{\"pending_since\": \"$(date -u -d '10 seconds' +%Y-%m-%dT%H:%M:%SZ)\"}"
  run chk
  [ "$status" -eq 0 ]
}
