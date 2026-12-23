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

# synced STACK: a sync whose deployment then succeeded
synced() {
  gmfn sync_stack_files "$1" && gmfn confirm_stack_files "$1"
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
  grep -q "stack=app files synced commit=$(git -C "$WORK" rev-parse --short=7 HEAD) tree=" "$LOGGER_LOG"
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
  synced app
  after=$(cd "$STACK_ROOT" && find app/data app/secrets.env app/notes.txt other -printf '%p %s %m %T@\n' | sort)
  [ "$before" = "$after" ]
}

@test "a second sync with new content replaces files and removes stale ones" {
  prepare
  synced app
  echo stale >"$STACK_ROOT/app/container.conf/stale.yml"
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
  [ ! -e "$STACK_ROOT/app/container.conf/stale.yml" ]
}

@test "the files are backed up before they are replaced" {
  prepare
  synced app
  [ ! -d "$STATE_DIR/backups/app" ]
  gmfn state_write app ok treeone commitone
  echo stale >"$STACK_ROOT/app/container.conf/stale.yml"
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  synced app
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
  synced app
  for v in v2 v3 v4 v5; do
    add_stack app $v
    commit_push $v
    gmfn sync_repo
    synced app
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
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
}

@test "a symlink pointing outside the stack is not copied" {
  prepare
  ln -s /etc/passwd "$WORK/hosts/host01/app/container.conf/evil"
  commit_push evil
  gmfn sync_repo
  synced app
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
  synced app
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
  [ -z "$(find "$STATE_DIR" -mindepth 1 -maxdepth 1 -name 'tmp.*' -printf x)" ]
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
  # DROP_ENV=1: the half-written state lacks .env, so a restore has to recreate it
  [[ -z \${DROP_ENV:-} ]] || rm -f "\${@: -1}.env"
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
  synced app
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
  [ -z "$(find "$STATE_DIR" -mindepth 1 -maxdepth 1 -name 'tmp.*' -printf x)" ]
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
  synced app
  mkdir -p "$T/elsewhere"
  mkdir -p "$STATE_DIR"
  ln -s "$T/elsewhere" "$STATE_DIR/backups"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"symlink"* ]]
  [ -z "$(ls -A "$T/elsewhere")" ]
  [ -z "$(find "$STATE_DIR" -mindepth 1 -maxdepth 1 -name 'tmp.*' -printf x)" ]
}

@test "a link whose file left the repo is removed, foreign links stay" {
  prepare
  synced app
  git -C "$WORK" rm -q hosts/host01/app/container.conf/.env
  commit_push "drop env"
  gmfn sync_repo
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [[ $output == *"dangling link"* ]]
  [ ! -e "$STACK_ROOT/app/container.conf/.env" ]
  [ ! -L "$STACK_ROOT/app/.env" ]
  [ -L "$STACK_ROOT/app/docker-compose.yml" ]
  gmfn confirm_stack_files app
  # a link we did not create is left alone
  ln -s somewhere-else "$STACK_ROOT/app/.env"
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [ "$(readlink "$STACK_ROOT/app/.env")" = somewhere-else ]
}

@test "a failed restore is reported as such, not as restored" {
  prepare v1
  synced app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  break_rsync
  BREAK_RESTORE=1 run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"restoring the previous files failed"* ]]
  [[ $output != *"previous files restored"* ]]
  # first sync, nothing to restore from; forget the marker of the run above
  rm -rf "$STACK_ROOT/app" "$STATE_DIR/inflight"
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
    synced app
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
    [ -z "$(find "$STATE_DIR" -mindepth 1 -maxdepth 1 -name 'tmp.*' -printf x)" ]
  done
}

@test "older backups survive a failed sync and a failed restore" {
  echo 'BACKUP_KEEP=2' >>"$T/gitmops.conf"
  prepare v1
  synced app
  for v in v2 v3; do
    add_stack app $v
    commit_push $v
    gmfn sync_repo
    synced app
  done
  [ "$(backup_count)" -eq 2 ]
  old=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | head -n1)
  add_stack app v4
  commit_push v4
  gmfn sync_repo
  break_rsync
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  # the files are restored, so the new backup is gone again; nothing was pruned
  [ "$(backup_count)" -eq 2 ]
  [ -d "$old" ]
  # a failed restore keeps the new backup, a second one is never made
  for _ in 1 2 3; do
    BREAK_RESTORE=1 run gmfn sync_stack_files app
    [ "$status" -ne 0 ]
    [ -d "$old" ]
    [ "$(backup_count)" -eq 3 ]
  done
  # a confirmed sync prunes down to BACKUP_KEEP again
  export PATH=${PATH#"$T/fakebin:"}
  rm -rf "$T/fakebin"
  synced app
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
  [ -z "$(find "$STATE_DIR" -mindepth 1 -maxdepth 1 -name 'tmp.*' -printf x)" ]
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
  synced app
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
  synced app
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

# --- ordering of prune, interrupted syncs, ownership -----------------------

# prepare_two_backups: BACKUP_KEEP=2, three successful syncs, so two backups exist.
# The fourth version is committed and fetched, not synced yet.
prepare_two_backups() {
  echo 'BACKUP_KEEP=2' >>"$T/gitmops.conf"
  prepare v1
  synced app
  for v in v2 v3; do
    add_stack app $v
    commit_push $v
    gmfn sync_repo
    synced app
  done
  [ "$(backup_count)" -eq 2 ]
  add_stack app v4
  commit_push v4
  gmfn sync_repo
}

@test "a link failure after a successful rsync puts the files back and adds no backup" {
  prepare_two_backups
  before=$(ls "$STATE_DIR/backups/app")
  rm "$STACK_ROOT/app/.env"
  echo local >"$STACK_ROOT/app/.env"
  : >"$LOGGER_LOG"
  for _ in 1 2 3; do
    run gmfn sync_stack_files app
    [ "$status" -ne 0 ]
    [[ $output == *"exists and is not a symlink"* ]]
    [[ $output == *"previous files restored"* ]]
    [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v3 ]
    [ "$(ls "$STATE_DIR/backups/app")" = "$before" ]
    [ ! -e "$STATE_DIR/inflight/app" ]
  done
  [ "$(cat "$STACK_ROOT/app/.env")" = local ]
  no_sync_logged
  # once the link problem is gone the sync works
  rm "$STACK_ROOT/app/.env"
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v4 ]
  [ "$(backup_count)" -eq 2 ]
}

# A fake rsync that stops the sync call half way, as a kill or a power loss
# would: new file written, stale file still there, no restore, nothing cleaned up.
interrupt_rsync() {
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/rsync" <<FAKE
#!/bin/bash
if [[ \$* == *--safe-links* ]]; then
  cp "\${@: -2:1}docker-compose.yml" "\${@: -1}docker-compose.yml"
  echo junk >"\${@: -1}partial"
  [[ -z \${DROP_ENV:-} ]] || rm -f "\${@: -1}.env"
  kill -KILL \$PPID
  exit 137
fi
exec $(command -v rsync) "\$@"
FAKE
  chmod +x "$T/fakebin/rsync"
  export PATH="$T/fakebin:$PATH"
}

stop_interrupting() {
  export PATH=${PATH#"$T/fakebin:"}
  rm -rf "$T/fakebin"
}

@test "an interrupted sync is detected and the saved files are put back first" {
  prepare v1
  synced app
  gmfn state_write app ok treeone commitone
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  interrupt_rsync
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  # the mix is on disk and the marker names the backup
  [ -e "$STACK_ROOT/app/container.conf/partial" ]
  [ -s "$STATE_DIR/inflight/app" ]
  stop_interrupting
  # a sync of the same tree notices it, restores, then syncs normally
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [[ $output == *"earlier file sync did not finish"* ]]
  [[ $output == *"interrupted sync restored"* ]]
  grep -q "stack=app commit=$(git -C "$WORK" rev-parse --short=7 HEAD) interrupted file sync restored" "$LOGGER_LOG"
  gmfn confirm_stack_files app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
  [ ! -e "$STACK_ROOT/app/container.conf/partial" ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  # the backup taken after the recovery is the real previous state, not the mix
  newest=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | tail -n1)
  [ "$(cat "$newest/container.conf/docker-compose.yml")" = v1 ]
  [ ! -e "$newest/container.conf/partial" ]
}

@test "an interrupted sync recovery also applies when the repo changed meanwhile" {
  prepare v1
  synced app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  interrupt_rsync
  run gmfn sync_stack_files app
  stop_interrupting
  echo v3 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v3
  gmfn sync_repo
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v3 ]
  [ ! -e "$STACK_ROOT/app/container.conf/partial" ]
}

@test "an interrupted first sync is recovered to an empty directory" {
  prepare
  interrupt_rsync
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [ "$(tr '\0' '|' <"$STATE_DIR/inflight/app")" = "none|$(realpath "$STACK_ROOT/app")|$(git -C "$WORK" rev-parse HEAD)|$(stat -c '%i:%W' "$STACK_ROOT/app/container.conf")|" ]
  stop_interrupting
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [[ $output == *"interrupted sync restored"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
  [ ! -e "$STACK_ROOT/app/container.conf/partial" ]
}

@test "when the recovery fails the sync stops and the marker stays" {
  prepare v1
  synced app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  interrupt_rsync
  run gmfn sync_stack_files app
  stop_interrupting
  break_rsync
  : >"$LOGGER_LOG"
  BREAK_RESTORE=1 run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"after the interrupted sync failed"* ]]
  grep -q 'stack=app commit=[0-9a-f]\{7\} restoring after an interrupted file sync failed' "$LOGGER_LOG"
  [ -s "$STATE_DIR/inflight/app" ]
  # nothing was overwritten on top of the unknown state
  [ -e "$STACK_ROOT/app/container.conf/partial" ]
  no_sync_logged
}

@test "a marker pointing to no usable backup refuses the sync" {
  prepare v1
  synced app
  mkdir -p "$STATE_DIR/inflight"
  printf '%s\0' /etc "$(realpath "$STACK_ROOT/app")" >"$STATE_DIR/inflight/app"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"no usable backup"* ]]
  [ -e "$STATE_DIR/inflight/app" ]
  # a backup without its tree file is not complete either
  mkdir -p "$STATE_DIR/backups/app/20990101T000000.1/container.conf"
  printf '%s\0' "$STATE_DIR/backups/app/20990101T000000.1" "$(realpath "$STACK_ROOT/app")" \
    >"$STATE_DIR/inflight/app"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"no usable backup"* ]]
}

@test "a symlinked marker or inflight directory is refused" {
  prepare v1
  synced app
  mkdir "$T/elsewhere"
  # the first sync created a real inflight directory; swap it for a link
  rm -rf "$STATE_DIR/inflight"
  ln -s "$T/elsewhere" "$STATE_DIR/inflight"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"inflight is a symlink"* ]]
  [ -z "$(ls -A "$T/elsewhere")" ]
  rm "$STATE_DIR/inflight"
  mkdir "$STATE_DIR/inflight"
  echo none >"$T/elsewhere/m"
  ln -s "$T/elsewhere/m" "$STATE_DIR/inflight/app"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"unreadable sync marker"* ]]
}

@test "a backup cut short before the sync is cleaned up on the next run" {
  prepare v1
  synced app
  mkdir -p "$STATE_DIR/backups/app/20990101T000000.1/container.conf"
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  synced app
  [ ! -e "$STATE_DIR/backups/app/20990101T000000.1" ]
  [ "$(backup_count)" -eq 1 ]
}

@test "a confirmed sync leaves no marker" {
  prepare
  synced app
  [ ! -e "$STATE_DIR/inflight/app" ]
}

@test "the restore keeps the group of the saved files" {
  g=$(id -G | tr ' ' '\n' | grep -vx "$(id -g)" | head -n1)
  [ -n "$g" ] || skip "needs a second group"
  prepare v1
  synced app
  chgrp "$g" "$STACK_ROOT/app/container.conf/.env"
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  break_rsync
  DROP_ENV=1 run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"previous files restored"* ]]
  [ "$(stat -c %g "$STACK_ROOT/app/container.conf/.env")" = "$g" ]
}

@test "the recovery after an interrupted sync keeps the group as well" {
  g=$(id -G | tr ' ' '\n' | grep -vx "$(id -g)" | head -n1)
  [ -n "$g" ] || skip "needs a second group"
  prepare v1
  synced app
  chgrp "$g" "$STACK_ROOT/app/container.conf/.env"
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  interrupt_rsync
  DROP_ENV=1 run gmfn sync_stack_files app
  [ ! -e "$STACK_ROOT/app/container.conf/.env" ]
  stop_interrupting
  synced app
  [ "$(stat -c %g "$STACK_ROOT/app/container.conf/.env")" = "$g" ]
}

@test "the restore does not strip owner and group" {
  # as an ordinary user a chown cannot be shown, so look at what is asked of rsync
  prepare v1
  synced app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  break_rsync
  mv "$T/fakebin/rsync" "$T/fakebin/rsync.real"
  cat >"$T/fakebin/rsync" <<FAKE
#!/bin/bash
printf '%s\n' "\$*" >>"$T/rsync.calls"
exec "$T/fakebin/rsync.real" "\$@"
FAKE
  chmod +x "$T/fakebin/rsync"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [ "$(grep -c -e '--delete' "$T/rsync.calls")" -eq 2 ]
  [ "$(grep -e '--delete' "$T/rsync.calls" | grep -c -e '--no-owner')" -eq 1 ]
  [ "$(grep -v -e '--safe-links' "$T/rsync.calls" | grep -c -e '--no-owner\|--no-group')" -eq 0 ]
}

# --- findings of the second full review -------------------------------------

# sync_in_if: errexit is off inside the function when it is called like this
sync_in_if() {
  bash -c 'source "$1"; CONFIG_FILE=$2; load_config
    if sync_stack_files app; then echo RESULT=ok; else echo RESULT=failed; fi' _ \
    "$BATS_TEST_DIRNAME/../bin/gitmops" "$T/gitmops.conf"
}

@test "an old backup that cannot be removed is reported but does not fail the confirmation" {
  [ "$EUID" -ne 0 ] || skip "root ignores directory permissions"
  prepare_two_backups
  oldest=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | head -n1)
  gmfn sync_stack_files app
  chmod 500 "$oldest/container.conf"
  run gmfn confirm_stack_files app
  chmod 700 "$oldest/container.conf"
  [ "$status" -eq 0 ]
  [[ $output == *"cannot remove old backup $oldest"* ]]
  grep -q 'warning: stack=app old backups could not be removed' "$LOGGER_LOG"
  [ ! -e "$STATE_DIR/inflight/app" ]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v4 ]
}

@test "archive attributes in the repo do not drop or change files" {
  prepare
  synced app
  printf '%s\n' 'docker-compose.yml export-ignore' '.env export-subst' \
    >"$WORK/hosts/host01/app/container.conf/.gitattributes"
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  echo 'KEY=$Format:%H$' >"$WORK/hosts/host01/app/container.conf/.env"
  commit_push "archive attributes"
  gmfn sync_repo
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
  [ "$(cat "$STACK_ROOT/app/container.conf/.env")" = 'KEY=$Format:%H$' ]
  [ -L "$STACK_ROOT/app/docker-compose.yml" ]
}

@test "a container.conf that cannot be listed stops the sync before any write" {
  [ "$EUID" -ne 0 ] || skip "root ignores directory permissions"
  prepare
  mkdir -p "$STACK_ROOT/app/container.conf"
  echo deployed >"$STACK_ROOT/app/container.conf/docker-compose.yml"
  chmod 300 "$STACK_ROOT/app/container.conf"
  run sync_in_if
  chmod 755 "$STACK_ROOT/app/container.conf"
  [[ $output == *"cannot read $STACK_ROOT/app/container.conf"* ]]
  [[ $output == *"RESULT=failed"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = deployed ]
  [ ! -e "$STATE_DIR/inflight/app" ]
}

# prepare_interrupted: v1 deployed, the sync of v2 killed half way, marker present
prepare_interrupted() {
  prepare v1
  synced app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  interrupt_rsync
  run gmfn sync_stack_files app
  stop_interrupting
  [ -s "$STATE_DIR/inflight/app" ]
}

@test "the recovery does not read through symlinked backup parents" {
  prepare_interrupted
  for parent in backups backups/app; do
    mv "$STATE_DIR/$parent" "$T/moved"
    ln -s "$T/moved" "$STATE_DIR/$parent"
    run gmfn sync_stack_files app
    [ "$status" -ne 0 ]
    [[ $output == *"is a symlink, refusing to sync"* ]]
    # nothing restored, marker kept
    [ -e "$STACK_ROOT/app/container.conf/partial" ]
    [ -s "$STATE_DIR/inflight/app" ]
    rm "$STATE_DIR/$parent"
    mv "$T/moved" "$STATE_DIR/$parent"
  done
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
}

@test "the marker is not written through a planted symlink" {
  prepare
  mkdir -p "$STACK_ROOT/app" "$STATE_DIR/inflight"
  echo SECRET=1 >"$STACK_ROOT/app/secrets.env"
  ln -s "$STACK_ROOT/app/secrets.env" "$STATE_DIR/inflight/app.new"
  synced app
  [ "$(cat "$STACK_ROOT/app/secrets.env")" = SECRET=1 ]
  # no temporary file stays behind
  [ "$(ls -A "$STATE_DIR/inflight")" = app.new ]
}

@test "the recovery refuses a STACK_ROOT that points elsewhere now" {
  mv "$STACK_ROOT" "$T/disk1"
  ln -s "$T/disk1" "$STACK_ROOT"
  prepare_interrupted
  mkdir -p "$T/disk2/app/container.conf"
  echo other >"$T/disk2/app/container.conf/local.yml"
  ln -sfn "$T/disk2" "$STACK_ROOT"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"belongs to"*"disk1/app"* ]]
  [ "$(ls -A "$T/disk2/app/container.conf")" = local.yml ]
  [ -s "$STATE_DIR/inflight/app" ]
  # back on the original disk the recovery works
  ln -sfn "$T/disk1" "$STACK_ROOT"
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
}

# --- export straight from the blobs ----------------------------------------

@test "a failing mktemp fails the sync inside an if instead of ending the caller" {
  prepare
  mkdir -p "$T/fakebin"
  printf '#!/bin/bash\nexit 1\n' >"$T/fakebin/mktemp"
  chmod +x "$T/fakebin/mktemp"
  PATH="$T/fakebin:$PATH" run sync_in_if
  [[ $output == *"cannot create a temporary directory"* ]]
  [[ $output == *"RESULT=failed"* ]]
  [ ! -e "$STACK_ROOT/app/container.conf" ]
}

@test "a relative STATE_DIR works" {
  prepare
  cp "$T/gitmops.conf" "$T/rel.conf"
  sed -i "s#^STATE_DIR=.*#STATE_DIR=\"state\"#" "$T/rel.conf"
  [ -d "$T/state/repo" ]
  run bash -c 'cd "$1" && source "$2" && CONFIG_FILE=$3 && load_config && sync_stack_files app' _ \
    "$T" "$BATS_TEST_DIRNAME/../bin/gitmops" "$T/rel.conf"
  [ "$status" -eq 0 ]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
}

@test "a committed .index in the stack directory does not get in the way" {
  prepare
  echo whatever >"$WORK/hosts/host01/app/.index"
  echo v2 >"$WORK/hosts/host01/app/container.conf/.index"
  commit_push ".index files"
  gmfn sync_repo
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/.index")" = v2 ]
}

@test "attribute conversions do not change the synced content" {
  prepare
  printf '%s\n' 'ident.yml ident' 'crlf.yml text eol=crlf' \
    >"$WORK/hosts/host01/app/container.conf/.gitattributes"
  printf 'id: $Id$\n' >"$WORK/hosts/host01/app/container.conf/ident.yml"
  printf 'a\nb\n' >"$WORK/hosts/host01/app/container.conf/crlf.yml"
  commit_push "conversions"
  gmfn sync_repo
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/ident.yml")" = 'id: $Id$' ]
  # eol=crlf would turn 4 bytes into 6
  [ "$(wc -c <"$STACK_ROOT/app/container.conf/crlf.yml")" -eq 4 ]
}

@test "executable bits, nested directories and links inside the tree are kept" {
  prepare
  mkdir -p "$WORK/hosts/host01/app/container.conf/sub/deep"
  printf '#!/bin/sh\n' >"$WORK/hosts/host01/app/container.conf/run.sh"
  chmod 755 "$WORK/hosts/host01/app/container.conf/run.sh"
  echo x >"$WORK/hosts/host01/app/container.conf/sub/deep/f"
  ln -s sub/deep/f "$WORK/hosts/host01/app/container.conf/inner-link"
  commit_push "tree"
  gmfn sync_repo
  synced app
  [ -x "$STACK_ROOT/app/container.conf/run.sh" ]
  [ ! -x "$STACK_ROOT/app/container.conf/docker-compose.yml" ]
  [ "$(cat "$STACK_ROOT/app/container.conf/sub/deep/f")" = x ]
  [ "$(readlink "$STACK_ROOT/app/container.conf/inner-link")" = sub/deep/f ]
}

# gitlink SHA: record a submodule-like entry (mode 160000) without any submodule
add_gitlink() {
  git -C "$WORK" update-index --add --cacheinfo "160000,$(git -C "$WORK" rev-parse HEAD),$1"
  git -C "$WORK" commit -qm "gitlink $1"
  git -C "$WORK" push -q origin HEAD:main
}

@test "a gitlink as container.conf is refused and the deployed files stay" {
  prepare
  synced app
  git -C "$WORK" rm -rq --cached hosts/host01/app/container.conf
  rm -rf "$WORK/hosts/host01/app/container.conf"
  add_gitlink hosts/host01/app/container.conf
  gmfn sync_repo
  : >"$LOGGER_LOG"
  run sync_in_if
  [[ $output == *"not a plain directory"* ]]
  [[ $output == *"RESULT=failed"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
  [ -L "$STACK_ROOT/app/docker-compose.yml" ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  no_sync_logged
}

@test "a gitlink inside container.conf is refused as well" {
  prepare
  synced app
  add_gitlink hosts/host01/app/container.conf/vendor
  gmfn sync_repo
  run sync_in_if
  [[ $output == *"not a plain directory"* ]]
  [[ $output == *"RESULT=failed"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/.env")" = KEY=value ]
}

# --- odd paths and a failing listing ----------------------------------------

@test "a STATE_DIR symlink is detected with a trailing /. or /./ as well" {
  prepare
  mkdir -p "$T/elsewhere"
  for suffix in /. /./ //. /././; do
    rm -rf "$STATE_DIR"
    ln -s "$T/elsewhere" "$STATE_DIR"
    sed -i "s|^STATE_DIR=.*|STATE_DIR=\"$STATE_DIR$suffix\"|" "$T/gitmops.conf"
    run gmfn sync_stack_files app
    [ "$status" -ne 0 ]
    [[ $output == *"symlink"* ]]
    [ -z "$(ls -A "$T/elsewhere")" ]
  done
}

@test "pruning with a newline in the path deletes only old backups" {
  echo 'BACKUP_KEEP=1' >>"$T/gitmops.conf"
  d="$T/p"$'\n'"q"
  mkdir -p "$T/p" "$d/20240101T000000.1" "$d/20240101T000000.2" "$d/20240101T000000.3"
  echo precious >"$T/p/file"
  mkdir -p "$T/q/20240101T000000.1"
  gmfn prune_backups "$d"
  [ ! -e "$d/20240101T000000.1" ]
  [ ! -e "$d/20240101T000000.2" ]
  [ -d "$d/20240101T000000.3" ]
  [ "$(cat "$T/p/file")" = precious ]
  [ -d "$T/q/20240101T000000.1" ]
}

@test "pruning leaves directories alone that are not backups" {
  echo 'BACKUP_KEEP=1' >>"$T/gitmops.conf"
  mkdir -p "$T/b/20240101T000000.1" "$T/b/20240101T000000.2" "$T/b/notes"
  gmfn prune_backups "$T/b"
  [ ! -e "$T/b/20240101T000000.1" ]
  [ -d "$T/b/20240101T000000.2" ]
  [ -d "$T/b/notes" ]
}

@test "a listing that fails half way does not pass as a complete export" {
  prepare
  synced app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  # real ls-tree output, then a failure
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/git" <<FAKE
#!/bin/bash
$(command -v git) "\$@" || exit \$?
if [[ \$* == *ls-tree* ]]; then exit 1; fi
FAKE
  chmod +x "$T/fakebin/git"
  : >"$LOGGER_LOG"
  PATH="$T/fakebin:$PATH" run sync_in_if
  [[ $output == *"RESULT=failed"* ]]
  [[ $output == *"cannot export"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
  [ "$(cat "$STACK_ROOT/app/container.conf/.env")" = KEY=value ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  no_sync_logged
}

@test "a container.conf holding only a file named newline is backed up" {
  prepare
  mkdir -p "$STACK_ROOT/app/container.conf"
  : >"$STACK_ROOT/app/container.conf/"$'\n'
  synced app
  [ "$(backup_count)" -eq 1 ]
  b=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1)
  [ "$(find "$b/container.conf" -mindepth 1 -printf x)" = x ]
}

@test "a link whose target only differs by a trailing newline is replaced" {
  prepare v1
  synced app
  rm "$STACK_ROOT/app/.env"
  ln -s $'container.conf/.env\n' "$STACK_ROOT/app/.env"
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [ "$(readlink "$STACK_ROOT/app/.env")" = container.conf/.env ]
  [ "$(cat "$STACK_ROOT/app/.env")" = KEY=value ]
  gmfn confirm_stack_files app
  # and such a link is not taken for our own dangling one
  rm "$WORK/hosts/host01/app/container.conf/.env"
  commit_push "drop env"
  gmfn sync_repo
  rm "$STACK_ROOT/app/.env"
  ln -s $'container.conf/.env\n' "$STACK_ROOT/app/.env"
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [ -L "$STACK_ROOT/app/.env" ]
  # readlink adds its own newline after the target
  got=$(readlink "$STACK_ROOT/app/.env" && echo x)
  [ "$got" = $'container.conf/.env\n\nx' ]
}

@test "an interrupted sync is recovered when STATE_DIR contains a newline" {
  STATE_DIR="$T/state"$'\n'"dir"
  printf 'STATE_DIR=%q\n' "$STATE_DIR" >>"$T/gitmops.conf"
  prepare v1
  synced app
  echo v2 >"$WORK/hosts/host01/app/container.conf/docker-compose.yml"
  commit_push v2
  gmfn sync_repo
  interrupt_rsync
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  stop_interrupting
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [[ $output == *"interrupted sync restored"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
  gmfn confirm_stack_files app
  [ ! -e "$STATE_DIR/inflight/app" ]
}

@test "pruning never removes the backup just made, even if its name sorts first" {
  echo 'BACKUP_KEEP=1' >>"$T/gitmops.conf"
  d="$T/bk"
  mkdir -p "$d/20240101T000000.1" "$d/20990101T000000.1" "$d/20990101T000000.2"
  gmfn prune_backups "$d" "$d/20240101T000000.1"
  [ -d "$d/20240101T000000.1" ]
  [ ! -e "$d/20990101T000000.1" ]
  [ ! -e "$d/20990101T000000.2" ]
  # with room for two, the newest other one stays beside it
  echo 'BACKUP_KEEP=2' >>"$T/gitmops.conf"
  mkdir -p "$d/20990101T000000.1" "$d/20990101T000000.2"
  gmfn prune_backups "$d" "$d/20240101T000000.1"
  [ -d "$d/20240101T000000.1" ]
  [ ! -e "$d/20990101T000000.1" ]
  [ -d "$d/20990101T000000.2" ]
}

@test "a marker with a traversal path is refused, marker and files stay" {
  prepare v1
  synced app
  mkdir -p "$STATE_DIR/inflight"
  # complete backups, so that only the path itself can be the reason to refuse
  for d in backups/app/20240101T000000.1 backups/other/20240101T000000.1 backups; do
    mkdir -p "$STATE_DIR/$d/container.conf"
    echo foreign >"$STATE_DIR/$d/container.conf/docker-compose.yml"
    echo treeone >"$STATE_DIR/$d/tree"
  done
  before=$(cd "$STACK_ROOT" && find app -printf '%p %i %s %m %T@ %l\n' | sort)
  for path in ../other/20240101T000000.1 20240101T000000.1/../../other/20240101T000000.1 \
    20240101T000000.1/../20240101T000000.1 ..; do
    printf '%s\0' "$STATE_DIR/backups/app/$path" "$(realpath "$STACK_ROOT/app")" \
      "$(git -C "$WORK" rev-parse HEAD)" "$(stat -c '%i:%W' "$STACK_ROOT/app/container.conf")" \
      >"$STATE_DIR/inflight/app"
    cp "$STATE_DIR/inflight/app" "$T/marker"
    run gmfn sync_stack_files app
    [ "$status" -ne 0 ]
    [[ $output == *"no usable backup"* ]]
    cmp "$STATE_DIR/inflight/app" "$T/marker"
    [ "$(cd "$STACK_ROOT" && find app -printf '%p %i %s %m %T@ %l\n' | sort)" = "$before" ]
  done
}

# replaced_dir_is_refused: container.conf is swapped at the same path (the original
# is kept, so its inode cannot be reused), refused, and recovered once it is back.
replaced_dir_is_refused() {
  cp "$STATE_DIR/inflight/app" "$T/marker"
  mv "$STACK_ROOT/app/container.conf" "$T/original"
  mkdir "$STACK_ROOT/app/container.conf"
  echo other >"$STACK_ROOT/app/container.conf/local.yml"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"not the directory of the interrupted sync"* ]]
  [ "$(ls -A "$STACK_ROOT/app/container.conf")" = local.yml ]
  [ "$(cat "$STACK_ROOT/app/container.conf/local.yml")" = other ]
  cmp "$STATE_DIR/inflight/app" "$T/marker"
  rm -r "$STACK_ROOT/app/container.conf"
  mv "$T/original" "$STACK_ROOT/app/container.conf"
  synced app
  [ ! -e "$STACK_ROOT/app/container.conf/partial" ]
  [ ! -e "$STATE_DIR/inflight/app" ]
}

@test "the recovery refuses a replaced container.conf at the same path" {
  prepare_interrupted
  replaced_dir_is_refused
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
}

@test "the recovery of a first sync does not empty a replaced container.conf" {
  prepare
  interrupt_rsync
  run gmfn sync_stack_files app
  stop_interrupting
  replaced_dir_is_refused
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
}

@test "the recovery refuses a missing stack directory, as with an unmounted disk" {
  prepare_interrupted
  mv "$STACK_ROOT/app" "$T/unmounted"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"is missing or not the directory"* ]]
  [ ! -e "$STACK_ROOT/app" ]
  [ -s "$STATE_DIR/inflight/app" ]
  mv "$T/unmounted" "$STACK_ROOT/app"
  synced app
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
}

@test "a marker without identity or with another birth time is refused" {
  prepare_interrupted
  mapfile -d '' -t fields <"$STATE_DIR/inflight/app"
  # a reused inode number alone is not enough
  printf '%s\0' "${fields[@]:0:3}" "${fields[3]%:*}:1" >"$STATE_DIR/inflight/app"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"not the directory of the interrupted sync"* ]]
  printf '%s\0' "${fields[@]:0:3}" >"$STATE_DIR/inflight/app"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"not the directory of the interrupted sync"* ]]
  [ -e "$STACK_ROOT/app/container.conf/partial" ]
  [ -s "$STATE_DIR/inflight/app" ]
}

# --- confirm and revert ----------------------------------------------------

@test "repeated reverted attempts with BACKUP_KEEP=1 keep the working backup" {
  echo 'BACKUP_KEEP=1' >>"$T/gitmops.conf"
  prepare v1
  synced app
  gmfn state_write app ok treeone commitone
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  synced app
  gmfn state_write app ok treetwo committwo
  before=$(ls "$STATE_DIR/backups/app")
  add_stack app broken
  commit_push broken
  gmfn sync_repo
  for _ in 1 2 3; do
    gmfn sync_stack_files app
    [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = broken ]
    gmfn revert_stack_files app
    [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
    [ "$(ls "$STATE_DIR/backups/app")" = "$before" ]
    [ ! -e "$STATE_DIR/inflight/app" ]
  done
  [ "$(cat "$STATE_DIR/backups/app/$before/container.conf/docker-compose.yml")" = v1 ]
  [ "$(cat "$STATE_DIR/backups/app/$before/tree")" = treeone ]
}

@test "an attempt that is neither confirmed nor reverted never becomes a backup" {
  echo 'BACKUP_KEEP=1' >>"$T/gitmops.conf"
  prepare v1
  synced app
  gmfn state_write app ok treeone commitone
  for v in bad1 bad2 bad3; do
    add_stack app $v
    commit_push $v
    gmfn sync_repo
    gmfn sync_stack_files app
    [ "$(backup_count)" -eq 1 ]
    [ "$(cat "$STATE_DIR"/backups/app/*/container.conf/docker-compose.yml)" = v1 ]
    [ "$(cat "$STATE_DIR"/backups/app/*/tree)" = treeone ]
  done
}

@test "reverting the first sync leaves an empty container.conf and no links" {
  prepare
  gmfn sync_stack_files app
  [ -L "$STACK_ROOT/app/.env" ]
  gmfn revert_stack_files app
  [ -z "$(ls -A "$STACK_ROOT/app/container.conf")" ]
  [ ! -L "$STACK_ROOT/app/.env" ]
  [ ! -L "$STACK_ROOT/app/docker-compose.yml" ]
}

@test "a revert brings back a link the new files did not need" {
  prepare v1
  synced app
  git -C "$WORK" rm -q hosts/host01/app/container.conf/.env
  commit_push "drop env"
  gmfn sync_repo
  gmfn sync_stack_files app
  [ ! -L "$STACK_ROOT/app/.env" ]
  gmfn revert_stack_files app
  [ "$(cat "$STACK_ROOT/app/.env")" = KEY=value ]
}

@test "a kill between the recorded success and the confirmation does not go back" {
  prepare v1
  synced app
  gmfn state_write app ok treeone commitone
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  gmfn sync_stack_files app
  gmfn state_write app ok treetwo "$(git -C "$WORK" rev-parse HEAD)"
  # no confirm_stack_files here
  add_stack app v3
  commit_push v3
  gmfn sync_repo
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [[ $output != *"restoring the saved files"* ]]
  newest=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | tail -n1)
  [ "$(cat "$newest/container.conf/docker-compose.yml")" = v2 ]
  [ "$(cat "$newest/tree")" = treetwo ]
}

@test "confirm and revert without a marker fail and change nothing" {
  prepare
  synced app
  before=$(snapshot)
  run gmfn confirm_stack_files app
  [ "$status" -ne 0 ]
  run gmfn revert_stack_files app
  [ "$status" -ne 0 ]
  [ "$(snapshot)" = "$before" ]
}

@test "a backup with an empty tree file counts as cut short" {
  prepare v1
  synced app
  mkdir -p "$STATE_DIR/backups/app/20990101T000000.1/container.conf" "$STATE_DIR/inflight"
  : >"$STATE_DIR/backups/app/20990101T000000.1/tree"
  printf '%s\0' "$STATE_DIR/backups/app/20990101T000000.1" "$(realpath "$STACK_ROOT/app")" \
    "$(git -C "$WORK" rev-parse HEAD)" "$(stat -c '%i:%W' "$STACK_ROOT/app/container.conf")" \
    >"$STATE_DIR/inflight/app"
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"no usable backup"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
  # without a marker it is removed
  rm "$STATE_DIR/inflight/app"
  synced app
  [ ! -e "$STATE_DIR/backups/app/20990101T000000.1" ]
}

@test "run removes exports of killed syncs, but only those and only with the lock" {
  add_stack app
  commit_push app
  host_has app
  gm adopt >/dev/null
  mkdir -p "$STATE_DIR/tmp.abc123/container.conf" "$STATE_DIR/tmp.keep" "$T/outside"
  echo x >"$T/outside/file"
  ln -s "$T/outside" "$STATE_DIR/tmp.link01"
  exec 7>"$STATE_DIR/gitmops.lock"
  flock -n 7
  gm run
  [ -d "$STATE_DIR/tmp.abc123" ]
  exec 7>&-
  gm run
  [ ! -e "$STATE_DIR/tmp.abc123" ]
  [ -d "$STATE_DIR/tmp.keep" ]
  [ -L "$STATE_DIR/tmp.link01" ]
  [ -e "$T/outside/file" ]
}

@test "a revert that cannot restore a link says so and does not count as complete" {
  prepare v1
  synced app
  git -C "$WORK" rm -q hosts/host01/app/container.conf/.env
  commit_push "drop env"
  gmfn sync_repo
  gmfn sync_stack_files app
  echo local >"$STACK_ROOT/app/.env"
  : >"$LOGGER_LOG"
  run gmfn revert_stack_files app
  [ "$status" -eq 2 ]
  [[ $output == *"exists and is not a symlink"* ]]
  grep -q 'error: stack=app .*previous files restored, but not all links' "$LOGGER_LOG"
  # the files themselves are back, nothing is left to restore
  [ "$(cat "$STACK_ROOT/app/container.conf/.env")" = KEY=value ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  [ "$(cat "$STACK_ROOT/app/.env")" = local ]
}

@test "the recovery brings the links back even if the sync after it fails" {
  prepare v1
  synced app
  git -C "$WORK" rm -q hosts/host01/app/container.conf/.env
  commit_push "drop env"
  gmfn sync_repo
  gmfn sync_stack_files app
  # neither confirmed nor reverted, and the next tree cannot be synced at all
  git -C "$WORK" rm -rq hosts/host01/app/container.conf
  mkdir -p "$WORK/hosts/host01/app"
  echo x >"$WORK/hosts/host01/app/other"
  commit_push "drop container.conf"
  gmfn sync_repo
  run gmfn sync_stack_files app
  [ "$status" -ne 0 ]
  [[ $output == *"no container.conf in the repo"* ]]
  [ "$(cat "$STACK_ROOT/app/.env")" = KEY=value ]
}

# kill_backup_removal: rm deletes the files of a backup but is killed before it is
# done with the directory
kill_backup_removal() {
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/rm" <<FAKE
#!/bin/bash
if [[ \$1 == -rf && \${@: -1} == */backups/app/* ]]; then
  $(command -v rm) -rf -- "\${@: -1}/container.conf/docker-compose.yml"
  kill -KILL \$PPID
  exit 137
fi
exec $(command -v rm) "\$@"
FAKE
  chmod +x "$T/fakebin/rm"
  export PATH="$T/fakebin:$PATH"
}

@test "a backup removal cut short during revert or prune leaves no backup that looks complete" {
  echo 'BACKUP_KEEP=1' >>"$T/gitmops.conf"
  prepare v1
  synced app
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  for fn in revert_stack_files confirm_stack_files; do
    gmfn sync_stack_files app
    if [[ $fn == confirm_stack_files ]]; then
      # something to prune
      mkdir -p "$STATE_DIR/backups/app/20200101T000000.1/container.conf"
      echo old >"$STATE_DIR/backups/app/20200101T000000.1/container.conf/docker-compose.yml"
      echo t >"$STATE_DIR/backups/app/20200101T000000.1/tree"
    fi
    kill_backup_removal
    run gmfn $fn app
    [ "$status" -ne 0 ]
    stop_interrupting
    for d in "$STATE_DIR"/backups/app/*; do
      [ ! -s "$d/tree" ] || [ -e "$d/container.conf/docker-compose.yml" ]
    done
  done
  # the next confirmed sync clears the leftovers
  add_stack app v3
  commit_push v3
  gmfn sync_repo
  synced app
  [ "$(backup_count)" -eq 1 ]
  [ "$(cat "$STATE_DIR"/backups/app/*/container.conf/docker-compose.yml)" = v2 ]
}

@test "a recorded success is recognised even if the stack became an orphan since" {
  prepare v1
  synced app
  gmfn state_write app ok treeone commitone
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  gmfn sync_stack_files app
  gmfn state_write app ok treetwo "$(git -C "$WORK" rev-parse HEAD)"
  # killed before the confirmation; the stack leaves the repo and comes back changed
  gmfn state_set_status app orphan
  add_stack app v3
  commit_push v3
  gmfn sync_repo
  gmfn sync_stack_files app
  newest=$(find "$STATE_DIR/backups/app" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | tail -n1)
  [ "$(cat "$newest/container.conf/docker-compose.yml")" = v2 ]
}

@test "adopt does not record a stack whose file sync was not confirmed" {
  prepare v1
  synced app
  gm adopt >/dev/null
  before=$(cat "$STATE_DIR/state/app.json")
  add_stack app v2
  commit_push v2
  gmfn sync_repo
  interrupt_rsync
  run gmfn sync_stack_files app
  stop_interrupting
  run gm adopt
  [ "$status" -eq 0 ]
  [[ $output == *"skipped app"* ]]
  [ "$(cat "$STATE_DIR/state/app.json")" = "$before" ]
  # the next sync still restores first
  run gmfn sync_stack_files app
  [ "$status" -eq 0 ]
  [ ! -e "$STACK_ROOT/app/container.conf/partial" ]
}
