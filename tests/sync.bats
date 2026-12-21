#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# Copying a stack's container.conf to the host. No Docker involved.

load test_helper

# prepare [CONTENT]: stack "app" with compose file and .env in the repo, clone fetched
prepare() {
  add_stack app "${1:-v1}"
  printf 'KEY=value\n' >"$WORK/hosts/host01/app/container.conf/.env"
  commit_push "app ${1:-v1}"
  gmfn sync_repo
}

@test "container.conf is copied and the two links are created" {
  prepare
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
  [ "$(cat "$STACK_ROOT/app/container.conf/.env")" = KEY=value ]
  [ "$(readlink "$STACK_ROOT/app/.env")" = container.conf/.env ]
  [ "$(readlink "$STACK_ROOT/app/docker-compose.yml")" = container.conf/docker-compose.yml ]
  [ "$(cat "$STACK_ROOT/app/docker-compose.yml")" = v1 ]
  grep -q 'stack=app files synced' "$LOGGER_LOG"
}

@test "data, secrets.env and other files in the stack directory are untouched" {
  prepare
  mkdir -p "$STACK_ROOT/app/data/db"
  echo precious >"$STACK_ROOT/app/data/db/file"
  echo SECRET=1 >"$STACK_ROOT/app/secrets.env"
  echo mine >"$STACK_ROOT/app/notes.txt"
  mkdir -p "$STACK_ROOT/other/container.conf"
  echo keep >"$STACK_ROOT/other/container.conf/x"
  chmod 640 "$STACK_ROOT/app/secrets.env"
  before=$(cd "$STACK_ROOT" && find app/data app/secrets.env app/notes.txt other -printf '%p %s %m %T@\n' | sort)
  gmfn sync_stack_files app
  after=$(cd "$STACK_ROOT" && find app/data app/secrets.env app/notes.txt other -printf '%p %s %m %T@\n' | sort)
  [ "$before" = "$after" ]
}

@test "a second sync with new content replaces files and removes stale ones" {
  prepare
  gmfn sync_stack_files app
  echo stale >"$STACK_ROOT/app/container.conf/stale.yml"
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  gmfn sync_stack_files app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
  [ ! -e "$STACK_ROOT/app/container.conf/stale.yml" ]
}

@test "the files are backed up before they are replaced" {
  prepare
  run gmfn sync_stack_files app
  [ ! -d "$STATE_DIR/backups/app" ]
  gmfn state_write app ok treeone commitone
  echo stale >"$STACK_ROOT/app/container.conf/stale.yml"
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  gmfn sync_stack_files app
  [ "$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | wc -l)" -eq 1 ]
  b=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1)
  [ "$(cat "$b/container.conf/docker-compose.yml")" = v1 ]
  [ "$(cat "$b/container.conf/stale.yml")" = stale ]
  [ "$(cat "$b/tree")" = treeone ]
  [ "$(stat -c %a "$b")" = 700 ]
}

@test "only the newest BACKUP_KEEP backups are kept" {
  echo 'BACKUP_KEEP=2' >>"$T/gitmops.conf"
  prepare
  gmfn sync_stack_files app
  for v in v2 v3 v4 v5; do
    add_stack app $v
    commit_push $v
    gmfn sync_repo
    gmfn sync_stack_files app
  done
  [ "$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | wc -l)" -eq 2 ]
  newest=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | tail -n1)
  [ "$(cat "$newest/container.conf/docker-compose.yml")" = v4 ]
}

@test "BACKUP_KEEP must be a positive integer" {
  echo 'BACKUP_KEEP=0' >>"$T/gitmops.conf"
  run gm status
  [ "$status" -ne 0 ]
  [[ $output == *"BACKUP_KEEP"* ]]
}

@test "the files come from the committed tree, not the working copy" {
  prepare
  echo tampered >"$STATE_DIR/repo/hosts/host01/app/container.conf/docker-compose.yml"
  gmfn sync_stack_files app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
}

@test "a symlink pointing outside the stack is not copied" {
  prepare
  ln -s /etc/passwd "$WORK/hosts/host01/app/container.conf/evil"
  commit_push evil
  gmfn sync_repo
  gmfn sync_stack_files app
  [ ! -e "$STACK_ROOT/app/container.conf/evil" ]
  [ ! -L "$STACK_ROOT/app/container.conf/evil" ]
}

@test "a symlinked stack directory or container.conf is refused" {
  prepare
  mkdir -p "$T/elsewhere"
  ln -s "$T/elsewhere" "$STACK_ROOT/app"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"symlink"* ]]
  [ -z "$(ls -A "$T/elsewhere")" ]
  rm "$STACK_ROOT/app"
  mkdir -p "$STACK_ROOT/app"
  ln -s "$T/elsewhere" "$STACK_ROOT/app/container.conf"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$T/elsewhere")" ]
}

@test "a wrong link is replaced, a real file is never overwritten" {
  prepare
  mkdir -p "$STACK_ROOT/app"
  ln -s somewhere-else "$STACK_ROOT/app/.env"
  gmfn sync_stack_files app
  [ "$(readlink "$STACK_ROOT/app/.env")" = container.conf/.env ]
  rm "$STACK_ROOT/app/docker-compose.yml"
  echo local >"$STACK_ROOT/app/docker-compose.yml"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"not a symlink"* ]]
  [ "$(cat "$STACK_ROOT/app/docker-compose.yml")" = local ]
}

@test "a stack without container.conf in the repo is refused and nothing is written" {
  mkdir -p "$WORK/hosts/host01/app"
  echo x >"$WORK/hosts/host01/app/README"
  commit_push nocc
  gmfn sync_repo
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"no container.conf"* ]]
  [ ! -e "$STACK_ROOT/app" ]
  [ -z "$(ls -A "$STATE_DIR" | grep '^tmp\.')" ]
}

@test "sourcing bin/gitmops does not run it" {
  run bash -c 'source "$1"' _ "$BATS_TEST_DIRNAME/../bin/gitmops"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "an invalid stack name or a relative STACK_ROOT is refused before anything is written" {
  prepare
  run gmfn sync_stack_files "../x"
  [ "$status" -ne 0 ]
  [[ $output == *"invalid stack name"* ]]
  run gmfn sync_stack_files "-bad"
  [ "$status" -ne 0 ]
  sed -i 's#^STACK_ROOT=.*#STACK_ROOT="relative/dir"#' "$T/gitmops.conf"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"absolute"* ]]
  [ ! -e relative ]
  [ -z "$(ls -A "$STACK_ROOT")" ]
}

# Fails if "files synced" was logged. The log file does not exist if nothing was
# logged. A plain "! grep" would not do: errexit ignores a negated command.
no_sync_logged() {
  [ ! -e "$LOGGER_LOG" ] || [ "$(grep -c 'files synced' "$LOGGER_LOG")" -eq 0 ]
}

# A fake rsync that fails the sync call after writing part of the new files.
break_rsync() {
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/rsync" <<FAKE
#!/bin/bash
if [[ \$* == *--safe-links* ]]; then
  cp "\${@: -2:1}docker-compose.yml" "\${@: -1}docker-compose.yml"
  echo junk >"\${@: -1}partial"
  exit 23
fi
# BREAK_RESTORE=1: the restore call fails as well
[[ -n \${BREAK_RESTORE:-} && \$* == *--delete* ]] && exit 23
exec $(command -v rsync) "\$@"
FAKE
  chmod +x "$T/fakebin/rsync"
  export PATH="$T/fakebin:$PATH"
}

@test "a failed rsync puts the previous files back" {
  prepare v1
  gmfn sync_stack_files app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  break_rsync
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"previous files restored"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
  [ "$(cat "$STACK_ROOT/app/container.conf/.env")" = KEY=value ]
  [ ! -e "$STACK_ROOT/app/container.conf/partial" ]
  [ -z "$(ls -A "$STATE_DIR" | grep '^tmp\.')" ]
}

@test "a failed first sync leaves an empty container.conf, not half the files" {
  prepare
  break_rsync
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$STACK_ROOT/app/container.conf")" ]
}

@test "a symlinked backups directory is refused and nothing is written through it" {
  prepare
  gmfn sync_stack_files app
  mkdir -p "$T/elsewhere"
  mkdir -p "$STATE_DIR"
  ln -s "$T/elsewhere" "$STATE_DIR/backups"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"symlink"* ]]
  [ -z "$(ls -A "$T/elsewhere")" ]
  [ -z "$(ls -A "$STATE_DIR" | grep '^tmp\.')" ]
}

@test "a link whose file left the repo is removed, foreign links stay" {
  prepare
  gmfn sync_stack_files app
  git -C "$WORK" rm -q hosts/host01/app/container.conf/.env
  commit_push "drop env"
  gmfn sync_repo
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [[ $output == *"dangling link"* ]]
  [ ! -e "$STACK_ROOT/app/container.conf/.env" ]
  [ ! -L "$STACK_ROOT/app/.env" ]
  [ -L "$STACK_ROOT/app/docker-compose.yml" ]
  # a link we did not create is left alone
  ln -s somewhere-else "$STACK_ROOT/app/.env"
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [ "$(readlink "$STACK_ROOT/app/.env")" = somewhere-else ]
}

@test "a failed restore is reported as such, not as restored" {
  prepare v1
  gmfn sync_stack_files app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  break_rsync
  BREAK_RESTORE=1 run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"restoring the previous files failed"* ]]
  [[ $output != *"previous files restored"* ]]
  # first sync, nothing to restore from
  rm -rf "$STACK_ROOT/app"
  BREAK_RESTORE=1 run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"restoring the previous files failed"* ]]
  [[ $output != *"previous files restored"* ]]
}

@test "a symlinked STATE_DIR is refused before anything is created in it" {
  prepare
  mkdir -p "$T/elsewhere"
  rm -rf "$STATE_DIR"
  ln -s "$T/elsewhere" "$STATE_DIR"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"STATE_DIR"*"symlink"* ]]
  [ -z "$(ls -A "$T/elsewhere")" ]
  [ ! -e "$STACK_ROOT/app" ]
}

# A fake cp that fails when it saves the stack files into a backup. With
# CP_MODE=tree it copies fine but makes writing the tree file impossible.
break_backup_cp() {
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/cp" <<FAKE
#!/bin/bash
if [[ \${@: -1} == */backups/*/container.conf ]]; then
  if [[ \${CP_MODE:-} == tree ]]; then
    $(command -v cp) "\$@" && mkdir "\$(dirname "\${@: -1}")/tree"
    exit 0
  fi
  mkdir -p "\${@: -1}" && echo half >"\${@: -1}/docker-compose.yml"
  exit 1
fi
exec $(command -v cp) "\$@"
FAKE
  chmod +x "$T/fakebin/cp"
  export PATH="$T/fakebin:$PATH"
}

backup_count() {
  find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | wc -l
}

@test "a failed backup stops the sync and leaves no incomplete backup" {
  for mode in copy tree; do
    rm -rf "$STACK_ROOT/app" "$STATE_DIR" "$T/fakebin"
    prepare v1
    gmfn sync_stack_files app
    add_stack app v2
    commit_push v2
    gmfn sync_repo
    before=$(backup_count 2>/dev/null || echo 0)
    break_backup_cp
    CP_MODE=$mode run gmfn sync_stack_files app
    [ "$status" -ne 0 ]
    [[ $output == *"backup of stack app failed"* ]]
    # nothing was synced
    [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
    # no half-written backup, no temp dir
    [ "$(backup_count 2>/dev/null || echo 0)" -eq "$before" ]
    [ -z "$(ls -A "$STATE_DIR" | grep '^tmp\.')" ]
  done
}

@test "older backups survive a failed sync and a failed restore" {
  echo 'BACKUP_KEEP=2' >>"$T/gitmops.conf"
  prepare v1
  gmfn sync_stack_files app
  for v in v2 v3; do
    add_stack app $v
    commit_push $v
    gmfn sync_repo
    gmfn sync_stack_files app
  done
  [ "$(backup_count)" -eq 2 ]
  old=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | head -n1)
  add_stack app v4
  commit_push v4
  gmfn sync_repo
  break_rsync
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  # the new backup is there, nothing was pruned
  [ "$(backup_count)" -eq 3 ]
  [ -d "$old" ]
  BREAK_RESTORE=1 run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [ -d "$old" ]
  [ "$(backup_count)" -eq 4 ]
  # a successful sync prunes down to BACKUP_KEEP again
  export PATH=${PATH#"$T/fakebin:"}
  rm -rf "$T/fakebin"
  gmfn sync_stack_files app
  [ "$(backup_count)" -eq 2 ]
  [ ! -d "$old" ]
}

@test "BACKUP_KEEP that could wrap around in Bash arithmetic is refused" {
  for v in 18446744073709551616 1000000 99999999999; do
    printf 'BACKUP_KEEP=%s\n' "$v" >"$T/extra"
    cp "$T/gitmops.conf" "$T/c2.conf"
    cat "$T/extra" >>"$T/c2.conf"
    chmod 600 "$T/c2.conf"
    run "$BATS_TEST_DIRNAME/../bin/gitmops" -c "$T/c2.conf" status
    [ "$status" -ne 0 ]
    [[ $output == *"BACKUP_KEEP"* ]]
  done
  echo 'BACKUP_KEEP=999999' >>"$T/gitmops.conf"
  gmfn load_config
}

@test "a STATE_DIR symlink is detected even with a trailing slash" {
  prepare
  mkdir -p "$T/elsewhere"
  rm -rf "$STATE_DIR"
  ln -s "$T/elsewhere" "$STATE_DIR"
  sed -i "s|^STATE_DIR=.*|STATE_DIR=\"$STATE_DIR/\"|" "$T/gitmops.conf"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"symlink"* ]]
  [ -z "$(ls -A "$T/elsewhere")" ]
}

@test "a committed container.conf symlink is refused before anything is changed" {
  mkdir -p "$T/hostfiles" "$WORK/hosts/host01/app"
  echo secret >"$T/hostfiles/host-only"
  ln -s "$T/hostfiles" "$WORK/hosts/host01/app/container.conf"
  commit_push "symlinked container.conf"
  gmfn sync_repo
  mkdir -p "$STACK_ROOT/app/container.conf"
  echo deployed >"$STACK_ROOT/app/container.conf/docker-compose.yml"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"not a plain directory"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = deployed ]
  [ ! -e "$STACK_ROOT/app/container.conf/host-only" ]
  [ -z "$(ls -A "$STATE_DIR" | grep '^tmp\.')" ]
}

@test "a failing ensure_link fails the sync also when called inside an if" {
  prepare
  mkdir -p "$STACK_ROOT/app"
  echo local >"$STACK_ROOT/app/docker-compose.yml"
  run bash -c 'source "$1"; CONFIG_FILE=$2; load_config
    if sync_stack_files app; then echo RESULT=ok; else echo RESULT=failed; fi' _ \
    "$BATS_TEST_DIRNAME/../bin/gitmops" "$T/gitmops.conf"
  [[ $output == *"RESULT=failed"* ]]
  no_sync_logged
}

@test "a dangling link that cannot be removed fails the sync" {
  [ "$EUID" -ne 0 ] || skip "root ignores directory permissions"
  prepare
  gmfn sync_stack_files app
  # the setup sync logged "files synced"; only the failing one is checked
  : >"$LOGGER_LOG"
  git -C "$WORK" rm -q hosts/host01/app/container.conf/.env
  commit_push "drop env"
  gmfn sync_repo
  # the stack directory is read-only, container.conf inside it stays writable
  chmod 555 "$STACK_ROOT/app"
  run bash -c 'source "$1"; CONFIG_FILE=$2; load_config
    if sync_stack_files app; then echo RESULT=ok; else echo RESULT=failed; fi' _ \
    "$BATS_TEST_DIRNAME/../bin/gitmops" "$T/gitmops.conf"
  chmod 755 "$STACK_ROOT/app"
  [[ $output == *"cannot remove dangling link"* ]]
  [[ $output == *"RESULT=failed"* ]]
  [ -L "$STACK_ROOT/app/.env" ]
  no_sync_logged
}

@test "a wrong link that cannot be replaced fails the sync" {
  [ "$EUID" -ne 0 ] || skip "root ignores directory permissions"
  prepare
  gmfn sync_stack_files app
  : >"$LOGGER_LOG"
  # both links were valid; now docker-compose.yml points elsewhere
  rm "$STACK_ROOT/app/docker-compose.yml"
  ln -s somewhere-else "$STACK_ROOT/app/docker-compose.yml"
  chmod 555 "$STACK_ROOT/app"
  run bash -c 'source "$1"; CONFIG_FILE=$2; load_config
    if sync_stack_files app; then echo RESULT=ok; else echo RESULT=failed; fi' _ \
    "$BATS_TEST_DIRNAME/../bin/gitmops" "$T/gitmops.conf"
  chmod 755 "$STACK_ROOT/app"
  [[ $output == *"RESULT=failed"* ]]
  [[ $output == *"cannot replace link $STACK_ROOT/app/docker-compose.yml"* ]]
  [ "$(readlink "$STACK_ROOT/app/docker-compose.yml")" = somewhere-else ]
  [ "$(readlink "$STACK_ROOT/app/.env")" = container.conf/.env ]
  no_sync_logged
}
