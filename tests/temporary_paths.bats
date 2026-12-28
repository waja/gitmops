#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the shell commands of docs/temporary-paths.md as they are in the page.

# The page is run with eval: its variables are set there and expand there. bats runs
# every test in a subshell of its own.
# shellcheck disable=SC2016,SC2030,SC2031,SC2154,SC2329

load test_helper

load page_helper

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
  HOME="$T"
  systemctl() { :; }
  run_block 'old_state=$(realpath' "s|/etc/gitmops/gitmops.conf|$T/gitmops.conf|"
  run_block 'new_state=/var/lib/gitmops'
  eval "new_state=$1 new_repo=$2 new_stacks=$3"
  run_block 'show STATE_DIR' >"$T/show"
  run_block 'flock -n 9' >"$T/lock"
  grep -qx locked "$T/lock"
}

# Step 5 in this shell, so that a repeated call knows what is done. Output in $T/copy.
copy() {
  run_block 'copy_dir()' >"$T/copy" 2>&1
}

@test "temporary paths: the defaults of the page are the defaults of gitmops" {
  run_block 'new_state=/var/lib/gitmops'
  [ "$new_state" = /var/lib/gitmops ]
  [ "$new_repo" = /var/lib/gitmops/repo ]
  [ "$new_stacks" = /srv/docker ]
}

@test "temporary paths: gitmops.conf is read with the defaults of gitmops" {
  local text here="s|/etc/gitmops/gitmops.conf|$T/gitmops.conf|; s|/var/lib/gitmops|$T/lib|"
  systemctl() { :; }
  sudo() { "$@"; }
  HOME="$T"
  sed -i '/^\(STATE_DIR\|REPO_DIR\|STACK_ROOT\)=/d' "$T/gitmops.conf"
  printf '%s\n' 'REPO_DIR="$STATE_DIR/checkout"' "STACK_ROOT='$T/stacks'" >>"$T/gitmops.conf"
  for text in 'realpath -m "$STATE_DIR"' 'mkdir -p "$STATE_DIR"' 'old_state=$(realpath'; do
    unset STATE_DIR REPO_DIR STACK_ROOT
    run_block "$text" "$here" >"$T/out"
  done
  [ -d "$T/lib/checkout" ]
  [ "$old_state" = "$T/lib" ]
  [ "$old_repo" = "$T/lib/checkout" ]
  [ "$old_stacks" = "$T/stacks" ]
  unset STATE_DIR REPO_DIR STACK_ROOT
  run_block 'realpath -m "$STATE_DIR"' "$here" >"$T/out"
  [ "$(cat "$T/out")" = "$T/lib
$T/lib/checkout
$T/stacks" ]
}

@test "temporary paths: other files below /tmp are found without showing them" {
  local stacks="$T/root"
  sudo() { "$@"; }
  mkdir -p "$stacks"/{clean,env,password}/container.conf
  echo 'env_file: /srv/app.env' >"$stacks/clean/container.conf/docker-compose.yml"
  echo 'env_file: /var/tmp/app.env' >"$stacks/env/container.conf/docker-compose.yml"
  echo 'PASSWORD=x/tmp/y' >"$stacks/password/secrets.env"
  printf '%s\n' "STACK_ROOT='$stacks'" 'DOCKER_HOST=unix:///tmp/docker.sock' >"$T/conf"
  # grep reports the paths that do not exist here with its status.
  run_block 'grep -rlsF /tmp/' "s|/etc/gitmops/gitmops.conf|$T/conf|; s|/etc/systemd/|$T/systemd/|" >"$T/out" || true
  cat "$T/out"
  [ "$(cat "$T/out")" = "$stacks/env/container.conf/docker-compose.yml
$stacks/password/secrets.env
$T/conf" ]
}

@test "temporary paths: every combination of moved paths keeps the data and the state" {
  local where state repo stacks new_s new_r new_t before
  for where in inside outside; do
    for state in stays moves; do
      for repo in stays moves along; do
        for stacks in stays moves; do
          echo "clone $where: STATE_DIR $state, REPO_DIR $repo, STACK_ROOT $stacks"
          rm -rf -- "${T:?}"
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
          [ "$(grep -c WRONG "$T/show")" -eq 0 ]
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
          run_block "printf '%s=%q" >>"$T/gitmops.conf"
          run flock -n "$old_state/gitmops.lock" true
          [ "$status" -ne 0 ]
          run_block 'exec 9>&-'
          flock -n "$old_state/gitmops.lock" true
          (unset STATE_DIR REPO_DIR STACK_ROOT && gm dry-run) >"$T/plan"
          cat "$T/plan"
          grep -qx "app: unchanged" "$T/plan"
          [ "$(git -C "$new_repo" rev-parse HEAD)" = "$(git -C "$WORK" rev-parse HEAD)" ]

          # Step 6: gitmops deploys the stack again.
          run_block 'rm "$new_state/state/<stack>.json"' 's/<stack>/app/'
          (unset STATE_DIR REPO_DIR STACK_ROOT && gm dry-run) | grep -q '^app: would deploy'
        done
      done
    done
  done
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
  code=$(block 'rm "$new_state/state/<stack>.json"')
  eval "${code//<stack>/app}" || true
  [ -e "$new_state/state/app.json" ]
  code=$(block "printf '%s=%q")
  [ -z "$(eval "$code")" ]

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
  # With an alias for `mv -i`, a declined question would look like success.
  mv() { :; }
  copy || true
  cat "$T/copy"
  [ -e "$new_state/state/app.json" ]
  grep -qx "$new_stacks is not empty" "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"
  [ "$(find "$new_stacks" -type f)" = "$new_stacks/app/file" ]

  # A mount point cannot be replaced by the finished copy, so nothing is copied.
  rm -r "$new_stacks/app"
  mountpoint() { [ "${*: -1}" = "$new_stacks" ]; }
  copy || true
  grep -qx "$new_stacks is a mount point" "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"
  [ ! -e "$new_stacks.incomplete" ]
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

@test "temporary paths: stacks inside STATE_DIR come along with it or move elsewhere" {
  local new
  for new in '$new_state/stacks' "'$T/new/stacks'"; do
    rm -rf -- "${T:?}"
    setup
    old_host inside
    mv "$STACK_ROOT" "$STATE_DIR/stacks"
    write_conf "$STATE_DIR" "$REPO_DIR" "$STATE_DIR/stacks"
    start_move "'$T/new/state'" '$new_state/repo' "$new"
    copy
    cat "$T/copy"
    grep -qx "ALL COPIED, go on" "$T/copy"
    [ "$(cat "$new_stacks/app/data/file")" = precious ]
  done
}

@test "temporary paths: symlinks inside STATE_DIR are replaced with the files" {
  old_host outside
  mv "$STACK_ROOT" "$T/old/real"
  ln -s "$REPO_DIR" "$STATE_DIR/repo"
  ln -s ../real "$STATE_DIR/stacks"
  write_conf "$STATE_DIR" "$STATE_DIR/repo" "$STATE_DIR/stacks"
  start_move "'$T/new/state'" '$new_state/repo' '$new_state/stacks'
  copy
  cat "$T/copy"
  grep -qx "ALL COPIED, go on" "$T/copy"
  [ ! -L "$new_repo" ]
  [ -d "$new_repo/.git" ]
  [ ! -L "$new_stacks" ]
  [ "$(cat "$new_stacks/app/data/file")" = precious ]
  # The old ones stay.
  [ -L "$old_state/repo" ]
  [ -L "$old_state/stacks" ]
  [ -d "$old_repo/.git" ]
  [ "$(cat "$old_stacks/app/data/file")" = precious ]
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

@test "temporary paths: an old directory with a new one inside is not deleted" {
  old_host outside
  start_move "'$T/new/state'" '$new_state/repo' '$old_state/stacks'
  copy
  grep -qx "ALL COPIED, go on" "$T/copy"
  run_block 'can be deleted' >"$T/clean"
  cat "$T/clean"
  grep -qx "KEEP $old_state: $new_stacks is in use" "$T/clean"
  grep -qx "can be deleted: $old_repo" "$T/clean"
  grep -qx "can be deleted: $old_stacks" "$T/clean"
}

@test "temporary paths: an old directory that stays or that a stack names is not deleted" {
  old_host inside
  mkdir -p "$STACK_ROOT/app/container.conf"
  start_move '$old_state' '$old_repo' "'$T/new/stacks'"
  copy
  run_block 'can be deleted' >"$T/clean"
  grep -qx "KEEP $old_state: $new_repo is in use" "$T/clean"
  grep -qx "KEEP $old_repo: $new_repo is in use" "$T/clean"
  grep -qx "can be deleted: $old_stacks" "$T/clean"

  echo "# env_file: $old_stacks/app/more.env" >>"$new_stacks/app/container.conf/production.yml"
  run_block 'can be deleted' >"$T/clean"
  cat "$T/clean"
  grep -qx "KEEP $old_stacks: named in: $new_stacks/app/container.conf/production.yml" "$T/clean"

  rm "$new_stacks/app/container.conf/production.yml"
  echo "MORE_ENV=$old_stacks/app/more.env" >>"$new_stacks/app/secrets.env"
  run_block 'can be deleted' >"$T/clean"
  cat "$T/clean"
  grep -qx "KEEP $old_stacks: named in: $new_stacks/app/secrets.env" "$T/clean"

  rm "$new_stacks/app/secrets.env"
  ln -s "$old_stacks/app/secrets.env" "$new_stacks/app/secrets.env"
  run_block 'can be deleted' >"$T/clean"
  cat "$T/clean"
  grep -qx "KEEP $old_stacks: named in: $new_stacks/app/secrets.env" "$T/clean"
}

@test "temporary paths: nested new paths that cannot be copied are found before the stop" {
  old_host outside
  start_move "'$T/new/stacks/.state'" '$new_state/repo' "'$T/new/stacks'"
  cat "$T/show"
  grep -qx "WRONG: $new_state is inside $new_stacks" "$T/show"
  grep -qx "WRONG: $new_repo is inside $new_stacks" "$T/show"

  start_move "'$T/new/state'" '$old_repo/new' "'$T/new/state'"
  cat "$T/show"
  grep -qx "WRONG: $new_repo is inside $old_repo" "$T/show"
  grep -qx "WRONG: $new_state is inside $new_stacks" "$T/show"

  # A new path in an old directory that is copied after it.
  start_move '$old_repo' "'$T/new/clone'" "'$T/new/stacks'"
  cat "$T/show"
  grep -qx "WRONG: $new_state is inside $old_repo" "$T/show"
  start_move "'$T/new/state'" '$old_stacks/repo' "'$T/new/stacks'"
  cat "$T/show"
  grep -qx "WRONG: $new_repo is inside $old_stacks" "$T/show"

  # Below the new STATE_DIR is fine, and so is a STACK_ROOT that stays.
  start_move "'$T/new/state'" '$new_state/repo' '$new_state/stacks'
  [ "$(grep -c WRONG "$T/show")" -eq 0 ]
  start_move '$old_stacks/.state' '$new_state/repo' '$old_stacks'
  [ "$(grep -c WRONG "$T/show")" -eq 0 ]
}

@test "temporary paths: two paths never share a new directory" {
  old_host outside
  start_move "'$T/new/same'" '$old_repo' "'$T/new/same'"
  copy || true
  grep -qx "$new_stacks is already used" "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"
  # The same copy again is still fine.
  copy || true
  grep -qx "already copied: $new_state" "$T/copy"
  grep -qx "STOP, do not go on" "$T/copy"
}

@test "temporary paths: lost directories are created again and the rest is moved" {
  local gone
  systemctl() { :; }
  for gone in STATE_DIR REPO_DIR STACK_ROOT; do
    echo "gone: $gone"
    rm -rf -- "${T:?}"
    setup
    old_host outside
    rm -r "${!gone:?}"
    run_block 'mkdir -p "$STATE_DIR"' "s|/etc/gitmops/gitmops.conf|$T/gitmops.conf|"
    start_move "'$T/new/state'" '$new_state/repo' "'$T/new/stacks'"
    copy
    cat "$T/copy"
    grep -qx "ALL COPIED, go on" "$T/copy"
    [ "$gone" = STATE_DIR ] || [ -e "$new_state/state/app.json" ]
    [ "$(stat -c %a "$old_state/gitmops.lock")" = 600 ]
    [ "$gone" = STACK_ROOT ] || [ "$(cat "$new_stacks/app/data/file")" = precious ]
    [ "$gone" = STATE_DIR ] ||
      run_block 'rm "$new_state/state/<stack>.json"' 's/<stack>/app/'
    write_conf "$new_state" "$new_repo" "$new_stacks"
    run_block 'exec 9>&-'
    (unset STATE_DIR REPO_DIR STACK_ROOT && gm run)
    [ "$(git -C "$new_repo" rev-parse HEAD)" = "$(git -C "$WORK" rev-parse HEAD)" ]
    [ "$(jq -r .status "$new_state/state/app.json")" = ok ]
    [ -e "$new_stacks/app/container.conf/docker-compose.yml" ]
  done
}

# The Docker check of step 1. $1: what the service has in its environment, as NAME=VALUE.
docker_check() {
  local service=("$@")
  mkdir -p "$T/run/systemd/system" "$T/bin"
  # A docker whose daemon depends on everything that can select one.
  cat >"$T/bin/docker" <<'EOF'
#!/bin/bash
[[ "$*" == "info --format {{.ID}}" ]] || exit 99
[[ ${DOCKER_HOST:-} != *gone* ]] || { echo "cannot connect" >&2; exit 1; }
echo "id:$HOME:${DOCKER_HOST-unset}:${DOCKER_CONTEXT-unset}:${DOCKER_TLS_VERIFY-unset}"
EOF
  chmod +x "$T/bin/docker"
  systemctl() {
    local unit="$T/run/systemd/system/gitmops-check.service"
    case $* in
      "cat gitmops.service") echo '[Service]' ;;
      "start gitmops-check.service")
        # shellcheck disable=SC2046
        env -i PATH="$PATH" HOME="${service_home:-$HOME}" "${service[@]}" \
          $(sed -n 's/^ExecStart=//p' "$unit" | tail -n 1) \
          >"$(sed -n 's/^StandardOutput=file://p' "$unit")" 2>"$T/journal"
        ;;
    esac
  }
  PATH=$T/bin:$PATH
  run_block 'service_docker=' "s|/etc/gitmops/gitmops.conf|$T/docker.conf|; s|/run/|$T/run/|g" >"$T/check"
  cat "$T/check"
  # Nothing is left behind.
  [ -z "$(find "$T/run" -type f)" ]
}

@test "temporary paths: the shell gets the docker settings of the service" {
  # Neither the shell nor an empty value may win.
  echo 'DOCKER_HOST="tcp://conf host"' >"$T/docker.conf"
  export DOCKER_HOST=tcp://shell DOCKER_CONTEXT=shell DOCKER_TLS_VERIFY=1
  docker_check DOCKER_HOST=tcp://dropin DOCKER_TLS_VERIFY=
  grep -q '^SAME DOCKER, go on: id:' "$T/check"
  [ "$(env | grep '^DOCKER_\(HOST\|CONTEXT\|TLS\)' | sort)" = "DOCKER_HOST=tcp://conf host
DOCKER_TLS_VERIFY=" ]
  # Only the drop-in sets one.
  unset first_docker
  : >"$T/docker.conf"
  docker_check DOCKER_CONTEXT=dropin
  grep -q '^SAME DOCKER' "$T/check"
  [ "$(env | grep '^DOCKER_\(HOST\|CONTEXT\|TLS\)')" = DOCKER_CONTEXT=dropin ]
}

@test "temporary paths: gitmops in the shell must reach the docker of the service, too" {
  # The drop-in sets a variable that only gitmops.conf uses.
  echo 'DOCKER_HOST=${SITE_DOCKER:-tcp://fallback}' >"$T/docker.conf"
  docker_check SITE_DOCKER=tcp://site
  grep -q '^STOP: service id:.*tcp://site.*, shell id:.*tcp://site' "$T/check"
  grep -q '^gitmops in this shell id:.*tcp://fallback' "$T/check"
  export SITE_DOCKER=tcp://site
  docker_check SITE_DOCKER=tcp://site
  grep -q '^SAME DOCKER' "$T/check"
  # The defaults of gitmops count, not what the shell has.
  STATE_DIR=/shell
  echo 'DOCKER_HOST=unix://$STATE_DIR/docker.sock' >"$T/docker.conf"
  unset first_docker
  docker_check
  grep -q '^SAME DOCKER.*:unix:///var/lib/gitmops/docker.sock:' "$T/check"
}

@test "temporary paths: the docker of the service must not change during the move" {
  : >"$T/docker.conf"
  docker_check DOCKER_HOST=tcp://one
  docker_check DOCKER_HOST=tcp://one
  grep -q '^SAME DOCKER' "$T/check"
  docker_check DOCKER_HOST=tcp://two
  grep -q '^STOP: the service used id:.*tcp://one.* before, now id:.*tcp://two' "$T/check"
  docker_check DOCKER_HOST=tcp://one
  grep -q '^SAME DOCKER' "$T/check"
}

@test "temporary paths: a symlink on the way to a new directory stops the copy" {
  old_host outside
  mkdir "$T/old/shared"
  ln -s "$T/old/shared" "$STATE_DIR/shared"
  start_move "$T/new" '$old_repo' '$new_state/shared/stacks'
  copy
  cat "$T/copy"
  grep -qx 'STOP, do not go on' "$T/copy"
  grep -q "^$T/new/shared/stacks is really $T/old/shared/stacks, choose another path$" "$T/copy"
  [ -z "$(ls -A "$T/old/shared")" ]
  # Another path, and the copy goes on.
  new_stacks=$T/stacks
  copy
  grep -qx 'ALL COPIED, go on' "$T/copy"
  [ "$(cat "$T/stacks/app/data/file")" = precious ]
}

@test "temporary paths: another docker than that of the service stops the move" {
  local service_home
  : >"$T/docker.conf"
  service_home=/elsewhere
  docker_check
  grep -q '^STOP: service id:/elsewhere:.*, shell id:' "$T/check"
  service_home=
  docker_check DOCKER_HOST=unix:///gone
  grep -qx 'STOP: service reaches no Docker, shell reaches none,' "$T/check"
  # The service does not even start.
  systemctl() { [ "$1" != start ]; }
  run_block 'service_docker=' "s|/etc/gitmops/gitmops.conf|$T/docker.conf|; s|/run/|$T/run/|g" >"$T/check"
  grep -q '^STOP: service reaches no Docker' "$T/check"
}

@test "temporary paths: no gitmops command that changes something before the docker check" {
  local check first
  check=$(grep -n 'Only go on if it prints `SAME DOCKER`' "$PAGE" | cut -d: -f1)
  first=$(sed -n '/^## Move the data/,$p' "$PAGE" | grep -nE 'gitmops (run|pin|adopt)|docker compose' | head -n 1 | cut -d: -f1)
  first=$((first + $(grep -n '^## Move the data' "$PAGE" | cut -d: -f1) - 1))
  [ "$check" -lt "$first" ]
}
