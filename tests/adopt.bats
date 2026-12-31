#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# Stacks that already run on the host with volumes without a name: "down" and "up"
# would give them new and empty ones.

load test_helper

field() { jq -r --arg k "$2" '.[$k] // "none"' "$STATE_DIR/state/$1.json"; }

V1=$(printf '1%.0s' {1..64})
V2=$(printf '2%.0s' {1..64})

# container JSON...: one container of app, with these mounts
container() {
  local IFS=,
  echo "abc app $STACK_ROOT/app" >"$DOCKER_MOCK_DIR/-.ps-id.out"
  echo "{\"service\": \"db\", \"oneoff\": \"${ONEOFF:-False}\", \"mounts\": [$*]}" >"$DOCKER_MOCK_DIR/-.inspect.out"
}

# unnamed NAME TARGET: a mount of a volume that docker has named, its data is in $T/NAME
unnamed() {
  echo "{\"Type\": \"volume\", \"Name\": \"$1\", \"Source\": \"$T/$1\", \"Destination\": \"$2\", \"Driver\": \"local\"}"
}

# running: app is in the repo and on the host. The volume V1 holds a file, V2 is empty.
running() {
  add_stack app v1
  commit_push init
  mkdir -p "$STACK_ROOT/app" "$T/$V1" "$T/$V2"
  touch "$T/$V1/file"
}

# not_adopted: adopt skips app, and says why
not_adopted() {
  run gm adopt
  echo "$output"
  [[ $output == *"skipped app: its containers have volumes without a name"* ]]
  [[ $output != *"adopted app"* ]]
  [ ! -e "$STATE_DIR/state/app.json" ]
}

# confirm: run the command from the last message
confirm() {
  local cmd
  cmd=$(sed -n 's/.*confirm with: \(echo [0-9a-f]* > .*\)$/\1/p' <<<"$output")
  [ -n "$cmd" ]
  bash -c "$cmd"
}

@test "adopt does not take over a stack with data in a volume without a name" {
  running
  container "$(unnamed "$V1" /var/lib/db)" "$(unnamed "$V2" /empty)"
  not_adopted
  [[ $output == *"volume 111111111111 of service db (on /var/lib/db);"* ]]
  grep -q 'stack=app not adopted' "$LOGGER_LOG"
  # "run" does not deploy it as a new one either
  : >"$DOCKER_LOG"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"app: invalid: nothing restarted: its containers have volumes without a name"* ]]
  run grep -E '^app .* (down|up) ' "$DOCKER_LOG"
  [ "$status" -eq 1 ]
}

@test "adopt takes a stack over once its volumes have a name" {
  running
  container "$(unnamed "$V1" /db)"
  not_adopted
  container '{"Type": "volume", "Name": "app_db", "Source": "/x", "Destination": "/db"}' \
    '{"Type": "bind", "Source": "/y", "Destination": "/y"}'
  run gm adopt
  [[ $output == *"adopted app"* ]]
  [[ $output != *warning* ]]
}

@test "a volume that nobody needs can be confirmed, for exactly this volume" {
  running
  container "$(unnamed "$V1" /cache)"
  not_adopted
  [ "$(stat -c %a "$STATE_DIR/unnamed")" = 700 ]
  echo yes >"$STATE_DIR/unnamed/app"
  not_adopted
  confirm
  # another one in the meantime
  container "$(unnamed "$V1" /cache)" "$(unnamed "$V2" /db)"
  touch "$T/$V2/file"
  not_adopted
  confirm
  run gm adopt
  [[ $output == *"adopted app"* ]]
  [ ! -e "$STATE_DIR/unnamed/app" ]
  # it is a stack like any other now
  add_stack app v2
  commit_push v2
  gm run
  [ "$(field app status)" = ok ]
}

@test "the confirmation of an unneeded volume also counts for run" {
  running
  container "$(unnamed "$V1" /cache)"
  not_adopted
  confirm
  gm run
  [ "$(field app status)" = ok ]
  [ ! -e "$STATE_DIR/unnamed/app" ]
}

@test "an empty volume without a name does not stop adopt, but is mentioned" {
  running
  mkdir "$T/$V2/dir"
  container "$(unnamed "$V2" /cache)"
  run gm adopt
  [[ $output == *"warning: stack app: volume 222222222222 of service db (on /cache) has no name and is empty"* ]]
  [[ $output == *"adopted app"* ]]
  [ "$(field app status)" = ok ]
}

@test "a volume that cannot be looked into counts as one with data" {
  running
  container "$(unnamed "$(printf '3%.0s' {1..64})" /db)"
  not_adopted
}

@test "volumes of one-off containers do not count" {
  running
  ONEOFF=True container "$(unnamed "$V1" /cache)"
  run gm adopt
  [[ $output == *"adopted app"* ]]
}

@test "containers under another project name and in container.conf count" {
  running
  container "$(unnamed "$V1" /db)"
  echo "abc old $STACK_ROOT/app/container.conf" >"$DOCKER_MOCK_DIR/-.ps-id.out"
  not_adopted
  echo "abc blog $STACK_ROOT/blog" >"$DOCKER_MOCK_DIR/-.ps-id.out"
  run gm adopt
  [[ $output == *"adopted app"* ]]
}

@test "adopt takes nothing over if docker does not answer or is on another host" {
  running
  docker_script - ps 1
  run gm adopt
  [[ $output == *"skipped app: cannot look at its containers"* ]]
  docker_script - ps 0
  container "$(unnamed "$V1" /db)"
  docker_script - inspect 1
  run gm adopt
  [[ $output == *"skipped app: cannot look at its containers"* ]]
  echo ssh://user@example.org >"$DOCKER_MOCK_DIR/-.context.out"
  run gm adopt
  [ "$status" -ne 0 ]
  [ ! -e "$STATE_DIR/state/app.json" ]
}

@test "with a secrets.env adopt does not show the paths in the container" {
  running
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  container "$(unnamed "$V1" /hunter2)"
  not_adopted
  [[ $output != *hunter2* ]]
  run grep hunter2 "$LOGGER_LOG"
  [ "$status" -eq 1 ]
}

@test "a stack that gitmops has started itself is not asked about" {
  running
  gm run
  container "$(unnamed "$V1" /db)"
  run gm adopt
  [[ $output == *"adopted app"* ]]
  add_stack app v2
  commit_push v2
  gm run
  [ "$(field app status)" = ok ]
}

@test "adopt records a version that was started by hand for a stack that gitmops has" {
  running
  gm run
  container "$(unnamed "$V1" /db)"
  add_stack app v2
  commit_push v2
  run gm adopt
  [[ $output == *"adopted app"* ]]
  : >"$DOCKER_LOG"
  gm run
  run grep -E '^app .* (down|up) ' "$DOCKER_LOG"
  [ "$status" -eq 1 ]
}

@test "a first deployment that did not get past down still asks on the next try" {
  for how in failed killed; do
    rm -rf "${T:?}/state" "${T:?}/$V1/file"
    add_stack app "$how"
    commit_push "$how"
    mkdir -p "$STACK_ROOT/app" "$T/$V1"
    container "$(unnamed "$V1" /db)"
    if [ "$how" = failed ]; then
      docker_script app down 1 0
    else
      # shellcheck disable=SC2016 # for the hook
      printf '#!/usr/bin/env bash\n[[ $2 != down ]] || pkill -9 -f "%s"\n' "$T/gitmops.conf" >"$DOCKER_MOCK_DIR/hook"
      chmod +x "$DOCKER_MOCK_DIR/hook"
    fi
    run gm run
    if [ "$how" = failed ]; then [ "$status" -eq 1 ]; else [ "$status" -eq 137 ]; fi
    rm -f "$DOCKER_MOCK_DIR/hook"
    [[ $(field app restarting_since) == 20* ]]
    # the old container is still there and writes
    touch "$T/$V1/file"
    add_stack app "$how again"
    commit_push "$how again"
    : >"$DOCKER_LOG"
    run gm run
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"app: invalid: nothing restarted: its containers have volumes without a name"* ]]
    run grep -E '^app .* (down|up) ' "$DOCKER_LOG"
    [ "$status" -eq 1 ]
  done
}

@test "a first deployment that failed after the start does not ask on the next try" {
  running
  docker_script app up 1 0
  run gm run
  [ "$(field app status)" = failed ]
  container "$(unnamed "$V1" /db)"
  add_stack app v2
  commit_push v2
  gm run
  [ "$(field app status)" = ok ]
}
