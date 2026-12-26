#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the shell commands of docs/temporary-paths.md as they are in the page.

# The page is run with eval: its variables are set there and expand there. bats runs
# every test in a subshell of its own.
# shellcheck disable=SC2016,SC2030,SC2031,SC2154,SC2329

load test_helper

PAGE="$BATS_TEST_DIRNAME/../docs/temporary-paths.md"

# block TEXT: the first sh block of the page that contains TEXT.
block() {
  awk -v text="$1" '
    /^ *```sh$/ { inside = 1; code = ""; next }
    /^ *```$/ { if (inside && index(code, text)) { printf "%s", code; found = 1; exit } inside = 0; next }
    inside { code = code $0 "\n" }
    END { exit !found }' "$PAGE"
}

# A deployed stack with data and secrets below $T/old. $1: the clone is inside or
# outside STATE_DIR.
old_host() {
  STATE_DIR="$T/old/state dir"
  STACK_ROOT="$T/old/stacks"
  REPO_DIR="$STATE_DIR/repo"
  [ "$1" = inside ] || REPO_DIR="$T/old/clone"
  write_conf "$STATE_DIR" "$REPO_DIR" "$STACK_ROOT"
  add_stack app
  commit_push init
  host_has app
  mkdir -p "$STACK_ROOT/app/data"
  echo precious >"$STACK_ROOT/app/data/file"
  echo secret >"$STACK_ROOT/app/secrets.env"
  chmod 600 "$STACK_ROOT/app/secrets.env"
  gm adopt
}

write_conf() {
  sed -i '/^\(STATE_DIR\|REPO_DIR\|STACK_ROOT\)=/d' "$T/gitmops.conf"
  printf '%s=%q\n' STATE_DIR "$1" REPO_DIR "$2" STACK_ROOT "$3" >>"$T/gitmops.conf"
}

# The commands of steps 1 and 2, with the new paths $1 (STATE_DIR), $2 (REPO_DIR) and
# $3 (STACK_ROOT) as shell code.
start_move() {
  systemctl() { :; }
  eval "$(block 'old_state=$(realpath' | sed "s|/etc/gitmops/gitmops.conf|$T/gitmops.conf|")"
  eval "$(block 'new_state=/var/lib/gitmops')"
  eval "new_state=$1 new_repo=$2 new_stacks=$3"
  eval "$(block 'show STATE_DIR')" >"$T/show"
  eval "$(block 'flock -n 9')" >"$T/lock"
  grep -qx locked "$T/lock"
}

# Step 5 in this shell, so that a repeated call knows what is done. Output in $T/copy.
copy() {
  eval "$(block 'copy_dir()')" >"$T/copy" 2>&1
}

@test "temporary paths: the defaults of the page are the defaults of gitmops" {
  eval "$(block 'new_state=/var/lib/gitmops')"
  [ "$new_state" = /var/lib/gitmops ]
  [ "$new_repo" = /var/lib/gitmops/repo ]
  [ "$new_stacks" = /srv/docker ]
}

@test "temporary paths: every combination of moved paths keeps the data and the state" {
  local base=$T where state repo stacks new_s new_r new_t before
  for where in inside outside; do
    for state in stays moves; do
      for repo in stays moves along; do
        for stacks in stays moves; do
          echo "clone $where: STATE_DIR $state, REPO_DIR $repo, STACK_ROOT $stacks"
          T=$base
          setup
          old_host "$where"
          before=$(cd "$T/old" && find . -type f -exec sha256sum {} +)
          new_s='$old_state' new_r='$old_repo' new_t='$old_stacks'
          [ "$state" = stays ] || new_s="'$T/new/lib/state dir'"
          [ "$repo" != moves ] || new_r="'$T/other/clone'"
          [ "$repo" != along ] || new_r='$new_state/repo'
          [ "$stacks" = stays ] || new_t="'$T/new/stacks'"
          start_move "$new_s" "$new_r" "$new_t"
          grep -q "^STATE_DIR $state: " "$T/show"
          grep -q "^STACK_ROOT $stacks: " "$T/show"
          copy
          cat "$T/copy"
          grep -qx "ALL COPIED, go on" "$T/copy"

          # The old files stay as they are.
          (cd "$T/old" && sha256sum -c --quiet <<<"$before")
          # Nothing is copied into itself or left half done.
          [ ! -e "$new_state/${old_state##*/}" ]
          [ ! -e "$new_stacks/stacks" ]
          [ -z "$(find "$T" -name '*.incomplete')" ]
          [ "$(cat "$new_stacks/app/data/file")" = precious ]
          [ "$(stat -c %a "$new_stacks/app/secrets.env")" = 600 ]

          # gitmops finds everything at the paths that step 7 prints.
          sed -i '/^\(STATE_DIR\|REPO_DIR\|STACK_ROOT\)=/d' "$T/gitmops.conf"
          eval "$(block "printf '%s=%q")" >>"$T/gitmops.conf"
          eval "$(block 'exec 9>&-')"
          (unset STATE_DIR REPO_DIR STACK_ROOT && gm dry-run) >"$T/plan"
          cat "$T/plan"
          grep -qx "app: unchanged" "$T/plan"
          [ "$(git -C "$new_repo" rev-parse HEAD)" = "$(git -C "$WORK" rev-parse HEAD)" ]

          # Step 6: gitmops deploys the stack again.
          eval "$(block 'rm "$new_state/state/<stack>.json"' | sed 's/<stack>/app/')"
          (unset STATE_DIR REPO_DIR STACK_ROOT && gm dry-run) | grep -q '^app: would deploy'
          rm -rf -- "${T:?}"
        done
      done
    done
  done
  T=$base
}

@test "temporary paths: a copy that fails stops the move, and a repeated one goes on" {
  old_host inside
  start_move "'$T/new/state'" '$new_state/repo' "'$T/new/stacks'"
  # The second copy breaks off halfway.
  cp() {
    if [[ ${*: -1} == */stacks.incomplete ]]; then
      mkdir -p "${*: -1}"
      echo half >"${*: -1}/file"
      return 1
    fi
    command cp "$@"
  }
  copy || true
  cat "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"
  [ "$(grep -c "ALL COPIED" "$T/copy")" -eq 0 ]
  [ ! -e "$new_stacks" ]
  # Steps 6 and 7 do nothing now.
  eval "$(block 'rm "$new_state/state/<stack>.json"' | sed 's/<stack>/app/')" || true
  [ -e "$new_state/state/app.json" ]
  [ -z "$(eval "$(block "printf '%s=%q")")" ]

  # Not on top of the incomplete copy.
  unset -f cp
  copy || true
  grep -qx "delete $new_stacks.incomplete first" "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"

  rm -r "$new_stacks.incomplete"
  copy
  cat "$T/copy"
  grep -qx "already copied: $new_state" "$T/copy"
  grep -qx "ALL COPIED, go on" "$T/copy"
  [ "$(cat "$new_stacks/app/data/file")" = precious ]
}

@test "temporary paths: files in a new directory are not touched, an empty one is used" {
  old_host inside
  mkdir -p "$T/new/state" "$T/new/stacks/app"
  echo other >"$T/new/stacks/app/file"
  start_move "'$T/new/state'" '$new_state/repo' "'$T/new/stacks'"
  copy || true
  cat "$T/copy"
  [ -e "$new_state/state/app.json" ]
  grep -qx "$new_stacks is not empty" "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"
  [ "$(find "$new_stacks" -type f)" = "$new_stacks/app/file" ]
}

@test "temporary paths: no copy into the old directory itself or of a missing one" {
  old_host inside
  start_move '$old_state' '$old_repo' '$old_stacks/new'
  copy || true
  grep -qx "$new_stacks is inside $old_stacks" "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"
  [ ! -e "$new_stacks" ]

  start_move '$old_state' '$old_repo' "'$T/new/stacks'"
  mv "$old_stacks" "$T/gone"
  copy || true
  grep -qx "$old_stacks does not exist" "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"
}

@test "temporary paths: a path behind a symlink that already points to the new one stays" {
  old_host inside
  ln -s "$T/old" "$T/link"
  write_conf "$T/link/state dir" "$T/link/state dir/repo" "$T/link/stacks"
  start_move "'$T/old/state dir'" '$new_state/repo' "'$T/new/stacks'"
  copy
  grep -qx "stays: $T/old/state dir" "$T/copy"
  grep -qx "ALL COPIED, go on" "$T/copy"
}
