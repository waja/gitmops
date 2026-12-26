#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# What the reconciler writes into STATE_DIR: permissions and the repo status.

load test_helper

mode() { stat -c %a "$1"; }

# adopted: one stack in the repo and on the host, adopted once
adopted() {
  add_stack app v1
  commit_push "app v1"
  host_has app
  gm adopt >/dev/null
}

@test "state files are 0644 in a 0755 state/, STATE_DIR is only passable, the rest is private" {
  adopted
  [ "$(mode "$STATE_DIR")" = 711 ]
  [ "$(mode "$STATE_DIR/state")" = 755 ]
  [ "$(mode "$STATE_DIR/state/app.json")" = 644 ]
  [ "$(mode "$STATE_DIR/state/_repo.json")" = 644 ]
  [ "$(mode "$STATE_DIR/repo")" = 700 ]
}

@test "the permissions do not depend on the umask" {
  add_stack app v1
  commit_push "app v1"
  host_has app
  for u in 000 002 077; do
    rm -rf "$STATE_DIR"
    (
      umask "$u"
      gm adopt >/dev/null
    )
    [ "$(mode "$STATE_DIR")" = 711 ]
    [ "$(mode "$STATE_DIR/state")" = 755 ]
    [ "$(mode "$STATE_DIR/state/app.json")" = 644 ]
    [ "$(mode "$STATE_DIR/state/_repo.json")" = 644 ]
    [ "$(mode "$STATE_DIR/repo")" = 700 ]
    [ "$(mode "$STATE_DIR/gitmops.lock")" = 600 ]
  done
}

@test "replacing a state file keeps it at 0644" {
  adopted
  chmod 600 "$STATE_DIR/state/app.json" "$STATE_DIR/state/_repo.json"
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push "remove app"
  gm run
  [ "$(jq -r .status "$STATE_DIR/state/app.json")" = orphan ]
  [ "$(mode "$STATE_DIR/state/app.json")" = 644 ]
  [ "$(mode "$STATE_DIR/state/_repo.json")" = 644 ]
}

@test "directories and files left by an older version are tightened or opened as needed" {
  adopted
  chmod 700 "$STATE_DIR"
  chmod 755 "$STATE_DIR/repo"
  chmod 644 "$STATE_DIR/gitmops.lock"
  gm run
  [ "$(mode "$STATE_DIR")" = 711 ]
  [ "$(mode "$STATE_DIR/repo")" = 700 ]
  [ "$(mode "$STATE_DIR/gitmops.lock")" = 600 ]
}

@test "last_ok is the last completed run, time the last attempt" {
  adopted
  ok1=$(jq -r .last_ok "$STATE_DIR/state/_repo.json")
  [ "$ok1" != null ]
  mv "$ORIGIN" "$T/origin.gone"
  sleep 1
  run gm run
  [ "$status" -ne 0 ]
  [ "$(jq -r .status "$STATE_DIR/state/_repo.json")" = fetch_failed ]
  [ "$(jq -r .last_ok "$STATE_DIR/state/_repo.json")" = "$ok1" ]
  [ "$(jq -r .time "$STATE_DIR/state/_repo.json")" != "$ok1" ]
  sleep 1
  run gm run
  [ "$(jq -r .last_ok "$STATE_DIR/state/_repo.json")" = "$ok1" ]
  mv "$T/origin.gone" "$ORIGIN"
  sleep 1
  gm run
  [ "$(jq -r .status "$STATE_DIR/state/_repo.json")" = ok ]
  [ "$(jq -r .last_ok "$STATE_DIR/state/_repo.json")" != "$ok1" ]
  [ "$(mode "$STATE_DIR/state/_repo.json")" = 644 ]
}

@test "a failed first clone has no last_ok, and a broken _repo.json does not stop the status write" {
  rm -rf "$ORIGIN"
  run gm run
  [ "$status" -ne 0 ]
  [ "$(jq -r .status "$STATE_DIR/state/_repo.json")" = fetch_failed ]
  [ "$(jq 'has("last_ok")' "$STATE_DIR/state/_repo.json")" = false ]
  echo '{broken' >"$STATE_DIR/state/_repo.json"
  run gm run
  [ "$status" -ne 0 ]
  [ "$(jq -r .status "$STATE_DIR/state/_repo.json")" = fetch_failed ]
}

@test "the plugin accepts what the reconciler writes, run as another user would read it" {
  adopted
  run "$BATS_TEST_DIRNAME/../bin/check_gitmops" -d "$STATE_DIR"
  [ "$status" -eq 0 ]
  [[ $output == *"last_ok_age="* ]]
}

@test "existing permissive backup directories are restricted to 0700, links are not followed" {
  adopted
  # as an older version could have left them
  mkdir -p "$STATE_DIR/backups/app/20240101T000000.1" "$STATE_DIR/backups/web" \
    "$STATE_DIR/unrelated" "$T/outside"
  echo saved >"$STATE_DIR/backups/app/20240101T000000.1/tree"
  ln -s "$T/outside" "$STATE_DIR/backups/linked"
  chmod 755 "$STATE_DIR/backups" "$STATE_DIR/backups/web" "$STATE_DIR/unrelated" "$T/outside"
  chmod 775 "$STATE_DIR/backups/app"
  chmod 755 "$STATE_DIR/backups/app/20240101T000000.1"
  gm adopt >/dev/null
  [ "$(mode "$STATE_DIR/backups")" = 700 ]
  [ "$(mode "$STATE_DIR/backups/app")" = 700 ]
  [ "$(mode "$STATE_DIR/backups/web")" = 700 ]
  # not followed, not touched: the link target, the link, deeper levels, other paths
  [ "$(mode "$T/outside")" = 755 ]
  [ -L "$STATE_DIR/backups/linked" ]
  [ "$(mode "$STATE_DIR/backups/app/20240101T000000.1")" = 755 ]
  [ "$(mode "$STATE_DIR/unrelated")" = 755 ]
  [ "$(cat "$STATE_DIR/backups/app/20240101T000000.1/tree")" = saved ]
}

@test "a symlinked backups root is not followed either" {
  adopted
  mkdir -p "$T/outside/app"
  chmod 755 "$T/outside" "$T/outside/app"
  ln -s "$T/outside" "$STATE_DIR/backups"
  gm adopt >/dev/null
  [ "$(mode "$T/outside")" = 755 ]
  [ "$(mode "$T/outside/app")" = 755 ]
}

@test "a failed write of the repo status keeps the old file and stops the run" {
  adopted
  cp "$STATE_DIR/state/_repo.json" "$T/before.json"
  mkdir "$T/fakebin"
  cat >"$T/fakebin/jq" <<FAKE
#!/bin/bash
# a full disk: writing the repo status fails, everything else works
if [[ \$1 == -n && \$* == *last_ok* ]]; then exit 5; fi
exec $(command -v jq) "\$@"
FAKE
  chmod +x "$T/fakebin/jq"
  PATH="$T/fakebin:$PATH" run gm run
  [ "$status" -ne 0 ]
  [[ $output == *"cannot write $STATE_DIR/state/_repo.json"* ]]
  cmp "$STATE_DIR/state/_repo.json" "$T/before.json"
  # no temporary file stays behind
  [ "$(ls -A "$STATE_DIR/state" | sort | tr '\n' ' ')" = "_repo.json app.json " ]
}

@test "a run that aborts after a successful fetch does not move last_ok" {
  adopted
  ok1=$(jq -r .last_ok "$STATE_DIR/state/_repo.json")
  # the state directory is fine for the fetch, then a stack state cannot be read
  echo '{broken' >"$STATE_DIR/state/app.json"
  sleep 1
  run gm run
  [ "$status" -ne 0 ]
  [ "$(jq -r .status "$STATE_DIR/state/_repo.json")" = ok ]
  [ "$(jq -r .time "$STATE_DIR/state/_repo.json")" != "$ok1" ]
  [ "$(jq -r .last_ok "$STATE_DIR/state/_repo.json")" = "$ok1" ]
  # and the plugin goes CRITICAL for it once that is too long ago
  rm "$STATE_DIR/state/app.json"
  gmfn state_write app ok t c
  jq '.last_ok = (now - 3600 | strftime("%Y-%m-%dT%H:%M:%SZ"))' "$STATE_DIR/state/_repo.json" >"$T/r.json"
  mv "$T/r.json" "$STATE_DIR/state/_repo.json"
  run "$BATS_TEST_DIRNAME/../bin/check_gitmops" -d "$STATE_DIR"
  [ "$status" -eq 2 ]
  [[ $output == *"last successful run 60 min ago"* ]]
}

@test "pending_since is set once for new and changed stacks and dropped when nothing waits" {
  adopted
  add_stack app v2
  add_stack new
  commit_push change
  # no deployment happens while docker compose does not work
  docker_script '*' version 1
  run gm run
  p=$(jq -r .pending_since "$STATE_DIR/state/app.json")
  [[ $p =~ ^20[0-9-]+T[0-9:]+Z$ ]]
  [ "$(jq -r .status "$STATE_DIR/state/app.json")" = ok ]
  [ "$(jq -c keys "$STATE_DIR/state/new.json")" = '["pending_since","stack"]' ]
  [ "$(mode "$STATE_DIR/state/new.json")" = 644 ]
  sleep 1
  run gm run
  [ "$(jq -r .pending_since "$STATE_DIR/state/app.json")" = "$p" ]
  # the change is taken back and the new stack leaves the repo again
  add_stack app
  git -C "$WORK" rm -rqf hosts/host01/new
  commit_push back
  gm run
  [ "$(jq 'has("pending_since")' "$STATE_DIR/state/app.json")" = false ]
  [ ! -e "$STATE_DIR/state/new.json" ]
}

@test "a tree that already failed is not pending" {
  adopted
  add_stack app v2
  commit_push v2
  tree=$(git -C "$WORK" rev-parse HEAD:hosts/host01/app)
  jq --arg t "$tree" '.status = "failed" | .failed_tree = $t' "$STATE_DIR/state/app.json" >"$T/a.json"
  mv "$T/a.json" "$STATE_DIR/state/app.json"
  run gm run
  [ "$(jq 'has("pending_since")' "$STATE_DIR/state/app.json")" = false ]
}
