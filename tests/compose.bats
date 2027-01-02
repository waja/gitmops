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
[[ \$1 != image ]] || { echo null; exit 0; }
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

# preview [CLONE]: the volume name that the command in the README shows for the version
# in CLONE, by default the one where the commit is prepared.
preview() { preview_all "$@" | jq -r .names.vol; }

# preview_all [CLONE]: all of its output
preview_all() {
  local block
  block=$(sed -n '/^ *tmp=.*<clone>/,/gsub/p' "$BATS_TEST_DIRNAME/../README.md")
  [[ $block == *"docker compose"*"jq "* ]]
  block=${block/'<clone>'/"'${1:-$WORK}'"}
  block=${block/'<destination>/<stack>'/host01/app}
  block=${block/'<stack without dots>'/app}
  (cd "$D" && TMPDIR=$T bash -c "$block")
}

# record_up: keep what compose makes of the arguments and the environment of "up"
record_up() {
  # shellcheck disable=SC2016 # for the fake docker
  sed -i 's|^for a; do|args=(); for a; do [[ $a != up ]] \|\| { "'"$REAL_DOCKER"'" "${args[@]}" config --format json >"'"$T"'/up.json"; break; }; args+=("$a"); done\n&|' "$T/bin/docker"
}

# started_with: the volume name in the deployment itself
started_with() { jq -r .volumes.vol.name "$T/up.json"; }

@test "real compose: the volume name in the README's preview is the one that gets deployed" {
  local name in_git in_secrets expected
  app_stack "VOL=old"
  record_up
  add_stack app 'services: {a: {image: "app:1", volumes: ["vol:/data"]}}
volumes: {vol: {name: "${VOL:-default}${COMPOSE_DISABLE_ENV_FILE:-}"}}'
  commit_push volume
  gm run
  [ "$(started_with)" = old ]
  # the .env of the version before is still there each time
  while read -r in_git in_secrets expected; do
    rm -f "$WORK/hosts/host01/app/container.conf/.env" "$D/secrets.env"
    [ "$in_git" = - ] || echo "VOL=$in_git" >"$WORK/hosts/host01/app/container.conf/.env"
    [ "$in_secrets" = - ] || echo "VOL=$in_secrets" >"$D/secrets.env"
    echo "# $expected" >"$WORK/hosts/host01/app/container.conf/production.yml"
    commit_push "$expected"
    name=$(VOL=shell preview)
    [ "$name" = "$expected" ]
    rm "$T/up.json"
    VOL=shell gm run
    [ "$(started_with)" = "$expected" ]
  done <<<"- - default
git - git
- secret secret
git2 secret2 secret2
- - default"
  # gitmops' own clone still shows what was deployed when the other one has moved on
  echo "VOL=later" >"$WORK/hosts/host01/app/container.conf/.env"
  git -C "$WORK" add -A
  git -C "$WORK" commit -qm later
  [ "$(preview)" = later ]
  [ "$(preview "$STATE_DIR/repo")" = "$(started_with)" ]
}

@test "real compose: the README's preview uses a .env that is not from Git, like gitmops" {
  app_stack
  record_up
  add_stack app 'services: {a: {image: "app:1", volumes: ["vol:/data"]}}
volumes: {vol: {name: "${VOL:-default}"}}'
  rm -f "$WORK/hosts/host01/app/container.conf/.env"
  commit_push volume
  mkdir -p "$D"
  echo VOL=byhand >"$D/.env"
  for secrets in "" X=y; do
    [ -z "$secrets" ] || echo "$secrets" >"$D/secrets.env"
    echo "# $secrets" >"$WORK/hosts/host01/app/container.conf/production.yml"
    commit_push "again $secrets"
    [ "$(preview)" = byhand ]
    gm run
    [ "$(started_with)" = byhand ]
  done
}

@test "real compose: the README's preview leaves out a .env that gitmops does not deploy" {
  app_stack
  record_up
  add_stack app 'services: {a: {image: "app:1", volumes: ["vol:/data"]}}
volumes: {vol: {name: "${VOL:-default}"}}'
  echo VOL=outside >"$WORK/outside.env"
  ln -sf ../../../../outside.env "$WORK/hosts/host01/app/container.conf/.env"
  commit_push "a link out of container.conf"
  [ "$(cat "$WORK/hosts/host01/app/container.conf/.env")" = VOL=outside ]
  [ "$(preview)" = default ]
  gm run
  [ "$(started_with)" = default ]
  [ "$(preview "$STATE_DIR/repo")" = default ]
  # one that git ignores
  git -C "$WORK" rm -q hosts/host01/app/container.conf/.env
  echo .env >"$WORK/.gitignore"
  echo "# again" >"$WORK/hosts/host01/app/container.conf/production.yml"
  commit_push "ignored"
  echo VOL=ignored >"$WORK/hosts/host01/app/container.conf/.env"
  [ "$(preview)" = default ]
  rm "$T/up.json"
  gm run
  [ "$(started_with)" = default ]
}

@test "real compose: the README's preview shows volumes and paths, but no secrets" {
  app_stack
  add_stack app 'services: {a: {image: "app:1", environment: {P: "${DB_PASSWORD}"},
  volumes: ["vol:/data", "./da$$ta:/d", "/anon"]}}
volumes: {vol: {driver_opts: {o: "password=${DB_PASSWORD}"}}}'
  commit_push volumes
  mkdir -p "$D"
  echo "DB_PASSWORD='hunter2'" >"$D/secrets.env"
  run preview_all
  [ "$status" -eq 0 ]
  [[ $output != *hunter2* ]]
  jq -e --arg d "$D/da\$ta" '.names == {vol: "app_vol"} and
    ([.mounts.a[] | [.type, .source, .target]] | sort) ==
      ([["volume", "vol", "/data"], ["bind", $d, "/d"], ["volume", null, "/anon"]] | sort)' <<<"$output"
  # a broken file quotes nothing either
  # shellcheck disable=SC2016 # for compose
  echo 'services: {a: {image: "app:1", ports: ["${DB_PASSWORD}"]}}' >"$WORK/hosts/host01/app/container.conf/production.yml"
  git -C "$WORK" commit -qam broken
  run preview_all
  [ -z "$output" ]
}

@test "real compose: a moved stack waits, with the volumes and paths compose resolves" {
  app_stack "VOL=x"
  mkdir -p "$WORK/hosts/host02"
  git -C "$WORK" mv hosts/host01/app hosts/host02/app
  add_stack other 'services: {a: {image: "o:1"}}'
  # shellcheck disable=SC2016 # for compose
  echo 'services: {a: {image: "app:1", volumes: ["vol:/data", "./data/${VOL}:/d", "./container.conf/production.yml:/x"]}}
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

@test "real compose: a moved stack finds paths with a dollar sign, a backslash and a tab" {
  app_stack "X=x"
  mkdir -p "$WORK/hosts/host02"
  git -C "$WORK" mv hosts/host01/app hosts/host02/app
  add_stack other 'services: {a: {image: "o:1"}}'
  # shellcheck disable=SC2016 # for compose
  echo 'services: {a: {image: "app:1", volumes: [
  {type: bind, source: "./data/a$$b", target: /a}, {type: bind, source: "./data/c\\d", target: /c},
  {type: bind, source: "./data/e\tf", target: /e}]}}' >"$WORK/hosts/host02/app/container.conf/docker-compose.yml"
  commit_push "app on host02"
  gm run
  git -C "$WORK" mv hosts/host02/app hosts/host01/app
  commit_push "move it"
  run gm run
  echo "$output"
  # shown escaped
  [[ $output == *"data is missing"*'a$b'*'c\\d'*'e\tf'* ]]
  mkdir -p "$D/data/a\$b" "$D/data/c\\d" "$D/data/e"$'\t'f
  run gm run
  echo "$output"
  [[ $output == *"waiting for a confirmation"* ]]
}
