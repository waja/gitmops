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
  printf '#!/usr/bin/env bash\n[[ $2 != inspect ]] || pkill -9 -f "%s"\n' "$T/gitmops.conf" >"$DOCKER_MOCK_DIR/hook"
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
