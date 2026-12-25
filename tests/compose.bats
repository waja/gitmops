#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# "gitmops run" with the "config" of the real docker compose, for what depends on
# how compose reads variables. No daemon is needed: pull, down and up only pretend
# to work and are logged. Skipped without docker compose, unless
# MOPSTEST_COMPOSE_VERSION is set (as in CI): then exactly that version must be there.

load test_helper

setup_file() {
  local d version=""
  while IFS= read -r d; do
    if [[ $d != "$BATS_TEST_DIRNAME/mocks" && -x $d/docker ]] && version=$("$d/docker" compose version --short); then
      export REAL_DOCKER=$d/docker
      break
    fi
  done < <(tr : '\n' <<<"$PATH")
  echo "# docker compose: ${version:-none}" >&3
  if [[ -n ${MOPSTEST_COMPOSE_VERSION:-} && $version != "$MOPSTEST_COMPOSE_VERSION" ]]; then
    echo "expected docker compose $MOPSTEST_COMPOSE_VERSION, found ${version:-none}" >&2
    return 1
  fi
}

# app: a stack with ${DB_PASSWORD} and ${DB_USER}, its files on the host in $D
app_stack() {
  [ -n "${REAL_DOCKER:-}" ] || skip "needs docker compose"
  mkdir "$T/bin"
  cat >"$T/bin/docker" <<FAKE
#!/usr/bin/env bash
# no containers on this host
[[ \$1 != ps && \$1 != volume ]] || exit 0
[[ \$1 != context ]] || { echo unix:///var/run/docker.sock; exit 0; }
for a; do
  if [[ \$a == pull || \$a == down || \$a == up ]]; then
    echo "\$a" >>"$DOCKER_LOG"
    exit 0
  fi
done
exec "$REAL_DOCKER" "\$@" 2> >(sed "${REWORD:-}" >&2)
FAKE
  chmod +x "$T/bin/docker"
  export PATH="$T/bin:$PATH"
  D=$STACK_ROOT/app
  mkdir -p "$D"
  add_stack app 'services: {a: {image: "app:1", environment: {P: "${DB_PASSWORD}", U: "${DB_USER}"}}}'
  echo "${1:-DB_USER=app}" >"$WORK/hosts/host01/app/container.conf/.env"
  commit_push init
}

# refused REGEX: the run stops before anything is restarted, says REGEX, and shows no secret
refused() {
  local re="stack app: invalid: nothing restarted: variable not set: $1"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output =~ $re ]]
  [ ! -s "$DOCKER_LOG" ]
  [[ $output != *hunter* ]]
  run grep -r hunter "$LOGGER_LOG" "$STATE_DIR/state"
  [ "$status" -eq 1 ]
}

# compose warns in no fixed order
BOTH="(DB_PASSWORD DB_USER|DB_USER DB_PASSWORD);"

# password: what compose fills in for ${DB_PASSWORD} with the deployed files
password() {
  "$REAL_DOCKER" compose --project-directory "$D" -f "$D/container.conf/docker-compose.yml" \
    --env-file "$D/.env" --env-file "$D/secrets.env" config --format json |
    jq -r '.services.a.environment.P' | sed 's/\$\$/$/g'
}

@test "real compose: one and several missing variables are refused and named" {
  app_stack
  refused "DB_PASSWORD;"
  : >"$WORK/hosts/host01/app/container.conf/.env"
  commit_push "empty .env"
  refused "$BOTH"
}

@test "real compose: a variable from secrets.env is deployed" {
  app_stack
  echo "DB_PASSWORD=hunter2" >"$D/secrets.env"
  run gm run
  [ "$status" -eq 0 ]
  [ "$(paste -sd' ' "$DOCKER_LOG")" = "pull down up" ]
  [ "$(password)" = hunter2 ]
}

@test "real compose: NAME= counts as set, in .env and in secrets.env" {
  app_stack "DB_USER="
  echo "DB_PASSWORD=" >"$D/secrets.env"
  gm run
  [ "$(paste -sd' ' "$DOCKER_LOG")" = "pull down up" ]
}

@test "real compose: variables of the caller neither replace nor hide those of the stack" {
  app_stack
  # the check of the warning uses the last two names
  export DB_PASSWORD="" DB_USER=caller GITMOPS_CHECK_ENV=x GITMOPS_CHECK_YAML=x
  refused "DB_PASSWORD;"
  echo "DB_PASSWORD=hunter2" >"$D/secrets.env"
  # what compose makes of it, with the environment that gitmops leaves
  sed -i 's/^for a; do/env >>"${0%\/*}\/seen"\n&/' "$T/bin/docker"
  gm run
  [ "$(paste -sd' ' "$DOCKER_LOG")" = "pull down up" ]
  run grep -E '^(DB_|GITMOPS_)' "$T/bin/seen"
  [ "$status" -eq 1 ]
}

@test "real compose: a dollar sign in a secret works in single quotes, without them it is refused" {
  app_stack
  for line in 'DB_PASSWORD=ab$hunter' 'DB_PASSWORD="ab$hunter"' 'DB_PASSWORD=ab${hunter}cd'; do
    echo "$line" >"$D/secrets.env"
    refused "\(name not shown"
  done
  echo "DB_PASSWORD='ab\$hunter'" >"$D/secrets.env"
  gm run
  [ "$(paste -sd' ' "$DOCKER_LOG")" = "pull down up" ]
  [ "$(password)" = 'ab$hunter' ]
}

@test "real compose: names from the YAML files are shown, others are not, also together" {
  app_stack
  echo 'OTHER=ab$hunter' >"$D/secrets.env"
  refused "DB_PASSWORD;"
}

@test "real compose: .env cannot use a value of secrets.env, that is refused" {
  app_stack 'DB_USER=app:${DB_PASSWORD}'
  echo "DB_PASSWORD=hunter2" >"$D/secrets.env"
  refused "DB_PASSWORD;"
}

@test "real compose: settings in .env do not hide the warning" {
  for setting in COMPOSE_PROGRESS=json COMPOSE_PROGRESS=quiet COMPOSE_ANSI=always; do
    rm -rf "${T:?}/bin" "${T:?}/state"
    app_stack "$setting"
    refused "$BOTH"
  done
}

@test "real compose: nothing is deployed once the wording of the warning changes" {
  REWORD='s/is not set/is undefined/' app_stack
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"does not warn about unset variables in the known way, deploying nothing"* ]]
  [ ! -s "$DOCKER_LOG" ]
  [ ! -e "$D/container.conf" ]
}

@test "real compose: a moved stack waits, with the volumes and paths compose resolves" {
  app_stack "VOL=x"
  mkdir -p "$WORK/hosts/host02"
  git -C "$WORK" mv hosts/host01/app hosts/host02/app
  add_stack other 'services: {a: {image: "o:1"}}'
  # shellcheck disable=SC2016 # for compose
  echo 'services: {a: {image: "app:1", volumes: ["vol:/data", "./data/${VOL}:/d", "./container.conf/x:/x"]}}
volumes: {vol: {name: "v_${VOL:-default}"}}' >"$WORK/hosts/host02/app/container.conf/docker-compose.yml"
  commit_push "app on host02"
  gm run
  : >"$DOCKER_LOG"
  git -C "$WORK" mv hosts/host02/app hosts/host01/app
  commit_push "move it"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"moved here from host host02, but this data is missing: bind mount of service a ($D/data/x on /d), volume vol of service a (v_x on /data);"* ]]
  [ "$(cat "$DOCKER_LOG")" = pull ]
}
