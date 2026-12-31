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

# running [CONTENT]: app is in the repo and on the host. The volume V1 holds a file, V2 is empty.
running() {
  add_stack app "${1:-v1}"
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

# by_hand STACK [STATE_JSON [IMAGE [RESTART]]]: someone has copied the files of the repo and
# started the stack, by default its only container (service web) runs
by_hand() {
  local state=${2:-'{"Status": "running"}'}
  gmfn sync_repo
  mkdir -p "$STACK_ROOT/$1/container.conf"
  cp "$WORK/hosts/host01/$1/container.conf/"* "$STACK_ROOT/$1/container.conf/"
  echo '{"services": {"web": {"image": "web:1"}, "off": {"image": "off:1", "deploy": {"replicas": 0}}}}' >"$DOCKER_MOCK_DIR/$1.config-json.out"
  echo "abc $1 $STACK_ROOT/$1" >"$DOCKER_MOCK_DIR/-.ps-id.out"
  echo "{\"service\": \"web\", \"oneoff\": \"False\", \"mounts\": [], \"image\": \"${3:-web:1}\", \"state\": $state, \"restart\": \"${4:-unless-stopped}\"}" >"$DOCKER_MOCK_DIR/-.inspect.out"
}

# failed_twice STACK: v2 has failed and v3 was invalid, so there is no marker any more,
# and the repo is back on v2
failed_twice() {
  add_stack "$1" v2
  commit_push "$1 v2"
  docker_script "$1" up 1
  run gm run
  add_stack "$1" v3
  commit_push "$1 v3"
  docker_script "$1" config 1
  run gm run
  [ "$(field "$1" status)" = invalid ]
  add_stack "$1" v2
  commit_push "$1 v2 again"
  rm "$DOCKER_MOCK_DIR/$1.config" "$DOCKER_MOCK_DIR/$1.up"
  gm run
  [ "$(field "$1" status)" = failed ]
  [ ! -e "$STATE_DIR/inflight/$1" ]
}

# state_of STACK
state_of() { cat "$STATE_DIR/state/$1.json"; }

# both_failed: a and b have failed, neither has a marker
both_failed() {
  add_stack a v1
  add_stack b v1
  commit_push v1
  gm run
  failed_twice a
  failed_twice b
}

# plugin: what the monitoring says
plugin() { "$BATS_TEST_DIRNAME/../bin/check_gitmops" -d "$STATE_DIR"; }

# stops: the calls that stop or start a stack, in order
stops() {
  sed -nE 's/^- (stop|start) .*/\1/p; s/^app compose .* (down|up) .*/\1/p' "$DOCKER_LOG" | paste -sd' '
}

# on_docker CONDITION COMMAND: run COMMAND right before the docker call that CONDITION is true
# for ($2 is its subcommand). A container stops running with "stop", see the mock.
on_docker() {
  printf '#!/usr/bin/env bash\nif %s; then %s; fi\n' "$1" "$2" >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
}

# kill_run: the command that kills a run at once. The order of the processes is not fixed, so
# stop all of them first: otherwise the shell could still see that its subshell was killed.
kill_run() {
  echo "pkill -STOP -f '$T/gitmops.conf'; pkill -9 -f '$T/gitmops.conf'"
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
  # it also counts for the first deployment, then it is a stack like any other
  add_stack app v2
  commit_push v2
  gm run
  [ "$(field app status)" = ok ]
  [ ! -e "$STATE_DIR/unnamed/app" ]
  : >"$DOCKER_LOG"
  add_stack app v3
  commit_push v3
  gm run
  [ "$(field app status)" = ok ]
  [ "$(stops)" = "down up" ]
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
  : >"$DOCKER_LOG"
  run gm adopt
  [[ $output == *"adopted app"* ]]
  add_stack app v2
  commit_push v2
  gm run
  [ "$(field app status)" = ok ]
  [ "$(stops)" = "down up" ]
}

@test "adopt records a version that was started by hand for a stack that gitmops has" {
  running
  gm run
  container "$(unnamed "$V1" /db)"
  add_stack app v2
  commit_push v2
  by_hand app
  run gm adopt app
  [ "$status" -eq 0 ]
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
      printf '#!/usr/bin/env bash\n[[ $2 != down ]] || { %s; }\n' "$(kill_run)" >"$DOCKER_MOCK_DIR/hook"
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

# ---- a container that still writes -----------------------------------------

# late_write [CONTENT]: the container fills its empty volume V2 after gitmops has looked at it
late_write() {
  running "${1:-}"
  container "$(unnamed "$V2" /db)"
  on_docker '[[ $2 == stop ]]' "touch '$T/$V2/file'"
}

@test "a volume that is filled after the first look stops the deployment, and the stack runs again" {
  late_write
  run gm run
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"app: invalid: not deployed, its old containers were stopped for a check: its containers have volumes without a name"*"volume 222222222222 of service db (on /db)"* ]]
  [ "$(stops)" = "stop start" ]
  grep -q '^- stop abc$' "$DOCKER_LOG"
  grep -q '^- start abc$' "$DOCKER_LOG"
  [ "$(field app status)" = invalid ]
  [ "$(field app restarting_since)" = none ]
  [ "$(field app stopped)" = none ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  # known from now on: the stack is not stopped again, also if the file goes away while it runs
  rm "$T/$V2/file" "$DOCKER_MOCK_DIR/hook"
  : >"$DOCKER_LOG"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"nothing restarted: its containers have volumes without a name"* ]]
  [ -z "$(stops)" ]
  confirm
  gm run
  [ "$(field app status)" = ok ]
  [ "$(stops)" = "stop down up" ]
  [ "$(field app filled)" = none ]
}

@test "a volume that stays empty until the containers have stopped does not stop the deployment" {
  running
  container "$(unnamed "$V2" /cache)"
  gm run
  [ "$(field app status)" = ok ]
  [ "$(stops)" = "stop down up" ]
  [ "$(field app old_volumes)" = none ]
  grep -q "stack=app stopping its containers for a last look at their volumes without a name: $V2" "$LOGGER_LOG"
}

@test "a stack without such volumes is not stopped for a look" {
  running
  container '{"Type": "volume", "Name": "app_db", "Source": "/x", "Destination": "/db"}'
  gm run
  [ "$(stops)" = "down up" ]
}

@test "a run killed after the stop: the next one looks again, and starts the stack if it has data" {
  for data in yes no; do
    rm -rf "${STATE_DIR:?}" "${T:?}/$V2/file" "$DOCKER_MOCK_DIR/stopped"
    late_write "data $data"
    [ "$data" = yes ] || on_docker false true
    printf '[[ ! -e "%s/stopped" ]] || { %s; }\n' "$DOCKER_MOCK_DIR" "$(kill_run)" >>"$DOCKER_MOCK_DIR/hook"
    run gm run
    [ "$status" -eq 137 ]
    [ "$(field app stopped | jq -c .ids)" = '["abc"]' ]
    [ "$(field app old_volumes | jq -r '.[]')" = "$V2" ]
    [[ $(field app restarting_since) == 20* ]]
    # not taken for deployed in the meantime
    run gm adopt
    [[ $output == *"skipped app"* ]]
    rm "$DOCKER_MOCK_DIR/hook"
    : >"$DOCKER_LOG"
    run gm run
    if [ "$data" = yes ]; then
      [ "$status" -eq 1 ]
      [ "$(stops)" = start ]
      [ "$(field app status)" = invalid ]
      [ "$(field app restarting_since)" = none ]
    else
      [ "$status" -eq 0 ]
      [ "$(stops)" = "start stop down up" ]
      [ "$(field app status)" = ok ]
    fi
  done
}

@test "containers left stopped by a killed run start again, whether a deployment follows or not" {
  for next in same no-production invalid; do
    rm -rf "${STATE_DIR:?}" "${T:?}/$V2/file" "$DOCKER_MOCK_DIR/stopped"
    running "old $next"
    gmfn sync_repo
    gmfn export_container_conf HEAD:hosts/host01/app "$STACK_ROOT/app"
    container "$(unnamed "$V2" /db)"
    add_stack app "new $next"
    commit_push "new $next"
    on_docker "[[ -e '$DOCKER_MOCK_DIR/stopped' ]]" "$(kill_run)"
    run gm run
    [ "$status" -eq 137 ]
    [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = "new $next" ]
    # they start with the files they had before
    on_docker '[[ $2 == start ]]' "cp '$STACK_ROOT/app/container.conf/docker-compose.yml' '$T/seen'"
    : >"$DOCKER_LOG"
    case $next in
      same) touch "$T/$V2/file" ;;
      invalid) docker_script app config 1 ;;
      no-production) rm "$WORK/hosts/host01/app/container.conf/production.yml" ;;
    esac
    [ "$next" != no-production ] || commit_push "$next"
    run gm run
    echo "$output"
    [ "$status" -eq 1 ]
    [ "$(stops)" = start ]
    [ "$(cat "$T/seen")" = "old $next" ]
    [ ! -e "$STATE_DIR/inflight/app" ]
    [ "$(field app restarting_since)" = none ]
    [ "$(field app stopped)" = none ]
    [ "$(field app status)" = invalid ]
    rm -f "$DOCKER_MOCK_DIR/app.config"
    rm "$DOCKER_MOCK_DIR/hook"
  done
}

@test "a run killed between down and up, or a failed one, leaves the names of the old volumes" {
  for how in killed down up; do
    rm -rf "${STATE_DIR:?}" "$DOCKER_MOCK_DIR/stopped"
    : >"$DOCKER_LOG"
    running "$how"
    container "$(unnamed "$V2" /cache)"
    if [ "$how" = killed ]; then
      on_docker '[[ $2 == up ]]' "$(kill_run)"
    else
      docker_script app "$how" 1 0
    fi
    run gm run
    [ "$status" -ne 0 ]
    [ "$(field app stopped)" = none ]
    if [ "$how" = down ]; then
      # not removed, so they run and use the volumes again
      [ "$(stops)" = "stop down start" ]
      [ "$(field app old_volumes)" = none ]
      continue
    fi
    [ "$(field app old_volumes | jq -r '.[]')" = "$V2" ]
    rm -f "$DOCKER_MOCK_DIR/hook"
    # not even an adopt in between forgets them
    run gm adopt
    [ "$(field app old_volumes | jq -r '.[]')" = "$V2" ]
  done
}

@test "a stack that something else starts again during the look is not deployed" {
  running
  container "$(unnamed "$V2" /db)"
  cp "$DOCKER_MOCK_DIR/-.ps-id.out" "$DOCKER_MOCK_DIR/-.ps-running.out"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"its containers did not stay down while gitmops looked"* ]]
  [ "$(stops)" = "stop start" ]
}

@test "containers that cannot be stopped or looked at are not taken down" {
  running
  container "$(unnamed "$V2" /db)"
  docker_script - stop 1
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"cannot stop the containers it already has"* ]]
  [ "$(stops)" = "stop start" ]
  rm "$DOCKER_MOCK_DIR/-.stop"
  : >"$DOCKER_LOG"
  # the look before the stop works, the one after it does not
  on_docker "[[ -e '$DOCKER_MOCK_DIR/stopped' && \$2 == inspect ]]" "echo 1 >'$DOCKER_MOCK_DIR/-.inspect'"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"stopped for a check: cannot look at the containers it already has"* ]]
  # without knowing the mounts the old files are not put back either, the next run does it
  [ "$(stops)" = stop ]
  [ "$(field app status)" = failed ]
  rm "$DOCKER_MOCK_DIR/hook" "$DOCKER_MOCK_DIR/-.inspect"
  run gm run
  [[ $(stops) == "stop start"* ]]
}

@test "old containers that do not start again are a failure, and tried again" {
  late_write
  docker_script - start 1 0
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"app: failed: its old containers were stopped and cannot be started again"* ]]
  [ "$(field app status)" = failed ]
  [[ $(field app restarting_since) == 20* ]]
  # adopt does not hide it
  run gm adopt
  [[ $output != *"adopted app"* ]]
  run gm run
  [ "$status" -eq 1 ]
  [ "$(stops)" = "stop start start" ]
  [ "$(field app status)" = invalid ]
  [ "$(field app restarting_since)" = none ]
}

# killed_after_stop: a run that was killed right after it has stopped the containers of app,
# whose old version ran before.
killed_after_stop() {
  running old
  gmfn sync_repo
  gmfn export_container_conf HEAD:hosts/host01/app "$STACK_ROOT/app"
  container "$(unnamed "$V2" /db)"
  add_stack app new
  commit_push new
  on_docker "[[ -e '$DOCKER_MOCK_DIR/stopped' ]]" "$(kill_run)"
  run gm run
  [ "$status" -eq 137 ]
  rm "$DOCKER_MOCK_DIR/hook"
  : >"$DOCKER_LOG"
}

@test "containers left stopped by a killed run stay so if the stack has left the repo since" {
  killed_after_stop
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push removed
  run gm run
  echo "$output"
  [ "$status" -eq 0 ]
  [[ $output == *"app: orphan: "*"docker start abc" ]]
  [ -z "$(stops)" ]
  [ "$(field app status)" = orphan ]
  [ "$(field app stopped)" = none ]
  [[ $(field app restarting_since) == 20* ]]
  [ "$(field app old_volumes | jq -r '.[]')" = "$V2" ]
  # the files of the version that ran, for a start by hand
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = old ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  # said once, and also not started later
  run gm run
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$(stops)" ]
  # also not without the remote
  mv "$ORIGIN" "$ORIGIN.away"
  run gm run
  [ "$status" -eq 1 ]
  [ -z "$(stops)" ]
  # back in the repo: only a deployment starts it, not the old containers with maybe old data
  mv "$ORIGIN.away" "$ORIGIN"
  add_stack app new
  commit_push back
  touch "$T/$V2/file"
  run gm run
  [ "$status" -eq 1 ]
  [ "$(field app status)" = invalid ]
  [ -z "$(stops)" ]
  confirm
  run gm run
  [ "$status" -eq 0 ]
  [ "$(stops)" = "down up" ]
  [ "$(field app status)" = ok ]
  [ "$(field app stopped)" = none ]
}

@test "the old files of a stack that has left the repo do not come back while docker is another host's" {
  killed_after_stop
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push removed
  # nothing is known about the mounts of the containers here
  echo ssh://host02 >"$DOCKER_MOCK_DIR/-.context.out"
  run gm run
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"not reached through a local socket"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = new ]
  [ -e "$STATE_DIR/inflight/app" ]
  [[ $(field app stopped) == *abc* ]]
  rm "$DOCKER_MOCK_DIR/-.context.out"
  run gm run
  [[ $output == *"docker start abc" ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = old ]
}

@test "the old files of a stack that has left the repo come back later if they cannot now" {
  killed_after_stop
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push removed
  mv "$STATE_DIR/backups/app" "$T/away"
  ln -s "$T/away" "$STATE_DIR/backups/app"
  run gm run
  echo "$output"
  [[ $output == *"its old files cannot be put back; the next run tries it again"* ]]
  [[ $output != *"docker start"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = new ]
  rm "$STATE_DIR/backups/app"
  mv "$T/away" "$STATE_DIR/backups/app"
  run gm run
  [[ $output == *"docker start abc" ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = old ]
  [ -z "$(stops)" ]
}

@test "the old files of a stack that has left the repo do not replace data in container.conf" {
  killed_after_stop
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push removed
  mkdir "$STACK_ROOT/app/container.conf/data"
  echo precious >"$STACK_ROOT/app/container.conf/data/db"
  container "{\"Type\": \"bind\", \"Source\": \"$STACK_ROOT/app/container.conf/data\", \"Destination\": \"/db\"}"
  run gm run
  echo "$output"
  [[ $output == *"not restoring the files of stack app: container "*"container.conf/data;"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/data/db")" = precious ]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = new ]
  [ -e "$STATE_DIR/inflight/app" ]
}

@test "a stack that was gone does not start its old containers again, even if its files came back late" {
  killed_after_stop
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push removed
  mv "$STATE_DIR/backups/app" "$T/away"
  ln -s "$T/away" "$STATE_DIR/backups/app"
  run gm run
  [[ $output == *"its old files cannot be put back"* ]]
  [ "$(field app status)" = orphan ]
  rm "$STATE_DIR/backups/app"
  mv "$T/away" "$STATE_DIR/backups/app"
  add_stack app new
  rm "$WORK/hosts/host01/app/container.conf/production.yml"
  commit_push back
  run gm run
  echo "$output"
  [ "$status" -eq 1 ]
  [ "$(field app status)" = invalid ]
  [ -z "$(stops)" ]
  [ "$(field app stopped)" = none ]
}

@test "stopped containers that down has not removed start again" {
  for how in killed failed; do
    rm -rf "${STATE_DIR:?}" "$DOCKER_MOCK_DIR/stopped"
    : >"$DOCKER_LOG"
    running "old $how"
    gmfn sync_repo
    gmfn export_container_conf HEAD:hosts/host01/app "$STACK_ROOT/app"
    gm adopt
    container "$(unnamed "$V2" /cache)"
    add_stack app "new $how"
    commit_push "new $how"
    if [ "$how" = killed ]; then
      on_docker '[[ $2 == down ]]' "$(kill_run)"
      run gm run
      [ "$status" -eq 137 ]
      [ "$(field app stopped | jq -c .ids)" = '["abc"]' ]
      rm "$DOCKER_MOCK_DIR/hook"
      # the next version cannot be deployed
      rm "$WORK/hosts/host01/app/container.conf/production.yml"
      commit_push invalid
      run gm run
      [ "$(field app status)" = invalid ]
    else
      docker_script app down 1 0
      run gm run
      [ "$(field app status)" = failed ]
      [ "$(field app failed_tree)" != none ]
    fi
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $(stops) == *" start" ]]
    [ "$(field app stopped)" = none ]
    [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = "old $how" ]
  done
  # back on the version that runs: that is deployed, as after every failed "down"
  git -C "$WORK" revert --no-edit HEAD >/dev/null
  git -C "$WORK" push -q origin HEAD:main
  run gm run
  [ "$status" -eq 0 ]
  [ "$(field app status)" = ok ]
}

@test "the volume of a container that is gone stays recorded when the others are stopped again" {
  local a=$V1 b=$V2
  running
  mkdir -p "$STATE_DIR/state"
  echo '{"stack": "app"}' >"$STATE_DIR/state/app.json"
  volumes_of() { field app old_volumes | jq -r '.[]'; }
  # "down" was cut short: the container with the first volume is gone, the other runs again
  gmfn state_set_stopped app $'one\ntwo' "$a"$'\n'"$b"
  gmfn state_set_started app ""
  [ "$(volumes_of)" = "$a"$'\n'"$b" ]
  # the other one is stopped and started again, more than once and also after a kill
  gmfn state_set_stopped app two "$b"
  gmfn state_set_stopped app two "$b"
  gmfn state_set_started app 1
  [ "$(volumes_of)" = "$a"$'\n'"$b" ]
  gmfn state_set_stopped app two "$b"
  gmfn state_set_started app 1
  [ "$(volumes_of)" = "$a"$'\n'"$b" ]
  [ "$(field app stopped)" = none ]
}

@test "a container that compose leaves behind after the check of the volumes is named" {
  for left in yes no; do
    rm -rf "${STATE_DIR:?}" "$DOCKER_MOCK_DIR/stopped"
    running "$left"
    container "$(unnamed "$V2" /db)"
    [ "$left" = yes ] || on_docker '[[ $2 == down ]]' "rm '$DOCKER_MOCK_DIR/-.ps-id.out'"
    run gm run
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(field app status)" = ok ]
    if [ "$left" = yes ]; then
      [[ $output == *"warning: stack app: gitmops has stopped these containers"*"not active: abc;"* ]]
    else
      [ -z "$output" ]
    fi
  done
}

@test "without the remote nobody is told to start old containers with the new files" {
  killed_after_stop
  mv "$ORIGIN" "$ORIGIN.away"
  mv "$STATE_DIR/backups/app" "$T/away"
  ln -s "$T/away" "$STATE_DIR/backups/app"
  run gm run
  echo "$output"
  [[ $output == *"do not start them by hand until then, its old files could not be put back: abc" ]]
  [[ $output != *"docker start"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = new ]
  rm "$STATE_DIR/backups/app"
  mv "$T/away" "$STATE_DIR/backups/app"
  # the same if docker is another host's: nothing is known about the mounts here
  echo ssh://host02 >"$DOCKER_MOCK_DIR/-.context.out"
  run gm run
  [[ $output == *"do not start them by hand until then"* ]]
  [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = new ]
}

@test "without the remote the containers of a killed run stay stopped, until it is back" {
  for next in same removed; do
    rm -rf "${STATE_DIR:?}" "$DOCKER_MOCK_DIR/stopped"
    killed_after_stop
    touch "$T/$V2/file"
    if [ "$next" = removed ]; then
      # the last known commit still has it
      git -C "$WORK" rm -rq hosts/host01/app
      commit_push removed
    fi
    mv "$ORIGIN" "$ORIGIN.away"
    for i in 1 2; do
      run gm run
      echo "$output"
      [ "$status" -eq 1 ]
      [[ $output == *"app: failed: "*"stay stopped, because the remote cannot tell"*"docker start abc" ]]
      # with the files of the version that ran
      [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = old ]
      [ -z "$(stops)" ]
      [ "$(field app status)" = failed ]
      [ "$(field app failed_tree)" = none ]
      [ "$(field app stopped | jq -c .ids)" = '["abc"]' ]
      run plugin
      [ "$status" -eq 2 ]
    done
    mv "$ORIGIN.away" "$ORIGIN"
    run gm run
    echo "$output"
    [ "$(field app stopped)" = none ]
    [ "$(cat "$STACK_ROOT/app/container.conf/docker-compose.yml")" = old ]
    if [ "$next" = removed ]; then
      [ "$status" -eq 0 ]
      [ -z "$(stops)" ]
      [ "$(field app status)" = orphan ]
    else
      [ "$status" -eq 1 ]
      [ "$(stops)" = start ]
      [ "$(field app status)" = invalid ]
    fi
    rm "$T/$V2/file"
  done
}

@test "with a pin its commit decides about the containers of a killed run, not the remote" {
  running
  container "$(unnamed "$V2" /cache)"
  gm pin
  on_docker '[[ $2 == down ]]' "$(kill_run)"
  run gm run
  [ "$status" -eq 137 ]
  rm "$DOCKER_MOCK_DIR/hook"
  [ "$(field app stopped | jq -c .ids)" = '["abc"]' ]
  mv "$ORIGIN" "$T/away"
  # another docker daemon: nothing is started there, and the failure is recorded
  echo daemon-2 >"$DOCKER_MOCK_DIR/-.info.out"
  : >"$DOCKER_LOG"
  run gm run
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"not the docker daemon that was pinned"* ]]
  [ -z "$(stops)" ]
  [ "$(field app status)" = failed ]
  [ "$(field app stopped | jq -c .ids)" = '["abc"]' ]
  # the pinned one: they run again, then the stack is deployed
  rm "$DOCKER_MOCK_DIR/-.info.out"
  : >"$DOCKER_LOG"
  gm run
  [[ $(stops) == start* ]]
  [ "$(field app status)" = ok ]
  [ ! -e "$STATE_DIR/pin.json" ]
}

@test "with a pin a repaired stack is adopted by its name, and the pin stays" {
  both_failed
  by_hand b
  gm pin
  mv "$ORIGIN" "$T/away"
  gm adopt b
  [ "$(field b status)" = ok ]
  [ "$(field a status)" = failed ]
  [ -s "$STATE_DIR/pin.json" ]
}

@test "a clone that is gone or cannot be read does not start the containers of a killed run" {
  killed_after_stop
  mv "$ORIGIN" "$ORIGIN.away"
  mv "$STATE_DIR/repo" "$T/repo"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"clone of "*"app: failed: "* ]]
  [ -z "$(stops)" ]
  mkdir -p "$STATE_DIR/repo/.git"
  run gm run
  [ "$status" -eq 1 ]
  [ -z "$(stops)" ]
  [ "$(field app stopped)" != none ]
}

@test "a remote that answers counts for the containers of a killed run, even without a fast-forward" {
  for next in same removed; do
    rm -rf "${STATE_DIR:?}" "$DOCKER_MOCK_DIR/stopped"
    killed_after_stop
    [ "$next" = same ] || git -C "$WORK" rm -rq hosts/host01/app
    git -C "$WORK" commit -q --amend --allow-empty -m rewritten
    git -C "$WORK" push -qf origin HEAD:main
    run gm run
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"fast-forward failed"* ]]
    [ "$(field app stopped)" = none ]
    if [ "$next" = same ]; then
      [ "$(stops)" = start ]
    else
      [ -z "$(stops)" ]
      [ "$(field app status)" = orphan ]
    fi
  done
}

@test "a stack that is known to have left the repo stays an orphan without the remote" {
  killed_after_stop
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push removed
  mv "$STATE_DIR/backups/app" "$T/away"
  ln -s "$T/away" "$STATE_DIR/backups/app"
  run gm run
  [ "$(field app status)" = orphan ]
  mv "$ORIGIN" "$ORIGIN.away"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output != *"app: failed"* ]]
  [ "$(field app status)" = orphan ]
  [ "$(field app stopped | jq .left)" = true ]
  [ -z "$(stops)" ]
}

@test "a remote that hangs does not hold up a run after a killed one" {
  killed_after_stop
  printf '#!/usr/bin/env bash\necho "$*" >>"%s"\nexit 124\n' "$T/timeout.log" >"$T/mocks/timeout"
  chmod +x "$T/mocks/timeout"
  run gm run
  [ "$status" -eq 1 ]
  [[ $(cat "$T/timeout.log") == *" 60 git "*" fetch "* ]]
  [[ $output == *"app: failed: "*"stay stopped"* ]]
  [ -z "$(stops)" ]
  # only then is there a limit
  rm "$T/timeout.log" "$T/mocks/timeout"
  gm run
  printf '#!/usr/bin/env bash\ntouch "%s"\nexit 124\n' "$T/timeout.log" >"$T/mocks/timeout"
  chmod +x "$T/mocks/timeout"
  gm run
  [ ! -e "$T/timeout.log" ]
}

@test "old containers that do not start again are a failure, also with a version that failed before" {
  late_write
  on_docker false true
  docker_script app down 1 0
  run gm run
  [ "$status" -eq 1 ]
  [ "$(field app failed_tree)" = "$(git -C "$WORK" rev-parse HEAD:hosts/host01/app)" ]
  add_stack app v2
  commit_push v2
  on_docker '[[ $2 == stop ]]' "touch '$T/$V2/file'"
  docker_script - start 1 1 0
  run gm run
  [ "$status" -eq 1 ]
  git -C "$WORK" revert --no-edit HEAD >/dev/null
  git -C "$WORK" push -q origin HEAD:main
  : >"$DOCKER_LOG"
  run gm run
  [ "$status" -eq 1 ]
  [ "$(field app stopped)" != none ]
  # the next run tries it again, and this version still is the one that failed
  run gm run
  [ "$status" -eq 0 ]
  [ "$(stops)" = "start start" ]
  [ "$(field app stopped)" = none ]
  [ "$(field app status)" = failed ]
}

@test "after a failed start of the old containers, a stack that has left the repo is an orphan" {
  late_write
  gm adopt
  add_stack app v2
  commit_push v2
  docker_script - start 1 0
  run gm run
  [ "$status" -eq 1 ]
  [ "$(field app status)" = failed ]
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push removed
  run gm run
  [ "$status" -eq 0 ]
  [[ $output == *"app: orphan: "*"docker start "* ]]
  [ "$(stops)" = "stop start" ]
  [ "$(field app status)" = orphan ]
  [ "$(field app stopped)" = none ]
}

@test "a failed start of the old containers is over once they run again on the deployed tree" {
  late_write
  gm adopt
  add_stack app v2
  commit_push v2
  docker_script - start 1 0
  run gm run
  [ "$status" -eq 1 ]
  [ "$(field app status)" = failed ]
  git -C "$WORK" revert --no-edit HEAD >/dev/null
  git -C "$WORK" push -q origin HEAD:main
  run gm run
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(stops)" = "stop start start" ]
  [ "$(field app status)" = ok ]
}

@test "a run that cannot write the state does not stop the containers" {
  running
  container "$(unnamed "$V2" /db)"
  printf '#!/usr/bin/env bash\n[[ "$*" != *".stopped = "* ]] || exit 1\nexec %q "$@"\n' "$(command -v jq)" >"$T/mocks/jq"
  chmod +x "$T/mocks/jq"
  run gm run
  [ "$status" -ne 0 ]
  [[ $output == *"cannot write the state of stack app"* ]]
  [ -z "$(stops)" ]
}

@test "data that an adopted stack writes later stops its first deployment" {
  running
  container "$(unnamed "$V2" /db)"
  run gm adopt
  [[ $output == *"adopted app"* ]]
  touch "$T/$V2/file"
  # also after another adopt
  run gm adopt
  [[ $output == *"skipped app: its containers have volumes without a name"* ]]
  add_stack app v2
  commit_push v2
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"app: invalid: nothing restarted: its containers have volumes without a name"* ]]
  [ -z "$(stops)" ]
  confirm
  gm run
  [ "$(field app status)" = ok ]
  [ "$(field app adopted)" = none ]
  # what runs now is from gitmops
  : >"$DOCKER_LOG"
  add_stack app v3
  commit_push v3
  gm run
  [ "$(stops)" = "down up" ]
}

@test "an adopted stack whose first deployment failed after down is not asked about" {
  running
  container "$(unnamed "$V2" /db)"
  gm adopt
  add_stack app v2
  commit_push v2
  docker_script app up 1 0
  run gm run
  [ "$(field app status)" = failed ]
  [ "$(field app adopted)" = none ]
  touch "$T/$V2/file"
  add_stack app v3
  commit_push v3
  gm run
  [ "$(field app status)" = ok ]
}

# ---- one stack repaired by hand, others with a problem ---------------------

@test "adopting a repaired stack leaves the failure of another one alone, in either order" {
  for pair in "a b" "b a"; do
    read -r broken repaired <<<"$pair"
    rm -rf "${STATE_DIR:?}" "${STACK_ROOT:?}"/*
    git -C "$WORK" rm -rq --ignore-unmatch hosts
    both_failed
    before=$(state_of "$broken")
    by_hand "$repaired"
    run gm adopt "$repaired"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$output" = "adopted $repaired" ]
    [ "$(field "$repaired" status)" = ok ]
    [ "$(field "$repaired" failed_tree)" = none ]
    [ "$(state_of "$broken")" = "$before" ]
    # nor does a run or an adopt for all of them
    gm run
    run gm adopt
    [[ $output == *"skipped $broken, gitmops knows it already and its status failed is kept"* ]]
    [ "$(state_of "$broken")" = "$before" ]
    [ "$(field "$repaired" status)" = ok ]
    run plugin
    [ "$status" -eq 2 ]
    [[ $output == *"$broken"* ]]
  done
}

@test "adopt without a name keeps every status that is not ok, and a version that waits" {
  add_stack app v1
  commit_push v1
  gm run
  add_stack app v2
  commit_push v2
  before=$(state_of app)
  run gm adopt
  [[ $output == *"skipped app, gitmops knows it already and its status ok is kept"* ]]
  [ "$(state_of app)" = "$before" ]
  for how in pull config sync; do
    if [ "$how" = sync ]; then
      rm "$STACK_ROOT/app/docker-compose.yml" && mkdir "$STACK_ROOT/app/docker-compose.yml"
    else
      docker_script app "$how" 1
    fi
    run gm run
    [ "$status" -eq 1 ]
    before=$(state_of app)
    [ "$(field app status)" != ok ]
    run gm adopt
    [ "$status" -eq 0 ]
    [[ $output != *"adopted app"* ]]
    [ "$(state_of app)" = "$before" ]
    rm -f "$DOCKER_MOCK_DIR/app.$how"
  done
}

@test "a stack repaired by hand is not adopted unless it runs as in the repo" {
  both_failed
  before=$(state_of b)
  refused() {
    run gm adopt b
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"skipped b: $1"* ]]
    [ "$(state_of b)" = "$before" ]
  }
  # the files that gitmops has put back
  refused "its container.conf/ is not the version in the repository"
  by_hand b
  : >"$DOCKER_MOCK_DIR/-.ps-id.out"
  refused "it has no containers that were started from its directory"
  # the same project name, but another directory
  by_hand b
  echo "abc b /srv/elsewhere/b" >"$DOCKER_MOCK_DIR/-.ps-id.out"
  refused "it has no containers that were started from its directory"
  by_hand b '{"Status": "exited", "ExitCode": 1}'
  refused "service web is exited"
  # it was meant to go on
  by_hand b '{"Status": "exited", "ExitCode": 0}'
  refused "service web is exited"
  by_hand b '{"Status": "restarting"}'
  refused "service web is restarting"
  by_hand b '{"Status": "running", "Health": {"Status": "unhealthy"}}'
  refused "service web is unhealthy"
  by_hand b '{"Status": "running", "Health": {"Status": "starting"}}'
  refused "service web is starting"
  by_hand b '{"Status": "running"}' web:0
  refused "service web runs with another image"
  # an image that compose has built has the name of project and service
  by_hand b '{"Status": "running"}' nginx:1
  echo '{"services": {"web": {"build": {"context": "."}}}}' >"$DOCKER_MOCK_DIR/b.config-json.out"
  sed -i 's/^{/{"project": "old", /' "$DOCKER_MOCK_DIR/-.inspect.out"
  refused "service web runs with another image"
  sed 's/nginx:1/old-web/' "$DOCKER_MOCK_DIR/-.inspect.out" >"$T/inspect"
  cp "$T/inspect" "$DOCKER_MOCK_DIR/-.inspect.out"
  [ -z "$(secrets='' gmfn not_running b)" ]
  by_hand b
  echo '{"services": {"web": {"image": "web:1"}, "db": {"image": "db:1"}}}' >"$DOCKER_MOCK_DIR/b.config-json.out"
  refused "service db has no container"
  by_hand b
  docker_script b config-json 1
  refused "docker compose config fails"
  rm "$DOCKER_MOCK_DIR/b.config-json"
  docker_script - inspect 1
  refused "cannot look at its containers on this host"
  rm "$DOCKER_MOCK_DIR/-.inspect"
  # started by hand under another project name
  by_hand b '{"Status": "running", "Health": {"Status": "healthy"}}'
  echo "abc old $STACK_ROOT/b/container.conf" >"$DOCKER_MOCK_DIR/-.ps-id.out"
  gm adopt b
  [ "$(field b status)" = ok ]
  # no export of the comparison is left
  [ -z "$(find "$STATE_DIR" -maxdepth 1 -name 'tmp.*')" ]
}

@test "a repaired stack is not adopted while compose reads another .env than that of the repo" {
  both_failed
  echo TAG=new >"$WORK/hosts/host01/b/container.conf/.env"
  commit_push "b with .env"
  by_hand b
  cp "$WORK/hosts/host01/b/container.conf/.env" "$STACK_ROOT/b/container.conf/"
  echo TAG=old >"$STACK_ROOT/b/old.env"
  before=$(state_of b)
  # a wrong link, a file, a dangling link, none
  for how in "ln -s old.env" "cp $STACK_ROOT/b/old.env" "ln -s gone" ""; do
    rm -f "$STACK_ROOT/b/.env"
    [ -z "$how" ] || $how "$STACK_ROOT/b/.env"
    run gm adopt b
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"skipped b: its .env is not a link to container.conf/.env"* ]]
    [ "$(state_of b)" = "$before" ]
  done
  # the link may be written in another way
  ln -s "$STACK_ROOT/b/container.conf/.env" "$STACK_ROOT/b/.env"
  gm adopt b
  [ "$(field b status)" = ok ]
}

@test "a repaired stack can have a local .env if the repo has none" {
  both_failed
  by_hand b
  echo TAG=1 >"$STACK_ROOT/b/.env"
  gm adopt b
  [ "$(field b status)" = ok ]
}

@test "a repaired stack is adopted even if compose words its warnings in another way" {
  both_failed
  by_hand b
  echo 'warning: PW is empty' >"$DOCKER_MOCK_DIR/stdin.err"
  gm adopt b
  [ "$(field b status)" = ok ]
}

@test "a container that gitmops has stopped itself does not count as one that was meant to end" {
  running
  container "$(unnamed "$V2" /db)"
  docker_script app down 1
  docker_script - start 1
  run gm run
  echo "$output"
  [ "$(field app status)" = failed ]
  [ "$(field app stopped | jq -c .ids)" = '["abc"]' ]
  by_hand app
  before=$(state_of app)
  # inspected STARTED [STATUS]: the stopped container, without a restart policy
  inspected() {
    jq -n --arg t "$1" --arg s "${2:-exited}" '{id: "abc", service: "web", oneoff: "False", mounts: [], image: "web:1",
      state: {Status: $s, ExitCode: 0, StartedAt: $t}, restart: "no"}' >"$DOCKER_MOCK_DIR/-.inspect.out"
  }
  inspected 2026-01-01T00:00:00.5Z
  run gm adopt app
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"skipped app: service web was stopped by gitmops and has not been started since; start it with: docker start abc" ]]
  [ "$(state_of app)" = "$before" ]
  # started again by hand, and it runs or has come to its end since
  for state in running exited; do
    inspected 2999-01-01T00:00:00.5Z "$state"
    gm adopt app
    [ "$(field app status)" = ok ]
    [ "$(field app stopped)" = none ]
    echo "$before" >"$STATE_DIR/state/app.json"
  done
}

@test "a container that was meant to end does not stop the adoption" {
  both_failed
  by_hand b '{"Status": "exited", "ExitCode": 0}' web:1 no
  gm adopt b
  [ "$(field b status)" = ok ]
}

@test "adopt with a name that does not fit changes nothing" {
  both_failed
  before=$(cat "$STATE_DIR"/state/[ab].json)
  add_stack new v1
  commit_push new
  run gm adopt nope
  [ "$status" -ne 0 ]
  [[ $output == *"stack nope is not in the repository for this host"* ]]
  run gm adopt new
  [ "$status" -ne 0 ]
  [[ $output == *"stack new is not present in $STACK_ROOT"* ]]
  run gm adopt ""
  [ "$status" -eq 2 ]
  run gm adopt a b
  [ "$status" -eq 2 ]
  [ "$(cat "$STATE_DIR"/state/[ab].json)" = "$before" ]
  [ ! -e "$STATE_DIR/state/new.json" ]
}

@test "adopting one stack does not make the last complete run look fresh" {
  both_failed
  jq '.last_ok = "2026-01-01T00:00:00Z"' "$STATE_DIR/state/_repo.json" >"$T/r.json"
  mv "$T/r.json" "$STATE_DIR/state/_repo.json"
  by_hand b
  gm adopt b
  [ "$(field _repo last_ok)" = "2026-01-01T00:00:00Z" ]
}

@test "the damaged state file of one stack is neither replaced nor in the way of another" {
  both_failed
  echo '{"stack": "a", "sta' >"$STATE_DIR/state/a.json"
  by_hand b
  gm adopt b
  [ "$(field b status)" = ok ]
  run gm adopt
  [ "$status" -ne 0 ]
  [ "$(state_of a)" = '{"stack": "a", "sta' ]
  # a file without a status, but with a failure, counts as known
  echo '{"stack": "a", "failed_tree": "x"}' >"$STATE_DIR/state/a.json"
  run gm adopt
  [[ $output == *"skipped a, gitmops knows it already and its status unknown is kept"* ]]
  [ "$(state_of a)" = '{"stack": "a", "failed_tree": "x"}' ]
}

@test "a repair can be repeated: an adopt that was refused or killed leaves the failure" {
  both_failed
  before=$(state_of b)
  by_hand b '{"Status": "restarting"}'
  run gm adopt b
  [ "$status" -eq 1 ]
  by_hand b
  # shellcheck disable=SC2016 # for the hook
  printf '#!/usr/bin/env bash\n[[ $2 != inspect ]] || { %s; }\n' "$(kill_run)" >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
  run gm adopt b
  [ "$status" -eq 137 ]
  rm "$DOCKER_MOCK_DIR/hook"
  [ "$(state_of b)" = "$before" ]
  gm adopt b
  [ "$(field b status)" = ok ]
  gm adopt b
  [ "$(field b status)" = ok ]
}

@test "adopt with a name records a stack that was started by hand after its start was refused" {
  add_stack app v1
  commit_push init
  gm run
  # as after a start that was given up because its data has changed: no failed_tree
  f=$STATE_DIR/state/app.json
  jq '.status = "failed" | .restarting_since = "2020-01-01T00:00:00+00:00" | del(.failed_tree)' "$f" >"$T/failed.json"
  cat "$T/failed.json" >"$f"
  by_hand app '{"Status": "exited", "ExitCode": 1}'
  run gm adopt app
  [ "$status" -eq 1 ]
  [[ $output == *"service web is exited"* ]]
  [ "$(field app status)" = failed ]
  by_hand app
  run gm adopt
  [ "$status" -eq 0 ]
  [[ $output == *"skipped app, it was taken down"*"started it by hand: gitmops adopt app"* ]]
  [ "$(field app status)" = failed ]
  gm adopt app
  [ "$(field app status)" = ok ]
  [ "$(field app restarting_since)" = none ]
}
