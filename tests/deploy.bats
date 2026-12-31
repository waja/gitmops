#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# "gitmops run" deploying stacks, with the fake docker.

load test_helper

# calls [STACK]: the compose subcommands so far, "stack:subcommand" in order. Without
# the "config --format json" for a new stack, see move.bats.
calls() {
  sed -nE '/ config --format json$/d; s/^([^ ]+) compose .*docker-compose\.yml -f [^ ]+( --env-file [^ ]+)* ([a-z]+)( .*)?$/\1:\3/p' "$DOCKER_LOG" |
    { grep "^${1:-.*}:" || true; } | paste -sd' '
}

field() { jq -r --arg k "$2" '.[$k] // "none"' "$STATE_DIR/state/$1.json"; }
tree() { git -C "$WORK" rev-parse "HEAD:hosts/host01/$1"; }
live() { cat "$STACK_ROOT/$1/container.conf/docker-compose.yml"; }

# deployed STACK...: v1 of each stack is deployed, the docker log is empty again
deployed() {
  local s
  for s in "$@"; do add_stack "$s" v1; done
  commit_push v1
  gm run
  : >"$DOCKER_LOG"
}

last_ok_long_ago() {
  jq '.last_ok = "2026-01-01T00:00:00Z"' "$STATE_DIR/state/_repo.json" >"$T/r.json"
  mv "$T/r.json" "$STATE_DIR/state/_repo.json"
}

# change STACK CONTENT
change() {
  add_stack "$1" "$2"
  commit_push "$1 $2"
}

@test "a changed stack is deployed, the others are not touched" {
  deployed app db
  change app v2
  run gm run
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(live app)" = v2 ]
  [ "$(field app status)" = ok ]
  [ "$(field app tree)" = "$(tree app)" ]
  [ "$(field app commit)" = "$(git -C "$WORK" rev-parse HEAD)" ]
  [ "$(field app pending_since)" = none ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  grep -q "stack=app status=ok commit=" "$LOGGER_LOG"
  : >"$DOCKER_LOG"
  gm run
  [ ! -s "$DOCKER_LOG" ]
}

@test "every compose call names the project directory and both files, down keeps volumes" {
  d=$STACK_ROOT/app
  add_stack app
  echo prod >"$WORK/hosts/host01/app/container.conf/production.yml"
  commit_push init
  echo 'WAIT_TIMEOUT=7' >>"$T/gitmops.conf"
  COMPOSE_PROJECT_NAME=other gm run
  p="app compose --project-directory $d -p app -f $d/container.conf/docker-compose.yml -f $d/container.conf/production.yml"
  [ "$(grep -v -e 'compose version$' -e '^stdin ' -e '^- ' "$DOCKER_LOG")" = "$p config -q
$p pull --quiet
$p config --format json
$p down --remove-orphans
$p up -d --wait --wait-timeout 7" ]
}

@test "docker gets neither the lock nor the list of stacks" {
  add_stack app
  add_stack db
  commit_push init
  cat >"$DOCKER_MOCK_DIR/hook" <<HOOK
#!/usr/bin/env bash
echo "x \$([[ -e /proc/self/fd/9 ]] && echo lock) \$(cat)" >>"$T/seen"
HOOK
  chmod +x "$DOCKER_MOCK_DIR/hook"
  gm run
  [ "$(sort -u "$T/seen" | tr -d ' ')" = x ]
  [ "$(calls db)" = "db:config db:pull db:down db:up" ]
}

@test "a stack without production.yml is invalid, untouched, and an empty file is suggested" {
  deployed app
  git -C "$WORK" rm -q hosts/host01/app/container.conf/production.yml
  commit_push "lose production.yml"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"stack app: invalid: nothing restarted: container.conf/production.yml is missing in the repo"*"commit an empty file"* ]]
  grep -q "stack=app status=invalid .*commit an empty file" "$LOGGER_LOG"
  [ -z "$(calls)" ]
  [ -e "$STACK_ROOT/app/container.conf/production.yml" ]
  run gm dry-run
  [[ $output == *"app: would not deploy (changed)"*"commit an empty file"* ]]
  run gm adopt app
  [ "$status" -eq 1 ]
  [[ $output == *"skipped app: "*"commit an empty file"* ]]
  # one that gitmops does not know yet is only warned about
  mkdir "$STACK_ROOT/web"
  add_stack web v1
  rm "$WORK/hosts/host01/web/container.conf/production.yml"
  commit_push "web without production.yml"
  run gm adopt
  [ "$status" -eq 0 ]
  [[ $output == *"warning: stack web: "*"commit an empty file"* ]]
  add_stack app v1
  add_stack web v1
  commit_push "empty production.yml"
  gm run
  [ "$(field app status)" = ok ]
}

@test "new stacks are created and started, priority stacks first, then A-Z" {
  for s in zeta alpha watchtower traefik; do add_stack "$s"; done
  commit_push init
  gm run
  [ "$(calls | tr ' ' '\n' | grep :up | paste -sd' ')" = "traefik:up watchtower:up alpha:up zeta:up" ]
  # one stack is finished before the next begins
  [[ $(calls) == "traefik:config traefik:pull traefik:down traefik:up watchtower:config "* ]]
  [ "$(readlink "$STACK_ROOT/alpha/docker-compose.yml")" = container.conf/docker-compose.yml ]
}

@test "data/ and secrets.env stay untouched" {
  deployed app
  mkdir "$STACK_ROOT/app/data"
  echo d >"$STACK_ROOT/app/data/f"
  echo s >"$STACK_ROOT/app/secrets.env"
  before=$(find "$STACK_ROOT/app/data" "$STACK_ROOT/app/secrets.env" -printf '%p %s %m %T@ %C@\n' | sort)
  change app v2
  gm run
  change app v3
  docker_script app up 1
  run gm run
  [ "$(find "$STACK_ROOT/app/data" "$STACK_ROOT/app/secrets.env" -printf '%p %s %m %T@ %C@\n' | sort)" = "$before" ]
}

@test "an invalid compose file restarts nothing, restores the files and is tried again" {
  deployed app
  old=$(tree app)
  change app broken
  docker_script app config 1
  echo "validating app.yml: services.web must be a mapping" >"$DOCKER_MOCK_DIR/app.config.err"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"stack app: invalid: nothing restarted: validating app.yml: services.web must be a mapping"* ]]
  # the second config only asks for a reason that is safe to print
  [ "$(calls)" = "app:config app:config" ]
  [ "$(live app)" = v1 ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  [ "$(field app status)" = invalid ]
  [ "$(field app tree)" = "$old" ]
  [ "$(field app failed_tree)" = none ]
  [ "$(field app pending_since)" = none ]
  t=$(field app time)
  sleep 1
  run gm run
  [ "$(field app time)" = "$t" ]
  docker_script app config 0
  gm run
  [ "$(field app status)" = ok ]
  [ "$(live app)" = broken ]
}

@test "a config error never shows what could come from .env or secrets.env" {
  deployed app
  change app v2
  echo 'failed to read .env: line 2: unterminated quoted value "hunter2' >"$DOCKER_MOCK_DIR/app.config.err"
  # once the second call works without these files, once it fails like the first
  for second in 0 1; do
    docker_script app config 1 "$second"
    run gm run
    [ "$status" -eq 1 ]
    [[ $output == *"stack app: invalid: "*"details not shown"* ]]
    [[ $output != *hunter2* ]]
  done
  grep -q -- "--env-file /dev/null config -q --no-env-resolution --no-interpolate" "$DOCKER_LOG"
  run grep hunter2 "$LOGGER_LOG"
  [ "$status" -eq 1 ]
}

# warn_unset NAME...: "config" succeeds, but warns like compose about unset variables
warn_unset() {
  {
    echo '#!/usr/bin/env bash'
    echo '[[ $2 == config ]] || exit 0'
    printf 'echo '\''time="x" level=warning msg="The \\"%s\\" variable is not set. Defaulting to a blank string."'\'' >&2\n' "$@"
  } >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
}

@test "secrets.env is passed to every compose call, after .env" {
  d=$STACK_ROOT/app
  mkdir -p "$d"
  echo PW=hunter2 >"$d/secrets.env"
  add_stack app
  echo TAG=1 >"$WORK/hosts/host01/app/container.conf/.env"
  commit_push init
  COMPOSE_ENV_FILES=other.env gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(grep -c -- "production.yml --env-file $d/.env --env-file $d/secrets.env [cpdu]" "$DOCKER_LOG")" -eq 5 ]
  # without .env in the repo only secrets.env is left
  git -C "$WORK" rm -q hosts/host01/app/container.conf/.env
  commit_push "drop .env"
  : >"$DOCKER_LOG"
  gm run
  [ "$(grep -c -- "production.yml --env-file $d/secrets.env [cpdu]" "$DOCKER_LOG")" -eq 4 ]
}

@test "of the caller's variables only those for docker itself reach compose" {
  add_stack app
  commit_push init
  # shellcheck disable=SC2016 # for the hook
  printf '#!/usr/bin/env bash\n[[ $1 == - ]] || echo "${COMPOSE_ENV_FILES-unset} ${DB_PASSWORD-unset} $DOCKER_HOST $DOCKER_TLS $HOME" >>"%s"\n' "$T/seen" >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
  COMPOSE_ENV_FILES=other.env DB_PASSWORD="" DOCKER_HOST=unix:///x.sock DOCKER_TLS=1 HOME=/home/x gm run
  [ "$(sort -u "$T/seen")" = "unset unset unix:///x.sock 1 /home/x" ]
}

@test "secrets.env that goes away during a deployment: still passed on, and errors stay hidden" {
  deployed app
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  change app v2
  docker_script app up 1
  echo 'no such file: "/dev/hunter2"' >"$DOCKER_MOCK_DIR/app.up.err"
  # shellcheck disable=SC2016 # for the hook
  printf '#!/usr/bin/env bash\n[[ $2 != pull ]] || rm "%s"\n' "$STACK_ROOT/app/secrets.env" >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
  run gm run
  [ "$status" -eq 1 ]
  [ ! -e "$STACK_ROOT/app/secrets.env" ]
  [ "$(grep -c -- "--env-file $STACK_ROOT/app/secrets.env [cpdu]" "$DOCKER_LOG")" -eq 4 ]
  [[ $output == *"docker compose up: (details not shown"* ]]
  run grep -r hunter2 "$LOGGER_LOG" "$STATE_DIR/state"
  [ "$status" -eq 1 ]
}

@test "the call for a safe config error does not get secrets.env" {
  deployed app
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  change app v2
  docker_script app config 1
  run gm run
  [ "$status" -eq 1 ]
  [ "$(grep -c secrets.env "$DOCKER_LOG")" -eq 1 ]
  [[ $(grep ' compose ' "$DOCKER_LOG" | tail -n 1) == *"--env-file /dev/null config"* ]]
}

@test "a variable that is not set makes the stack invalid, nothing is restarted" {
  deployed app
  change app 'image: ${DB_PASSWORD} $TAG'
  warn_unset DB_PASSWORD DB_PASSWORD TAG
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"stack app: invalid: nothing restarted: variable not set: DB_PASSWORD TAG; "* ]]
  [ "$(calls)" = "app:config" ]
  [ "$(live app)" = v1 ]
  [ "$(field app status)" = invalid ]
  # tried again as soon as the variable is there
  rm "$DOCKER_MOCK_DIR/hook"
  gm run
  [ "$(field app status)" = ok ]
}

@test "nothing is deployed if compose does not warn about unset variables as expected" {
  deployed app
  change app v2
  # no warning at all, another wording, only one of the two places
  for text in "" 'level=warning msg="GITMOPS_CHECK_ENV and GITMOPS_CHECK_YAML are undefined"' \
    'msg="The \"GITMOPS_CHECK_YAML\" variable is not set. Defaulting to a blank string."'; do
    echo "$text" >"$DOCKER_MOCK_DIR/stdin.err"
    run gm run
    [ "$status" -eq 1 ]
    [[ $output == *"does not warn about unset variables in the known way, deploying nothing"* ]]
    [ -z "$(calls)" ]
    [ "$(live app)" = v1 ]
  done
  rm "$DOCKER_MOCK_DIR/stdin.err"
  gm run
  [ "$(live app)" = v2 ]
}

@test "an unset name that the compose files do not use is not shown" {
  deployed app
  change app 'image: ${hunter2_and_more}'
  warn_unset hunter2
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"variable not set: (name not shown"* ]]
  [[ $output != *hunter2* ]]
  run grep hunter2 "$LOGGER_LOG"
  [ "$status" -eq 1 ]
}

@test "warnings of compose are left out of the reason, they can quote a part of a password" {
  deployed app
  change app v2
  docker_script app up 1
  printf '%s\n' 'time="x" level=warning msg="The \"hunter2\" variable is not set."' "no such image" >"$DOCKER_MOCK_DIR/app.up.err"
  run gm run
  [[ $output == *"no such image"* ]]
  [[ $output != *hunter2* ]]
}

@test "with secrets.env, errors of pull, down and up are not shown" {
  deployed app
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  n=2
  for sub in pull down up; do
    change app "v$n"
    n=$((n + 1))
    docker_script app "$sub" 1
    printf '%s\n' 'no such file: "/dev/hunter2"' "container app-hunter2-1 is unhealthy" >"$DOCKER_MOCK_DIR/app.$sub.err"
    run gm run
    [ "$status" -eq 1 ]
    [[ $output == *"docker compose $sub: a container is unhealthy (details not shown"* ]]
    [[ $output != *hunter2* ]]
    docker_script app "$sub" 0
  done
  run grep -r hunter2 "$LOGGER_LOG" "$STATE_DIR/state"
  [ "$status" -eq 1 ]
}

@test "two stacks with the same compose project name are refused, also if one is unchanged" {
  deployed app.one db
  add_stack db v2
  change appone v1
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"stack appone: invalid: nothing restarted: stack app.one has the same compose project name"* ]]
  [ -z "$(calls appone)" ]
  [ "$(field db status)" = ok ]
  # an orphan may still run
  git -C "$WORK" rm -rq hosts/host01/app.one
  commit_push "remove app.one"
  run gm run
  [ "$(field app.one status)" = orphan ]
  [ -z "$(calls appone)" ]
}

@test "containers of this stack under another project name are not left running unnoticed" {
  deployed app
  change app v2
  # started by hand in the stack directory with -p, or without it in container.conf
  for wd in "$STACK_ROOT/app" "$STACK_ROOT/app/container.conf"; do
    : >"$DOCKER_LOG"
    # its own project next to it changes nothing: "down" would leave the other one
    printf '%s\n' "app $STACK_ROOT/app" "db $STACK_ROOT/db" "old $wd" >"$DOCKER_MOCK_DIR/-.ps.out"
    run gm run
    [ "$status" -eq 1 ]
    [[ $output == *"stack app: invalid: nothing restarted: containers of this stack belong to compose project old instead of app"*"docker compose -p old down"* ]]
    [ "$(calls)" = "app:config app:pull" ]
    [ "$(live app)" = v1 ]
    [ "$(field app restarting_since)" = none ]
  done
  # taken down by hand: the next run deploys
  echo "db $STACK_ROOT/db" >"$DOCKER_MOCK_DIR/-.ps.out"
  gm run
  [ "$(field app status)" = ok ]
  [ "$(live app)" = v2 ]
}

@test "containers with the stack's project name but no recorded directory are not taken down" {
  deployed app
  change app v2
  echo "app " >"$DOCKER_MOCK_DIR/-.ps.out"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"stack app: invalid: nothing restarted: compose project app on this host has containers without a recorded directory"* ]]
  [ "$(calls)" = "app:config app:pull" ]
  [ "$(live app)" = v1 ]
}

@test "a project directory that differs only by a space at the end is another one" {
  deployed app
  change app v2
  echo "app $STACK_ROOT/app " >"$DOCKER_MOCK_DIR/-.ps.out"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"compose project app on this host belongs to $STACK_ROOT/app "* ]]
  [ "$(calls)" = "app:config app:pull" ]
  [ "$(field app status)" = invalid ]
}

# A "gitmops run" that is killed right after it has removed the marker of app
killed_after_the_marker() {
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/rm" <<EOF
#!/usr/bin/env bash
$(command -v rm) "\$@"
[[ \${!#} != "$STATE_DIR/inflight/app" ]] || pkill -9 -f "$T/gitmops.conf"
EOF
  chmod +x "$T/fakebin/rm"
  PATH="$T/fakebin:$PATH" run gm run
  rm "$T/fakebin/rm"
  [ "$status" -eq 137 ]
  [ ! -e "$STATE_DIR/inflight/app" ]
}

@test "a run killed while it puts the files back has already recorded the failure" {
  deployed app
  change app v2
  docker_script app pull 1
  killed_after_the_marker
  [ "$(field app status)" = pull_failed ]
}

@test "a link that could not be put back is not forgotten when the run is killed" {
  deployed app
  rm "$STACK_ROOT/app/docker-compose.yml"
  echo mine >"$STACK_ROOT/app/docker-compose.yml"
  change app v2
  killed_after_the_marker
  [ "$(field app status)" = sync_failed ]
  change app v1
  run gm run
  [ "$status" -eq 1 ]
  [ "$(field app status)" = sync_failed ]
}

@test "a stack adopted while it runs under another project name is not deployed next to it" {
  add_stack app v1
  commit_push v1
  mkdir -p "$STACK_ROOT/app/container.conf"
  cp "$WORK"/hosts/host01/app/container.conf/* "$STACK_ROOT/app/container.conf/"
  # the containers were started by hand as project "old"
  echo "old $STACK_ROOT/app" >"$DOCKER_MOCK_DIR/-.ps.out"
  gm adopt
  adopted=$(field app tree)
  [ "$adopted" = "$(tree app)" ]
  change app v2
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"containers of this stack belong to compose project old instead of app"* ]]
  # neither "down" nor "up", and v2 is not recorded as deployed
  [ "$(calls)" = "app:config app:pull" ]
  [ "$(field app status)" = invalid ]
  [ "$(field app tree)" = "$adopted" ]
  [ "$(live app)" = v1 ]
  # once "old" is taken down, v2 is deployed under the stack's name
  : >"$DOCKER_MOCK_DIR/-.ps.out"
  gm run
  [ "$(field app status)" = ok ]
  [ "$(field app tree)" = "$(tree app)" ]
  [ "$(live app)" = v2 ]
}

@test "a project of another directory with the stack's project name is never taken down" {
  deployed app
  change app v2
  echo "app /opt/some where/app" >"$DOCKER_MOCK_DIR/-.ps.out"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"stack app: invalid: nothing restarted: compose project app on this host belongs to /opt/some where/app"* ]]
  [ "$(calls)" = "app:config app:pull" ]
  [ "$(live app)" = v1 ]
}

@test "the stack's own running containers do not stop a deployment" {
  deployed app
  change app v2
  ln -s "$STACK_ROOT" "$T/link"
  # also through a link; one of another project without a recorded directory
  printf '%s\n' "app $T/link/app" "app $STACK_ROOT/app/container.conf" "db " \
    >"$DOCKER_MOCK_DIR/-.ps.out"
  gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(field app status)" = ok ]
}

@test "nothing is restarted when the running containers cannot be listed" {
  deployed app
  change app v2
  # the first two are for the mounts, before the files are written
  docker_script - ps 0 0 1 0
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"nothing restarted: cannot list the containers on this host"* ]]
  [ "$(calls)" = "app:config app:pull" ]
  [ "$(live app)" = v1 ]
  gm run
  [ "$(field app status)" = ok ]
}

@test "a failed pull restarts nothing, restores the files and is tried again" {
  deployed app
  change app v2
  docker_script app pull 1 0
  run gm run
  [ "$status" -eq 1 ]
  [ "$(calls)" = "app:config app:pull" ]
  [ "$(field app status)" = pull_failed ]
  [ "$(live app)" = v1 ]
  gm run
  [ "$(field app status)" = ok ]
  [ "$(live app)" = v2 ]
}

@test "back on the deployed tree after invalid is ok again without a restart" {
  deployed app
  change app v2
  docker_script app config 1
  run gm run
  change app v1
  : >"$DOCKER_LOG"
  gm run
  [ "$(field app status)" = ok ]
  [ ! -s "$DOCKER_LOG" ]
}

@test "a failed up is remembered and not tried again until the tree changes" {
  deployed app
  old=$(tree app)
  change app v2
  docker_script app up 1 0
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"stack app: failed: docker compose up: "* ]]
  [ "$(field app status)" = failed ]
  [ "$(field app failed_tree)" = "$(tree app)" ]
  [ "$(field app tree)" = "$old" ]
  [ "$(field app pending_since)" = none ]
  : >"$DOCKER_LOG"
  # not tried again, also when another stack changes
  change db v1
  run gm run
  [ "$status" -eq 0 ]
  [ -z "$(calls app)" ]
  [ "$(field app status)" = failed ]
  run gm dry-run
  [[ $output == *"app: failed before, would not retry"* ]]
  change app v3
  gm run
  [ "$(calls app)" = "app:config app:pull app:down app:up" ]
  [ "$(field app status)" = ok ]
  [ "$(field app failed_tree)" = none ]
  # the files of the failed attempt never became a backup
  run grep -rl v2 "$STATE_DIR/backups/app"
  [ "$status" -eq 1 ]
}

@test "a failed down does not start the stack" {
  deployed app
  change app v2
  docker_script app down 1
  run gm run
  [ "$status" -eq 1 ]
  [ "$(calls)" = "app:config app:pull app:down" ]
  [ "$(field app status)" = failed ]
  [ "$(field app failed_tree)" = "$(tree app)" ]
}

@test "back on the last good tree after a failure is deployed, the stack may be down" {
  deployed app
  change app v2
  docker_script app up 1 0
  run gm run
  # an invalid commit in between restarts nothing and must not hide the failure
  change app v3
  docker_script app config 1
  run gm run
  [ "$(field app status)" = invalid ]
  docker_script app config 0
  change app v1
  : >"$DOCKER_LOG"
  gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(field app status)" = ok ]
  [ "$(live app)" = v1 ]
}

@test "back on the failed tree after an invalid one is failed again, not deployed" {
  deployed app
  change app v2
  docker_script app up 1
  run gm run
  change app v3
  docker_script app config 1
  run gm run
  change app v2
  : >"$DOCKER_LOG"
  gm run
  [ ! -s "$DOCKER_LOG" ]
  [ "$(field app status)" = failed ]
}

@test "a new stack that fails is remembered too" {
  add_stack app
  commit_push init
  docker_script app up 1
  run gm run
  [ "$status" -eq 1 ]
  [ "$(field app status)" = failed ]
  [ "$(field app tree)" = none ]
  : >"$DOCKER_LOG"
  gm run
  [ ! -s "$DOCKER_LOG" ]
}

@test "a new invalid stack that leaves the repo again leaves no state" {
  add_stack app
  add_stack bad
  commit_push init
  docker_script bad config 1
  run gm run
  [ "$(field bad status)" = invalid ]
  git -C "$WORK" rm -rq hosts/host01/bad
  commit_push "remove bad"
  gm run
  [ ! -e "$STATE_DIR/state/bad.json" ]
}

@test "a failed sync leads to no docker call for that stack and keeps the deployed tree" {
  deployed app db
  old=$(tree app)
  rm "$STACK_ROOT/app/docker-compose.yml"
  echo mine >"$STACK_ROOT/app/docker-compose.yml"
  add_stack db v2
  change app v2
  run gm run
  [ "$status" -eq 1 ]
  [ -z "$(calls app)" ]
  [ "$(calls db)" = "db:config db:pull db:down db:up" ]
  [ "$(field app status)" = sync_failed ]
  [ "$(field app tree)" = "$old" ]
  [ "$(field app failed_tree)" = none ]
  [ "$(live app)" = v1 ]
  [ "$(cat "$STACK_ROOT/app/docker-compose.yml")" = mine ]
}

@test "with BACKUP_KEEP=1 the working files survive any number of failures" {
  echo BACKUP_KEEP=1 >>"$T/gitmops.conf"
  deployed app
  for i in 2 3 4; do
    change app "v$i"
    docker_script app up 1
    run gm run
    [ "$(field app status)" = failed ]
    [ "$(cat "$STATE_DIR"/backups/app/*/container.conf/docker-compose.yml)" = v1 ]
  done
  change app v5
  docker_script app config 1
  for i in 1 2 3; do run gm run; done
  [ "$(live app)" = v1 ]
}

@test "a run killed between down and up is made up for, also back on the old tree" {
  deployed app
  change app v2
  cat >"$DOCKER_MOCK_DIR/hook" <<HOOK
#!/usr/bin/env bash
[[ \$2 != up ]] || pkill -9 -f "$T/gitmops.conf"
HOOK
  chmod +x "$DOCKER_MOCK_DIR/hook"
  run gm run
  [ -e "$STATE_DIR/inflight/app" ]
  [ "$(field app status)" = ok ]
  rm "$DOCKER_MOCK_DIR/hook"
  change app v1
  : >"$DOCKER_LOG"
  gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(live app)" = v1 ]
  [ ! -e "$STATE_DIR/inflight/app" ]
}

# killed_between_down_and_up: the next "gm run" dies there
killed_between_down_and_up() {
  cat >"$DOCKER_MOCK_DIR/hook" <<HOOK
#!/usr/bin/env bash
[[ \$2 != up ]] || pkill -9 -f "$T/gitmops.conf"
HOOK
  chmod +x "$DOCKER_MOCK_DIR/hook"
  run gm run
  rm "$DOCKER_MOCK_DIR/hook"
}

@test "a killed deployment is not forgotten when the next attempts fail before down" {
  deployed app
  change app v2
  killed_between_down_and_up
  change app v1
  docker_script app config 1 1 0
  run gm run
  [ "$(field app status)" = invalid ]
  docker_script app pull 1 0
  run gm run
  [ "$(field app status)" = pull_failed ]
  [ "$(field app restarting_since)" != none ]
  : >"$DOCKER_LOG"
  gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(field app status)" = ok ]
  [ "$(field app restarting_since)" = none ]
}

@test "adopt does not forget a stack that was taken down and not started again" {
  deployed app db
  change app v2
  killed_between_down_and_up
  change app v1
  docker_script app pull 1 0
  run gm run
  [ "$(field app status)" = pull_failed ]
  [ ! -e "$STATE_DIR/inflight/app" ]
  last_ok_long_ago
  run gm adopt
  [[ $output == *"skipped app, it was taken down and not started again"* ]]
  [[ $output == *"adopted db"* ]]
  [ "$(field app status)" = pull_failed ]
  [ "$(field _repo last_ok)" = "2026-01-01T00:00:00Z" ]
  : >"$DOCKER_LOG"
  gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(field app status)" = ok ]
}

@test "adopt does not forget a stopped stack that was an orphan in between" {
  deployed app db
  change app v2
  killed_between_down_and_up
  change app v1
  docker_script app pull 1 0
  run gm run
  [ "$(field app status)" = pull_failed ]
  git -C "$WORK" rm -rq hosts/host01/app hosts/host01/db
  commit_push "remove both"
  gm run
  [ "$(field app status)" = orphan ]
  [ "$(field db status)" = orphan ]
  git -C "$WORK" revert --no-edit HEAD >/dev/null
  git -C "$WORK" push -q origin HEAD:main
  last_ok_long_ago
  run gm adopt
  [[ $output == *"skipped app, it was taken down and not started again"* ]]
  [ "$(field app status)" = orphan ]
  [ "$(field app restarting_since)" != none ]
  [ "$(field _repo last_ok)" = "2026-01-01T00:00:00Z" ]
  # an orphan that was not being restarted can be adopted
  [[ $output == *"adopted db"* ]]
  [ "$(field db status)" = ok ]
  : >"$DOCKER_LOG"
  gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(field app status)" = ok ]
}

@test "a killed deployment is made up for after a foreign project was in the way" {
  deployed app
  change app v2
  killed_between_down_and_up
  change app v1
  echo "old $STACK_ROOT/app" >"$DOCKER_MOCK_DIR/-.ps.out"
  : >"$DOCKER_LOG"
  run gm run
  [ "$status" -eq 1 ]
  [ "$(calls)" = "app:config app:pull" ]
  [ "$(field app status)" = invalid ]
  [ "$(field app restarting_since)" != none ]
  : >"$DOCKER_MOCK_DIR/-.ps.out"
  : >"$DOCKER_LOG"
  gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(field app status)" = ok ]
}

@test "a stack killed in its first deployment and removed from the repo becomes an orphan" {
  add_stack app
  commit_push init
  killed_between_down_and_up
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push "remove app"
  gm run
  [ "$(field app status)" = orphan ]
  gm run
  [ "$(field app status)" = orphan ]
}

@test "back on the deployed tree is not ok while a link in the stack directory is wrong" {
  deployed app
  rm "$STACK_ROOT/app/docker-compose.yml"
  echo mine >"$STACK_ROOT/app/docker-compose.yml"
  change app v2
  run gm run
  change app v1
  run gm run
  [ "$(field app status)" = sync_failed ]
  rm "$STACK_ROOT/app/docker-compose.yml"
  gm run
  [ "$(field app status)" = ok ]
  [ -L "$STACK_ROOT/app/docker-compose.yml" ]
}

@test "an orphan that returns with a wrong link is sync_failed, not ok" {
  deployed app
  rm "$STACK_ROOT/app/docker-compose.yml"
  echo mine >"$STACK_ROOT/app/docker-compose.yml"
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push "remove app"
  gm run
  [ "$(field app status)" = orphan ]
  before=$(field _repo last_ok)
  change app v1
  sleep 1
  run gm run
  [ "$status" -eq 1 ]
  [ "$(field app status)" = sync_failed ]
  [ "$(field _repo last_ok)" = "$before" ]
  rm "$STACK_ROOT/app/docker-compose.yml"
  gm run
  [ "$(field app status)" = ok ]
  [ -L "$STACK_ROOT/app/docker-compose.yml" ]
}

@test "one failing stack does not stop the others, but the run is not a successful one" {
  deployed app db
  last_ok_long_ago
  add_stack app v2
  change db v2
  docker_script app up 1
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"1 stack(s) could not be deployed"* ]]
  [ "$(field db status)" = ok ]
  [ "$(field _repo last_ok)" = "2026-01-01T00:00:00Z" ]
  # the failed tree is not tried again: nothing fails in this run
  gm run
  [ "$(field app status)" = failed ]
  [ "$(field _repo last_ok)" != "2026-01-01T00:00:00Z" ]
}

@test "the lock is held during every docker call, also with several stacks" {
  add_stack app
  add_stack db
  commit_push init
  cat >"$DOCKER_MOCK_DIR/hook" <<HOOK
#!/usr/bin/env bash
if flock -n "$STATE_DIR/gitmops.lock" true; then echo free; else echo held; fi >>"$T/lock"
HOOK
  chmod +x "$DOCKER_MOCK_DIR/hook"
  gm run
  [ "$(sort "$T/lock" | uniq -c | tr -s ' ')" = " 20 held" ]
  flock -n "$STATE_DIR/gitmops.lock" true
}

@test "files are not confirmed when the new state cannot be written" {
  deployed app
  old=$(tree app)
  change app v2
  mkdir "$T/fakebin"
  cat >"$T/fakebin/jq" <<FAKE
#!/bin/bash
# a full disk: writing the state of the finished deployment fails
if [[ \$1 == -n && \$* == *"--arg status ok --arg tree"* ]]; then exit 5; fi
exec $(command -v jq) "\$@"
FAKE
  chmod +x "$T/fakebin/jq"
  PATH="$T/fakebin:$PATH" run gm run
  [ "$status" -ne 0 ]
  [[ $(calls) == *"app:up" ]]
  [ -e "$STATE_DIR/inflight/app" ]
  [ "$(field app tree)" = "$old" ]
  # the next run deploys it again
  gm run
  [ "$(field app tree)" = "$(tree app)" ]
  [ ! -e "$STATE_DIR/inflight/app" ]
}

@test "without docker nothing is touched and the run is not a successful one" {
  deployed app
  before=$(field _repo last_ok)
  change app v2
  docker_script '*' version 1
  sleep 1
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"docker compose (v2 plugin) does not work"* ]]
  [ "$(live app)" = v1 ]
  [ "$(field app status)" = ok ]
  [ "$(field app pending_since)" != none ]
  [ "$(field _repo last_ok)" = "$before" ]
}

@test "a failure that cannot be recorded leaves the old state and the marker" {
  deployed app
  rm "$STACK_ROOT/app/docker-compose.yml"
  echo mine >"$STACK_ROOT/app/docker-compose.yml"
  change app v2
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/jq" <<EOF
#!/usr/bin/env bash
[[ " \$* " != *" sync_failed "* ]] || { printf '{"sta'; exit 2; }
exec $(command -v jq) "\$@"
EOF
  chmod +x "$T/fakebin/jq"
  PATH="$T/fakebin:$PATH" run gm run
  [ "$status" -ne 0 ]
  [ "$(field app status)" = ok ]
  [ -e "$STATE_DIR/inflight/app" ]
  run gm run
  [ "$(field app status)" = sync_failed ]
}

@test "a run that cannot write the state stops before down" {
  deployed app db
  change app v2
  change db v2
  last_ok_long_ago
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/jq" <<EOF
#!/usr/bin/env bash
[[ "\$*" != *".restarting_since //="* ]] || exit 2
exec $(command -v jq) "\$@"
EOF
  chmod +x "$T/fakebin/jq"
  : >"$DOCKER_LOG"
  PATH="$T/fakebin:$PATH" run gm run
  [ "$status" -ne 0 ]
  [ "$(calls)" = "app:config app:pull" ]
  [ "$(field _repo last_ok)" = "2026-01-01T00:00:00Z" ]
  gm run
  [ "$(field app status)" = ok ]
  [ "$(field db status)" = ok ]
  [ "$(live app)$(live db)" = v2v2 ]
}

@test "an older failure does not count for a stack that was taken down again" {
  deployed app
  change app v2
  docker_script app up 1
  run gm run
  rm "$DOCKER_MOCK_DIR"/app.up*
  change app v3
  killed_between_down_and_up
  # back on the tree that failed first: its failure says nothing about v3's "down"
  change app v2
  rm "$STATE_DIR/inflight/app"
  run gm adopt
  [[ $output == *"skipped app, it was taken down and not started again"* ]]
  : >"$DOCKER_LOG"
  gm run
  [ "$(calls)" = "app:config app:pull app:down app:up" ]
  [ "$(field app status)" = ok ]
  [ "$(live app)" = v2 ]
}

@test "adopt does not forget a stopped stack when the recovery was killed too" {
  # the last recorded status is ok, or failed with another tree than the repo's
  for up in 0 1; do
    rm -rf "${STATE_DIR:?}" "${STACK_ROOT:?}"
    deployed app
    change app "v2.$up"
    if [ "$up" = 0 ]; then
      killed_between_down_and_up
    else
      docker_script app up 1
      run gm run
      rm "$DOCKER_MOCK_DIR"/app.up*
    fi
    change app "v3.$up"
    killed_after_the_marker
    run gm adopt
    [[ $output == *"skipped app, it was taken down and not started again"* ]]
    [ "$(field app restarting_since)" != none ]
    : >"$DOCKER_LOG"
    gm run
    [ "$(calls)" = "app:config app:pull app:down app:up" ]
    [ "$(field app status)" = ok ]
  done
}

@test "adopt skips a failed stack until its marker is removed" {
  deployed app
  change app v2
  docker_script app up 1
  run gm run
  change db v1
  last_ok_long_ago
  gm adopt >/dev/null
  [ "$(field app status)" = failed ]
  [ "$(field _repo last_ok)" = "2026-01-01T00:00:00Z" ]
  rm "$STATE_DIR/inflight/app"
  # without a name adopt cannot know that app was repaired
  gm adopt >/dev/null
  [ "$(field app status)" = failed ]
  [ "$(field _repo last_ok)" = "2026-01-01T00:00:00Z" ]
  echo "abc app $STACK_ROOT/app" >"$DOCKER_MOCK_DIR/-.ps-id.out"
  echo '{}' >"$DOCKER_MOCK_DIR/app.config-json.out"
  gm adopt app >/dev/null
  [ "$(field app status)" = ok ]
  # db is in the repo but not on the host: that is no problem to report
  gm adopt >/dev/null
  [ "$(field _repo last_ok)" != "2026-01-01T00:00:00Z" ]
  [ "$(field app failed_tree)" = none ]
  : >"$DOCKER_LOG"
  gm run
  [ -z "$(calls app)" ]
}

@test "dry-run changes nothing and only reads from docker" {
  deployed app
  change app v2
  git -C "$STATE_DIR/repo" pull -q
  before=$(snapshot | grep -v "^$DOCKER_LOG ")
  gm dry-run
  [ "$(snapshot | grep -v "^$DOCKER_LOG ")" = "$before" ]
  [ -s "$DOCKER_LOG" ]
  [ -z "$(grep -vE '^- (context inspect|ps -a|inspect) ' "$DOCKER_LOG")" ]
}

@test "dry-run shows a clash of project names" {
  deployed db
  add_stack app.one
  change appone v1
  git -C "$STATE_DIR/repo" pull -q
  run gm dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"app.one: would not deploy (new), stack appone has the same compose project name"* ]]
  [[ $output == *"appone: would not deploy (new), stack app.one has the same compose project name"* ]]
  [[ $output == *"db: unchanged"* ]]
}

@test "a STACK_ROOT with a newline is refused" {
  # the output of "docker ps" has one container per line
  deployed app
  change app v2
  printf 'STACK_ROOT="%s"\n' "$T/a"$'\n'"b" >>"$T/gitmops.conf"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"STACK_ROOT must not contain a newline"* ]]
  [ -z "$(calls)" ]
}

@test "a bad WAIT_TIMEOUT is refused" {
  echo 'WAIT_TIMEOUT=2m' >>"$T/gitmops.conf"
  run gm status
  [ "$status" -eq 1 ]
  [[ $output == *"WAIT_TIMEOUT must be a positive integer"* ]]
}
