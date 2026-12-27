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
  [ "$(jq -c .reserved "$STATE_DIR/pin.json")" = '["old","deep","lost"]' ]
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
  [[ $output == *"still pinned: compose project myapp has no containers"* ]]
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
  [ "$(jq -r .commit "$STATE_DIR/pin.json")" = "$pinned" ]
  # The clone has moved on, so the old pin does not deploy the new commit either.
  : >"$DOCKER_LOG"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"is not on the pinned commit"* ]]
  nothing_deployed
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
