#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests of the fake docker itself, so the other tests can rely on it.

load test_helper

compose() {
  docker compose -f "$STACK_ROOT/$1/container.conf/docker-compose.yml" \
    -f "$STACK_ROOT/$1/container.conf/production.yml" "${@:2}"
}

@test "a call succeeds by default and is logged with its stack" {
  run compose app config -q
  [ "$status" -eq 0 ]
  [ "$(cat "$DOCKER_LOG")" = "app compose -f $STACK_ROOT/app/container.conf/docker-compose.yml -f $STACK_ROOT/app/container.conf/production.yml config -q" ]
}

@test "a scripted failure hits only that stack and subcommand" {
  docker_script app pull 1
  run compose app pull
  [ "$status" -eq 1 ]
  [[ $output == *"app pull failed (1)"* ]]
  run compose other pull
  [ "$status" -eq 0 ]
  run compose app up -d
  [ "$status" -eq 0 ]
}

@test "a script for all stacks applies to every stack" {
  docker_script '*' up 3
  run compose app up -d
  [ "$status" -eq 3 ]
  run compose other up -d
  [ "$status" -eq 3 ]
}

@test "a per-stack script wins over the script for all stacks" {
  docker_script '*' up 3
  docker_script app up 0
  run compose app up -d
  [ "$status" -eq 0 ]
}

@test "each call consumes one code and the last one repeats" {
  docker_script app up 1 0
  run compose app up -d
  [ "$status" -eq 1 ]
  run compose app up -d
  [ "$status" -eq 0 ]
  run compose app up -d
  [ "$status" -eq 0 ]
}

@test "the stack falls back to the current directory name" {
  mkdir -p "$T/somestack"
  cd "$T/somestack"
  docker_script somestack down 1
  run docker compose down
  cd "$BATS_TEST_DIRNAME"
  [ "$status" -eq 1 ]
  [ "$(cat "$DOCKER_LOG")" = "somestack compose down" ]
}

@test "compose ps prints the scripted container ids" {
  printf '%s\n' c1 c2 >"$DOCKER_MOCK_DIR/app.ps.out"
  run compose app ps -q
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'c1\nc2')" ]
}

@test "anything but docker compose fails loudly and is logged" {
  run docker run --rm alpine
  [ "$status" -eq 99 ]
  [[ $output == *"unsupported"* ]]
  grep -q 'run --rm alpine' "$DOCKER_LOG"
}

@test "the mock is found before any real docker" {
  [ "$(command -v docker)" = "$BATS_TEST_DIRNAME/mocks/docker" ]
}

@test "an unknown option before the subcommand fails loudly" {
  run docker compose --profile other up -d
  [ "$status" -eq 99 ]
  [[ $output == *"unsupported option --profile"* ]]
  run docker compose --project-directory
  [ "$status" -eq 99 ]
  run docker compose -f
  [ "$status" -eq 99 ]
}

@test "relative -f paths give the same stack as absolute ones" {
  mkdir -p "$T/srv/app/container.conf"
  docker_script app up 7
  cd "$T/srv/app"
  run docker compose -f container.conf/docker-compose.yml -f container.conf/production.yml up -d
  [ "$status" -eq 7 ]
  run docker compose -f ./container.conf/docker-compose.yml up -d
  [ "$status" -eq 7 ]
  run docker compose -f ../app/container.conf/docker-compose.yml up -d
  [ "$status" -eq 7 ]
  cd "$T/srv/app/container.conf"
  run docker compose -f docker-compose.yml up -d
  [ "$status" -eq 7 ]
  cd "$BATS_TEST_DIRNAME"
  # (a plain "! grep" would not do: errexit ignores a negated command)
  [ -s "$DOCKER_LOG" ]
  [ "$(grep -c '^container.conf ' "$DOCKER_LOG")" -eq 0 ]
  [ "$(grep -c '^\. ' "$DOCKER_LOG")" -eq 0 ]
}

@test "a malformed -f call is logged too" {
  run docker compose -f
  [ "$status" -eq 99 ]
  grep -q 'compose -f' "$DOCKER_LOG"
}

@test "a script with something other than an exit code fails loudly" {
  docker_script app up oops
  run compose app up -d
  [ "$status" -eq 99 ]
  [[ $output == *"bad exit code 'oops'"* ]]
  docker_script app up 256
  run compose app up -d
  [ "$status" -eq 99 ]
  docker_script app up ""
  run compose app up -d
  [ "$status" -eq 99 ]
}

@test "exit codes with leading zeros are decimal, not octal" {
  docker_script app up 08
  run compose app up -d
  [ "$status" -eq 8 ]
  [[ $output != *"value too great"* ]]
  docker_script app up 010
  run compose app up -d
  [ "$status" -eq 10 ]
  docker_script app up 000
  run compose app up -d
  [ "$status" -eq 0 ]
  docker_script app up 0256
  run compose app up -d
  [ "$status" -eq 99 ]
  docker_script app up 99999999999999999999
  run compose app up -d
  [ "$status" -eq 99 ]
}

@test "docker ps without compose is stack -" {
  echo "app /srv/docker/app" >"$DOCKER_MOCK_DIR/-.ps.out"
  run docker ps -a
  [ "$status" -eq 0 ]
  [ "$output" = "app /srv/docker/app" ]
  grep -qx -- '- ps -a' "$DOCKER_LOG"
}
