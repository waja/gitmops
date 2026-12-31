#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# "gitmops pin": no stack takes over a compose project while STATE_DIR is recovered.

load test_helper

# A host that lost its state: app is in the repo and runs.
lost_state() {
  add_stack app
  commit_push init
  host_has app
  projects "app $STACK_ROOT/app"
}

# projects LINE...: the compose containers on the host, as "project directory".
projects() {
  : >"$DOCKER_MOCK_DIR/-.ps.out"
  [ $# -eq 0 ] || printf '%s\n' "$@" >"$DOCKER_MOCK_DIR/-.ps.out"
}

# containers LINE...: "project[/service] state health exit-code restart-policy [directory]".
containers() {
  printf '%s\n' "$@" >"$DOCKER_MOCK_DIR/-.containers"
}

# A recovery up to the last step: app is deployed, old was reserved and is not back. A
# stack in the directory of old is in the repo, only the pin keeps it from being deployed.
only_old_is_missing() {
  lost_state
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old"
  gm pin old
  cp "$STATE_DIR/pin.json" "$T/pin.json"
  projects
  add_stack old
  commit_push takeover
}

# held TEXT: "run" says why old is not back, the pin is the same, and nothing of the new
# commit is fetched or deployed.
held() {
  run gm run </dev/null
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"still pinned: compose project old is not back, $1"* ]]
  cmp "$STATE_DIR/pin.json" "$T/pin.json"
  [ "$(head_of "$STATE_DIR/repo")" = "$(jq -r .commit "$T/pin.json")" ]
  [ "$(field app status)" = ok ]
  [ -z "$(field _repo last_ok)" ]
  [ "$(grep -c '^old ' "$DOCKER_LOG")" -eq 0 ]
  [ ! -e "$STACK_ROOT/old" ]
}

# No stack was validated, stopped or started. "stdin" is only a check of compose itself.
nothing_deployed() {
  [ "$(grep -v '^stdin ' "$DOCKER_LOG" | grep -cE ' (config|pull|down|up)( |$)')" -eq 0 ]
}

head_of() {
  git -C "$1" rev-parse HEAD
}

field() {
  jq -r --arg k "$2" '.[$k] // empty' "$STATE_DIR/state/$1.json"
}

@test "pin: a recovery with an unchanged repo deploys every stack and removes the pin" {
  lost_state
  add_stack db
  commit_push db
  run gm pin
  echo "$output"
  [ "$status" -eq 0 ]
  [[ $output == *"stack app: compose project app"* ]]
  nothing_deployed
  [ "$(jq -r .commit "$STATE_DIR/pin.json")" = "$(head_of "$WORK")" ]
  run gm status
  [[ $output == *"pinned: "* ]]

  # The operator stops the stacks for the move.
  projects
  gm run
  [ "$(field app status)" = ok ]
  [ "$(field db status)" = ok ]
  [ -n "$(field _repo last_ok)" ]
  [ ! -e "$STATE_DIR/pin.json" ]
  # From now on new commits are deployed as always.
  add_stack web
  commit_push web
  gm run
  [ "$(field web status)" = ok ]
}

@test "pin: a running project without a stack is refused unless it is named" {
  lost_state
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old" "deep $STACK_ROOT/tools/deep" \
    "other /opt/other" "lost "
  run gm pin
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"compose project old ($STACK_ROOT/old) belongs to no stack in the repo"* ]]
  [[ $output == *"compose project deep ($STACK_ROOT/tools/deep) belongs to no stack"* ]]
  [[ $output == *"compose project lost (no recorded directory) belongs to no stack"* ]]
  # A project somewhere else with another name is none of our business.
  [[ $output != *"project other"* ]]
  [ ! -e "$STATE_DIR/pin.json" ]

  run gm pin old deep
  [ "$status" -eq 1 ]
  run gm pin old deep lost typo
  [ "$status" -eq 1 ]
  [[ $output == *"there is no compose project 'typo' on this host"* ]]
  [ ! -e "$STATE_DIR/pin.json" ]
  gm pin old deep lost
  [ "$(jq -c '.reserved | map_values(.dirs)' "$STATE_DIR/pin.json")" = '{"old":["./old"],"deep":["./tools/deep"],"lost":[""]}' ]
  nothing_deployed
}

@test "pin: a stack with the project name of something else is refused" {
  lost_state
  # Compose drops the dots, so my.app and myapp are the same project.
  add_stack my.app
  commit_push my.app
  projects "app $STACK_ROOT/app" "myapp $STACK_ROOT/myapp"
  run gm pin
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"stack my.app: compose project myapp on this host belongs to $STACK_ROOT/myapp"* ]]
  # Naming it does not help.
  run gm pin myapp
  [ "$status" -eq 1 ]
  projects "app $STACK_ROOT/app" "myapp /opt/myapp"
  run gm pin
  [ "$status" -eq 1 ]
  [[ $output == *"belongs to /opt/myapp"* ]]
  [ ! -e "$STATE_DIR/pin.json" ]
  nothing_deployed
}

@test "pin: a stack added after the check cannot take over a stopped project" {
  lost_state
  projects "app $STACK_ROOT/app" "myapp $STACK_ROOT/myapp"
  gm pin myapp
  pinned=$(head_of "$WORK")
  # The race: everything is stopped, and a stack with the same project name is added.
  projects
  add_stack my.app
  add_stack myapp
  commit_push race
  run gm run
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"still pinned: compose project myapp is not back, it has no containers"* ]]
  [ "$(head_of "$STATE_DIR/repo")" = "$pinned" ]
  [ "$(field app status)" = ok ]
  [ "$(grep -cE '^(my.app|myapp) ' "$DOCKER_LOG")" -eq 0 ]
  [ ! -e "$STACK_ROOT/my.app" ]
  [ ! -e "$STACK_ROOT/myapp" ]
  [ ! -e "$STATE_DIR/state/myapp.json" ]
  # Monitoring notices a pin that is left behind.
  [ -z "$(field _repo last_ok)" ]

  # A new pin finds the collision, also while the project is stopped.
  run gm pin
  [ "$status" -eq 1 ]
  [[ $output == *"stack my.app: compose project myapp belongs to something else that has no stack"* ]]
  # The old pin still works, and only with the old commit.
  [ "$(jq -r .commit "$STATE_DIR/pin.json")" = "$pinned" ]
  [ "$(head_of "$STATE_DIR/repo")" = "$pinned" ]
  projects "app $STACK_ROOT/app" "myapp $STACK_ROOT/myapp"
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
  [ "$(grep -cE '^(my.app|myapp) ' "$DOCKER_LOG")" -eq 0 ]
}

@test "pin: a new pin keeps the reserved projects, also if they run again" {
  lost_state
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old"
  gm pin old
  docker_script app up 1 0
  run gm run
  [ "$status" -eq 1 ]
  # old was started again by hand. A plain pin with a fix for app accepts it.
  add_stack app v2
  commit_push fix
  gm pin
  [ "$(jq -c '.reserved | map_values(.dirs)' "$STATE_DIR/pin.json")" = '{"old":["./old"]}' ]
  gm pin old
  [ "$(jq -c '.reserved | map_values(.dirs)' "$STATE_DIR/pin.json")" = '{"old":["./old"]}' ]
  # A stack with its name and directory must not take it over.
  pinned=$(head_of "$WORK")
  add_stack old
  commit_push takeover
  for args in "pin" "pin old"; do
    # shellcheck disable=SC2086
    run gm $args
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"stack old: compose project old belongs to something else that has no stack"* ]]
  done
  gm run
  [ "$(field app commit)" = "$pinned" ]
  [ "$(grep -c '^old ' "$DOCKER_LOG")" -eq 0 ]
  [ ! -e "$STACK_ROOT/old/container.conf" ]
}

@test "pin: a new pin that was cut short or cannot fetch leaves a usable one" {
  lost_state
  gm pin
  old=$(head_of "$WORK")
  add_stack db
  commit_push db
  # Killed after the pin was written, before the clone moved.
  gm pin
  git -C "$STATE_DIR/repo" reset -q --hard "$old"
  mv "$ORIGIN" "$ORIGIN.away"
  run gm pin
  [ "$status" -eq 1 ]
  [[ $output == *"the pin stays as it was"* ]]
  gm run
  [ "$(field db commit)" = "$(head_of "$WORK")" ]
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: it only counts for the docker daemon it was made on" {
  local cmd
  lost_state
  gm pin
  echo daemon-2 >"$DOCKER_MOCK_DIR/-.info.out"
  for cmd in run adopt pin; do
    run gm "$cmd"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"not the docker daemon that was pinned"* ]]
  done
  docker_script - info 1
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"cannot reach the docker daemon"* ]]
  nothing_deployed
  [ ! -e "$STATE_DIR/state/app.json" ]
}

@test "pin: the checks use the docker settings of gitmops.conf like compose" {
  lost_state
  echo "DOCKER_HOST=unix:///conf.sock" >>"$T/gitmops.conf"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\necho "$2 ${DOCKER_HOST-unset}" >>"%s"\n' "$T/seen" >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
  (
    unset DOCKER_HOST
    gm pin
    gm run
  )
  cat "$T/seen"
  grep -q '^info ' "$T/seen"
  grep -q '^ps ' "$T/seen"
  grep -q '^up ' "$T/seen"
  [ "$(grep -vc ' unix:///conf.sock$' "$T/seen")" -eq 0 ]
}

@test "pin: once a project without a stack runs again, docker protects its name" {
  lost_state
  projects "app $STACK_ROOT/app" "myapp $STACK_ROOT/myapp"
  gm pin myapp
  projects
  run gm run
  [ "$status" -eq 1 ]
  projects "app $STACK_ROOT/app" "myapp $STACK_ROOT/myapp"
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
  add_stack my.app
  commit_push late
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"compose project myapp on this host belongs to $STACK_ROOT/myapp"* ]]
  [ "$(grep -cE '^my.app .* (down|up)( |$)' "$DOCKER_LOG")" -eq 0 ]
}

@test "pin: a reserved project that only has containers keeps the pin" {
  local line why n=0
  only_old_is_missing
  held "it has no containers"
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old"
  while IFS='|' read -r line why; do
    echo "== $line"
    containers "old $line"
    held "$why"
    n=$((n + 1))
  done <<'CASES'
exited none 0 unless-stopped|container c1 is stopped (exit code 0)
exited none 137 always|container c1 is stopped (exit code 137)
exited none 1 no|container c1 is stopped (exit code 1)
exited none 0 no|none of its containers is running
created none 0 no|container c1 is created
paused none 0 always|container c1 is paused
restarting none 1 always|container c1 is restarting
dead none 0 no|container c1 is dead
running starting 0 always|container c1 is running, but starting
running unhealthy 0 always|container c1 is running, but unhealthy
CASES
  [ "$n" -eq 10 ]
  # One that runs does not make up for another, and another project does not count.
  containers "old running none 0 always" "old/db exited none 0 always"
  held "container c2 is stopped (exit code 0)"
  containers "app running none 0 always" "older running none 0 always"
  held "it has no containers"
}

@test "pin: a reserved project that runs again lifts the pin, a finished job does not matter" {
  only_old_is_missing
  held "it has no containers"
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old"
  containers "old/job exited none 0 no" "old running healthy 0 always" \
    "old/db running none 0 always"
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
  [ -n "$(field _repo last_ok)" ]
  # This run did not deploy anything new yet.
  [ "$(head_of "$STATE_DIR/repo")" = "$(jq -r .commit "$T/pin.json")" ]
}

@test "pin: another project with the reserved name does not lift the pin" {
  local dir
  only_old_is_missing
  for dir in /opt/old "$STACK_ROOT/new" "$STACK_ROOT/old2" "$STACK_ROOT/old/sub"; do
    projects "app $STACK_ROOT/app" "old $dir"
    held "container c2 belongs to "
  done
  projects "app $STACK_ROOT/app" "old "
  held "container c2 belongs to no recorded directory, not to ./old"
  # One of two is enough to keep it.
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old"
  containers "old running none 0 always" "old running none 0 always /opt/old"
  held "container c2 belongs to /opt/old, not to ./old"
  # The operator says that it is right there. The stack with its name has to go first.
  git -C "$WORK" rm -rq hosts/host01/old
  commit_push without
  rm "$DOCKER_MOCK_DIR/-.containers"
  projects "app $STACK_ROOT/app" "old /opt/old"
  gm pin
  [ "$(jq -c '.reserved | map_values(.dirs)' "$STATE_DIR/pin.json")" = '{"old":["./old"]}' ]
  run gm run
  [ "$status" -eq 1 ]
  gm pin old
  [ "$(jq -c '.reserved | map_values(.dirs)' "$STATE_DIR/pin.json")" = '{"old":["/opt/old"]}' ]
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: a new stack cannot get the directory of a reserved project" {
  local dir
  lost_state
  for dir in new new/container.conf new/container.conf/sub; do
    projects "app $STACK_ROOT/app" "old $STACK_ROOT/$dir"
    rm -f "$STATE_DIR/pin.json"
    gm pin old
    cp "$STATE_DIR/pin.json" "$T/pin.json"
    # Taken down for the recovery, so docker does not know it any more.
    projects "app $STACK_ROOT/app"
    mkdir -p "$STACK_ROOT/new/container.conf"
    echo precious >"$STACK_ROOT/new/container.conf/docker-compose.yml"
    add_stack new
    commit_push new
    run gm pin
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"stack new: $STACK_ROOT/$dir belongs to compose project old, which has no stack"* ]]
    cmp "$STATE_DIR/pin.json" "$T/pin.json"
    run gm run
    [ "$status" -eq 1 ]
    [ "$(cat "$STACK_ROOT/new/container.conf/docker-compose.yml")" = precious ]
    [ "$(grep -c '^new ' "$DOCKER_LOG")" -eq 0 ]
    git -C "$WORK" rm -rq hosts/host01/new
    commit_push without
  done
}

@test "pin: a clone that is lost comes back on the pinned commit" {
  only_old_is_missing
  rm -rf "$STATE_DIR/repo"
  held "it has no containers"
  # A new pin that is refused leaves it there, too.
  rm -rf "$STATE_DIR/repo"
  run gm pin
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"stack old: compose project old belongs to something else"* ]]
  held "it has no containers"
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old"
  rm -rf "$STATE_DIR/repo"
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: getting a lost clone back can be cut short" {
  local pinned
  only_old_is_missing
  pinned=$(jq -r .commit "$STATE_DIR/pin.json")
  add_stack late
  commit_push later
  rm -rf "$STATE_DIR/repo"
  # Like a kill between the clone and the way back to the pinned commit.
  mkdir "$T/bin"
  cat >"$T/bin/git" <<EOF
#!/bin/bash
if [[ " \$* " == *" reset --hard "* ]]; then
  kill -9 "\$PPID"
  exit 1
fi
exec $(command -v git) "\$@"
EOF
  chmod +x "$T/bin/git"
  PATH=$T/bin:$PATH run gm run
  [ "$status" -ne 0 ]
  [ "$(git -C "$STATE_DIR/repo" rev-parse HEAD)" != "$pinned" ]
  held "it has no containers"
  [ "$(git -C "$STATE_DIR/repo" rev-parse HEAD)" = "$pinned" ]
  # Only its own clone is moved back, not one that somebody moved later.
  git -C "$STATE_DIR/repo" pull -q
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"is not on the pinned commit"* ]]
}

@test "pin: a reserved project directly in STACK_ROOT moves with it" {
  lost_state
  projects "app $STACK_ROOT/app" "old $STACK_ROOT"
  gm pin old
  [ "$(jq -c '.reserved | map_values(.dirs)' "$STATE_DIR/pin.json")" = '{"old":["./"]}' ]
  mv "$STACK_ROOT" "$T/moved"
  sed -i "s|^STACK_ROOT=.*|STACK_ROOT='$T/moved'|" "$T/gitmops.conf"
  projects "app $T/moved/app" "old $T/moved"
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: a reserved project moves with STACK_ROOT" {
  only_old_is_missing
  mv "$STACK_ROOT" "$T/moved"
  sed -i "s|^STACK_ROOT=.*|STACK_ROOT='$T/moved'|" "$T/gitmops.conf"
  projects "app $T/moved/app" "old $T/moved/old"
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: a reserved directory stays protected when STACK_ROOT moves to it" {
  lost_state
  mkdir -p "$T/moved/old/container.conf"
  echo precious >"$T/moved/old/container.conf/docker-compose.yml"
  projects "app $STACK_ROOT/app" "x.old $T/moved/old"
  gm pin x.old
  [ "$(jq -c '.reserved | map_values(.dirs)' "$STATE_DIR/pin.json")" = "{\"x.old\":[\"$(realpath "$T/moved/old")\"]}" ]
  sed -i "s|^STACK_ROOT=.*|STACK_ROOT='$T/moved'|" "$T/gitmops.conf"
  projects "app $T/moved/app"
  add_stack old
  commit_push old
  run gm pin
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"stack old: "*"/moved/old belongs to compose project x.old, which has no stack"* ]]
  run gm run
  [ "$status" -eq 1 ]
  [ -e "$STATE_DIR/pin.json" ]
  [ "$(cat "$T/moved/old/container.conf/docker-compose.yml")" = precious ]
  # The project itself did not move, so it is back when it runs there again.
  projects "app $T/moved/app" "x.old $T/moved/old"
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: every service that ran before the recovery has to run again" {
  lost_state
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old"
  containers "old running none 0 no" "old/db running none 0 no" "old/job exited none 0 no"
  gm pin old
  [ "$(jq -c .reserved.old.running "$STATE_DIR/pin.json")" = '["db","web"]' ]
  cp "$STATE_DIR/pin.json" "$T/pin.json"
  # It ended cleanly, but it is no job.
  containers "old running none 0 no" "old/db exited none 0 no" "old/job exited none 0 no"
  held "service db ran before and does not run now, or with fewer containers"
  containers "old running none 0 no"
  held "service db ran before and does not run now, or with fewer containers"
  # One of two containers is not enough either.
  containers "old running none 0 no" "old/db running none 0 no" "old/db running none 0 no"
  gm pin old
  [ "$(jq -c .reserved.old.running "$STATE_DIR/pin.json")" = '["db","db","web"]' ]
  cp "$STATE_DIR/pin.json" "$T/pin.json"
  containers "old running none 0 no" "old/db running none 0 no" "old/db exited none 0 no"
  held "service db ran before and does not run now, or with fewer containers"
  # A plain new pin does not forget it, naming the project does.
  gm pin
  [ "$(jq -c .reserved "$STATE_DIR/pin.json")" = "$(jq -c .reserved "$T/pin.json")" ]
  run gm run
  [ "$status" -eq 1 ]
  gm pin old
  [ "$(jq -c .reserved.old.running "$STATE_DIR/pin.json")" = '["db","web"]' ]
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: a failed recovery can be repeated and does not lift the pin" {
  only_old_is_missing
  projects "app $STACK_ROOT/app" "old $STACK_ROOT/old"
  # The attempt to start it fails, is repeated, and is cut short by docker.
  for _ in 1 2 3; do
    containers "old restarting none 1 always"
    held "container c1 is restarting"
  done
  containers "old running none 0 always"
  docker_script - inspect 1
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"still pinned: cannot inspect the containers of compose project old"* ]]
  cmp "$STATE_DIR/pin.json" "$T/pin.json"
  [ -z "$(field _repo last_ok)" ]
  # adopt does not get around it either.
  docker_script - inspect 0
  containers "old exited none 0 always"
  run gm adopt
  [ "$status" -eq 1 ]
  [[ $output == *"still pinned: compose project old is not back"* ]]
  cmp "$STATE_DIR/pin.json" "$T/pin.json"
  # app was deployed once, by the first run.
  [ "$(grep -cE '^app .* up( |$)' "$DOCKER_LOG")" -eq 1 ]
  containers "old running none 0 always"
  gm run
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: the clone moves forward to the pinned commit, but not past it" {
  lost_state
  gm pin
  old=$(head_of "$WORK")
  add_stack db
  commit_push db
  gm pin
  pinned=$(head_of "$WORK")
  cp "$STATE_DIR/pin.json" "$T/pin.json"
  add_stack late
  commit_push late
  # "pin" was killed before it moved the clone, but the newest commit is known.
  git -C "$STATE_DIR/repo" fetch -q
  git -C "$STATE_DIR/repo" reset -q --hard "$old"
  docker_script db up 1 0
  run gm run
  [ "$status" -eq 1 ]
  [ "$(head_of "$STATE_DIR/repo")" = "$pinned" ]
  cmp "$STATE_DIR/pin.json" "$T/pin.json"
  [ "$(field app commit)" = "$pinned" ]
  [ ! -e "$STACK_ROOT/late" ]
}

@test "pin: a commit between the check and the deployment is not deployed" {
  lost_state
  gm pin
  pinned=$(head_of "$WORK")
  add_stack app v2
  add_stack late
  commit_push later
  gm run
  [ "$(field app commit)" = "$pinned" ]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v1 ]
  [ ! -e "$STACK_ROOT/late" ]
  # The pin is gone, so the next run catches up.
  gm run
  [ "$(field late status)" = ok ]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = v2 ]
}

@test "pin: a clone that was moved by hand is not deployed" {
  lost_state
  gm pin
  add_stack late
  commit_push later
  git -C "$STATE_DIR/repo" pull -q
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"is not on the pinned commit"* ]]
  run gm adopt
  [ "$status" -eq 1 ]
  nothing_deployed
  [ ! -e "$STATE_DIR/state/app.json" ]
}

@test "pin: a project started after the check stops the run before anything is touched" {
  local line cmd
  lost_state
  gm pin
  for line in "app /opt/app" "new $STACK_ROOT/new" "wrong $STACK_ROOT/app"; do
    for cmd in run adopt; do
      echo "$cmd: $line"
      projects "$line"
      run gm "$cmd"
      echo "$output"
      [ "$status" -eq 1 ]
      [[ $output == *"nothing deployed or stopped"* ]]
      nothing_deployed
      [ ! -e "$STACK_ROOT/app/container.conf" ]
      [ ! -e "$STATE_DIR/state/app.json" ]
      [ -e "$STATE_DIR/pin.json" ]
    done
  done
}

@test "pin: a project that appears during the run stops it right before the deployment" {
  lost_state
  gm pin
  # After the first list of the run.
  cat >"$DOCKER_MOCK_DIR/hook" <<HOOK
#!/usr/bin/env bash
if [[ \$2 == version ]]; then echo "app /opt/app" >"$DOCKER_MOCK_DIR/-.ps.out"; fi
HOOK
  chmod +x "$DOCKER_MOCK_DIR/hook"
  run gm run
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"compose project app on this host belongs to /opt/app"* ]]
  nothing_deployed
}

@test "pin: a stack that does not start keeps the pin until a new commit fixes it" {
  lost_state
  gm pin
  docker_script app up 1 0
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"still pinned"* ]]
  # The tree is not tried again, but it is not deployed either.
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"still pinned: stack app is not deployed"* ]]

  # A replacement with the same project name is no fix.
  git -C "$WORK" mv hosts/host01/app hosts/host01/a.pp
  commit_push rename
  run gm pin
  [ "$status" -eq 1 ]
  [[ $output == *"stack app was pinned and is not in the repo any more"* ]]
  git -C "$WORK" revert --no-edit HEAD >/dev/null
  add_stack app v2
  commit_push fix
  gm pin
  gm run
  [ "$(field app status)" = ok ]
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "pin: adopt takes over the pinned commit without a restart" {
  lost_state
  gm pin
  pinned=$(head_of "$WORK")
  add_stack app v2
  commit_push later
  gm adopt
  [ "$(field app commit)" = "$pinned" ]
  [ ! -e "$STATE_DIR/pin.json" ]
  nothing_deployed
}

@test "pin: nothing is pinned or deployed if docker or the pin cannot be read" {
  lost_state
  docker_script - ps 1
  run gm pin
  [ "$status" -ne 0 ]
  [[ $output == *"cannot list the containers on this host"* ]]
  [ ! -e "$STATE_DIR/pin.json" ]
  docker_script - ps 0
  gm pin
  docker_script - ps 1
  run gm run
  [ "$status" -ne 0 ]
  [[ $output == *"cannot list the containers on this host"* ]]
  docker_script - ps 0
  echo broken >"$STATE_DIR/pin.json"
  run gm run
  [ "$status" -ne 0 ]
  nothing_deployed
}
