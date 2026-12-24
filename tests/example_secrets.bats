#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# The secret check of the example stacks repository, with a real gitleaks.
# All values are made up.
load test_helper

EXAMPLE="$BATS_TEST_DIRNAME/fixtures/stacks-repo"

# Replaces the setup of test_helper, its teardown removes T.
setup() {
  unset T
  command -v gitleaks >/dev/null || skip "gitleaks is not installed"
  mopstest_root /tmp/mopstest
  T=$(mktemp -d -p /tmp/mopstest)
  WORK="$T/work"
  mkdir "$WORK"
  cp -r "$EXAMPLE/." "$WORK/"
  cd "$WORK"
  git init -q
  git config user.name test
  git config user.email user@example.org
  git config core.hooksPath .githooks
  STACK=hosts/host01/app/container.conf
  mkdir -p "$STACK"
}

# try_commit <text> [<file>]: commit a stack that has only this file
try_commit() {
  rm -rf "$STACK"
  mkdir -p "$STACK"
  printf '%s\n' "$1" >"$STACK/${2:-.env}"
  git add -A
  git commit -qm test
}

# refuses <rule> <file> <line>...: the hook stops each line because of this rule,
# names the place and prints nothing of the line
refuses() {
  local rule=$1 file=$2 line
  shift 2
  for line in "$@"; do
    echo "line: $line"
    run try_commit "$line" "$file"
    [ "$status" -ne 0 ]
    [[ "$output" == *"$STACK/$file:1: "* ]]
    [[ "$output" == *"Rule: $rule"* ]]
    [[ "$output" != *"$line"* && "$output" != *"${line#*[=:]}"* ]]
    [[ "$output" != *geheim* ]]
  done
}

# The command from the workflow, so that the test follows changes there.
ci_scan() {
  bash -c "$(sed -n 's/^ *run: \(gitleaks git .*\)/\1/p' .github/workflows/check.yml)"
}

@test "secret check: the example itself passes the hook and the CI scan" {
  git add -A
  git commit -qm example
  ci_scan
}

@test "secret check: the hook refuses passwords and does not print them" {
  refuses secret-variable .env \
    'MYSQL_PASSWORD=sommer2019' 'REDIS_PASS=geheim' 'ADMIN_PW=123456' 'DBPW=geheim' \
    'SMTP_PASSWORD="two words"' "DB_PASSWORD='\$dollar'" 'API_KEY=abc' \
    'DB_PASSWORD=truelove1' 'DB_PASSWORD=aaaaaa' 'DB_PASSWORD=$ecret' \
    'DB_PASSWORD=/etc/geheim' 'DB_PASSWORD=#geheim' 'DB_PASSWORD="#geheim"' \
    "DB_PASSWORD=\"'geheim\"" '#DB_PASSWORD=geheim' '# DB_PASSWORD=geheim'
  refuses secret-variable docker-compose.yml \
    '      DB_PASSWORD: herbst77' '      - DB_PASSWORD=herbst77'
  refuses password-in-url .env \
    'DATABASE_URL=postgres://app:winter12@db/app' 'DATABASE_URL=postgres://app:aaaa@db/app' \
    'DATABASE_URL=postgres://app:$ecret@db/app' 'DATABASE_URL=redis://:geheim@db'
  refuses password-in-command docker-compose.yml \
    '    command: redis-server --requirepass herbst77' \
    '    command: ["redis-server", "--requirepass", "herbst77"]' \
    '    command: ["app", "--password", "]geheim"]' \
    '    command: app --password=/geheim' \
    "    command: [\"sh\", \"-c\", \"redis-server '--requirepass' 'geheim'\"]"
  refuses secret-in-list docker-compose.yml \
    '    environment: ["DB_PASSWORD=geheim"]' \
    '    environment: ["PORT=8080", "DB_PASSWORD=geheim"]' \
    "    environment: [PORT=8080, 'DB_PASSWORD=geheim', DOMAIN=example.org]" \
    '    environment: {DB_PASSWORD: geheim}' \
    '    environment: {PORT: 80, DB_PASSWORD: "geheim"}'
  refuses password-hash .env 'USERS=admin:$apr1$abcdefgh$0123456789abcdefghijk.'
  refuses password-hash docker-compose.yml \
    '      - "traefik.http.middlewares.a.basicauth.users=admin:$$apr1$$abcdefgh$$0123456789"'
}

@test "secret check: exceptions for references do not cover values next to them" {
  refuses secret-variable .env \
    'DB_PASSWORD=${A}geheim' 'DB_PASSWORD=${A:-geheim}' 'DB_PASSWORD=${A-geheim}' \
    'DB_PASSWORD=${A:+geheim}' 'DB_PASSWORD=${A:?x} geheim' 'DB_PASSWORD=true geheim' \
    'DB_PASSWORD=...geheim' 'DB_PASSWORD_FILE=geheim'
  refuses secret-in-list docker-compose.yml '    environment: ["DB_PASSWORD=${A:-geheim}"]'
  refuses password-in-url .env 'DATABASE_URL=postgres://app:${A:-geheim}@db/app'
  refuses password-in-command docker-compose.yml '    command: app --password=${A:-geheim}'
}

@test "secret check: several secrets in one line are all kept out of the output" {
  refuses password-in-command docker-compose.yml \
    '    command: app --password=geheim1 --token=geheim2' \
    '    command: app --password "geheim1 geheim2"'
  refuses secret-variable .env 'DB_PASSWORD=geheim1 --token=geheim2'
  refuses password-in-url .env 'URLS=redis://:geheim1@a,redis://:geheim2@b'
}

@test "secret check: the hook refuses secrets.env and private keys" {
  run try_commit 'A=b' secrets.env
  [ "$status" -ne 0 ]
  [[ "$output" == *secrets-env* ]]
  # Assembled here, so that no scanner takes this file for a leaked key.
  run try_commit "$(printf -- '-----%s PRIVATE KEY-----\n' BEGIN)
$(printf 'fake%.0s' {1..30})
$(printf -- '-----%s PRIVATE KEY-----\n' END)" id_test
  [ "$status" -ne 0 ]
  [[ "$output" == *private-key* ]]
}

@test "secret check: harmless lines pass" {
  try_commit 'DOMAIN=app.example.org
MYSQL_USER=app
MYSQL_PASSWORD=
DATABASE_URL=postgres://app:${DB_PASSWORD}@db/app
# Secrets are in secrets.env
TOKEN_LIFETIME=3600 # gitleaks:allow'
  try_commit '    environment:
      DB_PASSWORD: ${DB_PASSWORD}
      API_TOKEN: "${API_TOKEN:?missing}"
      OLD_PASSWORD: ${OLD_PASSWORD:-}
      SMTP_PASSWORD: ${SMTP_PASSWORD} # from secrets.env
      MAIL_PASSWORD: $MAIL_PASSWORD
      DB_PASSWORD_FILE: /run/secrets/db
    labels:
      - "traefik.tcp.routers.app.tls.passthrough=true"
    command: ["redis-server", "--requirepass", "$REDIS_PASSWORD"]
  worker:
    environment: ["DB_PASSWORD=${DB_PASSWORD}", "API_TOKEN=${API_TOKEN:?missing}"]
    volumes: ["app-keys:/keys"]
  cron:
    environment: {DB_PASSWORD: "${DB_PASSWORD}", TOKEN_FILE: /run/secrets/token}
    healthcheck:
      test: mariadb-admin ping --password=$$MARIADB_ROOT_PASSWORD
    volumes:
      - app-keys:/keys' docker-compose.yml
  try_commit "    command: [\"sh\", \"-c\", \"redis-server '--requirepass' '\${REDIS_PASSWORD}'\"]" \
    docker-compose.yml
}

@test "secret check: the hook refuses to commit without gitleaks" {
  mkdir bin
  ln -s "$(command -v git)" "$(command -v sh)" bin/
  git add hosts
  PATH="$PWD/bin" run git commit -qm test
  [ "$status" -ne 0 ]
  [[ "$output" == *"gitleaks is not installed"* ]]
}

@test "secret check: CI finds a password that was committed past the hook and removed" {
  printf 'MYSQL_PASSWORD=sommer2019\n' >"$STACK/.env"
  git add -A
  git commit -q --no-verify -m bypass
  rm "$STACK/.env"
  git add -A
  git commit -qm removed
  run ci_scan
  [ "$status" -ne 0 ]
  [[ "$output" == *"$STACK/.env:1: "* ]]
  [[ "$output" != *sommer2019* ]]
  # The documented way out once the password has been changed.
  sed -n 's/^ *Fingerprint: *//p' <<<"$output" >.gitleaksignore
  [ -s .gitleaksignore ]
  ci_scan
}

@test "secret check: CI finds a password that was added in a merge commit" {
  git add -A
  git commit -qm base
  git branch side
  printf 'DOMAIN=a.example.org\n' >"$STACK/.env"
  git add -A
  git commit -qm ours
  git switch -q side
  mkdir -p "$STACK"
  printf 'DOMAIN=b.example.org\n' >"$STACK/.env"
  git add -A
  git commit -qm theirs
  run git merge -q -
  [ "$status" -ne 0 ]
  printf 'DOMAIN=a.example.org\nMYSQL_PASSWORD=sommer2019\n' >"$STACK/.env"
  git add -A
  git commit -q --no-verify -m merge
  run ci_scan
  [ "$status" -ne 0 ]
  [[ "$output" == *"$STACK/.env:2: "* ]]
  [[ "$output" != *sommer2019* ]]
}
