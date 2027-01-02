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
    'DATABASE_URL=postgres://app:$ecret@db/app' 'DATABASE_URL=redis://:geheim@db' \
    'DATABASE_URL=postgres://app:x#geheim@db/app'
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
    '    environment: {PORT: 80, DB_PASSWORD: "geheim"}' \
    '    environment: ["PASSWORD=geheim"]' '    environment: {SECRET: geheim}' \
    '    environment: {"DB_PASSWORD":/geheim}' '    environment: {"A": b, "DB_PASSWORD":/geheim}' \
    '    environment: [TOKEN=geheim]' '    environment: {PORT: 80, KEY: geheim}'
  refuses secret-on-next-line docker-compose.yml \
    $'      DB_PASSWORD:\n        geheim' $'      DB_PASSWORD: # x\n        "geheim: 1"' \
    $'      DB_PASSWORD:\n        -geheim' $'      DB_PASSWORD:\n        /geheim' \
    $'      DB_PASSWORD:\n        "true geheim"' $'      DB_PASSWORD_FILE:\n        geheim'
  refuses password-in-command docker-compose.yml \
    $'      - --requirepass\n      - geheim' $'      - "--requirepass"\n      - "geheim"' \
    $'      redis-server --requirepass\n      geheim' $'      "--requirepass",\n      "geheim"]'
  refuses password-in-command docker-compose.yml \
    '    command: app --api-key geheim' '    command: app --credential=geheim'
  refuses password-in-short-option docker-compose.yml \
    '      test: mysqladmin ping -u root -pgeheim' '      test: mysqladmin -pgeheim ping' \
    '      test: ["CMD", "mariadb-admin", "ping", "-pgeheim"]' \
    '      test: mysqladmin ping -p"geheim"' '      test: mysqladmin ping -p"geheim, x"' \
    '      test: redis-cli -a geheim ping' \
    '      test: ["CMD", "redis-cli", "-a", "geheim", "ping"]' \
    $'        - redis-cli\n        - -a\n        - geheim\n        - ping' \
    $'        - "redis-cli"\n        - "-h"\n        - "cache"\n        - "-a"\n        - "geheim"' \
    $'        - mysqladmin\n        - ping\n        - -pgeheim' \
    $'      test: ["CMD", "redis-cli",\n        "-a",\n        "geheim"]'
  refuses password-hash .env 'USERS=admin:$apr1$abcdefgh$0123456789abcdefghijk.'
  refuses password-hash docker-compose.yml \
    '      - "traefik.http.middlewares.a.basicauth.users=admin:$$apr1$$abcdefgh$$0123456789"'
}

@test "secret check: exceptions for references do not cover values next to them" {
  refuses secret-variable .env \
    'DB_PASSWORD=${A}geheim' 'DB_PASSWORD=${A:-geheim}' 'DB_PASSWORD=${A-geheim}' \
    'DB_PASSWORD=${A:+geheim}' 'DB_PASSWORD=${A:?x} geheim' 'DB_PASSWORD=true geheim' \
    'DB_PASSWORD=...geheim' 'DB_PASSWORD_FILE=geheim'
  refuses secret-in-list docker-compose.yml '    environment: ["DB_PASSWORD=${A:-geheim}"]' \
    '    environment: ["DB_PASSWORD=geheim_FILE=/etc/x"]' \
    '    environment: ["A_FILE=/etc/x", "DB_PASSWORD=geheim"]'
  refuses secret-on-next-line docker-compose.yml $'      DB_PASSWORD:\n        ${A:-geheim}'
  refuses password-in-command docker-compose.yml \
    $'      - --requirepass\n      - ${A:-geheim}'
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
    volumes: ["app-keys:/keys", app-tokens:/tokens]
  cron:
    environment: {DB_PASSWORD: "${DB_PASSWORD}", TOKEN_FILE: /run/secrets/token}
    healthcheck:
      test: mariadb-admin ping --password=$$MARIADB_ROOT_PASSWORD
    volumes:
      - app-keys:/keys' docker-compose.yml
  try_commit "    command: [\"sh\", \"-c\", \"redis-server '--requirepass' '\${REDIS_PASSWORD}'\"]" \
    docker-compose.yml
}

@test "secret check: harmless short options and keys in a command pass" {
  try_commit '    command: app --tls-key=/certs/app.key --keyspace app
    healthcheck:
      test: mysqladmin ping --protocol=tcp -P 3306 -p$$MYSQL_ROOT_PASSWORD
  cache:
    healthcheck:
      test: ["CMD", "redis-cli", "-a", "$$REDIS_PASSWORD", "ping"]
  other:
    command: redis-cli -h cache-a ping
  multiline:
    environment:
      LINK: https://example.org?filter=owner:name@example.org
      ANCHOR: https://example.org#owner:name@example.org
    healthcheck:
      test:
        - CMD
        - redis-cli
        - -a
        - $${REDIS_PASSWORD}
        - ping
  database:
    image: mariadb
    healthcheck:
      test:
        - CMD
        - mariadb-admin
        - -p$$MARIADB_ROOT_PASSWORD
    depends_on:
      - mysql
    command: tool -pvalue
  prompt:
    command: ["mysql", "-p"]
  prompt2:
    command: ["mysql", "-p", "app"]
  prompt4:
    command: ["mysql",
      "-p",
      "app"]
  prompt3:
    command:
      - "mysqladmin"
      - "ping"
      - "-p"
  web:
    command: nginx -p /srv -a x' docker-compose.yml
}

@test "secret check: harmless lines after a name or an option pass" {
  try_commit '    environment:
      DB_PASSWORD:
      DOMAIN: example.org
      API_TOKEN:
        ${API_TOKEN}
      DB_PASSWORD_FILE:
        /run/secrets/db
      SMTP_PASSWORD_FILE: # mounted
        "/run/secrets/smtp"
      ALLOW_EMPTY_PASSWORD:
        "true"
    command:
      - redis-server
      - --requirepass
      - ${REDIS_PASSWORD}
      - --token
      - --verbose
    secrets:
      - db_password
  worker:
    environment: ["DB_PASSWORD_FILE=/etc/x", "PORT=80"]
    command: app --no-password
    ports:
      - "80:80"
  cron:
    command: ["app",
      "--no-password"
    ]
secrets:
  db_password:
    file: /srv/docker/app/secret
  app_token:
    name: app # note: value
  api_key:
    x-a#b: c
  other_key:
    "x # y": c
  spare_key:
    x y: c
volumes:
  app-keys:
  data:' docker-compose.yml
}

@test "secret check: a value counts the same on the line of its name and on the next" {
  local pair
  # name|value: no secret, accepted by the hook and by the CI scan
  for pair in 'DB_PASSWORD_FILE|/run/secrets/db' 'DB_PASSWORD_FILE|"/run/secrets/db"' \
    'ALLOW_EMPTY_PASSWORD|true' 'ALLOW_EMPTY_PASSWORD|"true"' "ALLOW_EMPTY_PASSWORD|'false'" \
    'DB_PASSWORD|${DB_PASSWORD}' \
    'DB_PASSWORD|"${DB_PASSWORD}"'; do
    echo "pair: $pair"
    try_commit "      ${pair%%|*}: ${pair#*|}" docker-compose.yml
    try_commit "      ${pair%%|*}:"$'\n'"        ${pair#*|}" docker-compose.yml
    try_commit "      ${pair%%|*}:"$'\n\n'"        # note"$'\n'"        ${pair#*|}" docker-compose.yml
    # The opening quote may stay on the line of the name.
    if [[ "$pair" == *'|"'* ]]; then
      try_commit "      ${pair%%|*}: \""$'\n'"        ${pair#*|\"}" docker-compose.yml
    fi
  done
  ci_scan
  # Both lines have to be new, so the names must not be there already.
  try_commit 'services: {}' docker-compose.yml
  # name|value: a password, refused by both
  for pair in 'DB_PASSWORD|geheim' 'DB_PASSWORD|"geheim"' "DB_PASSWORD|'geheim'" \
    'DB_PASSWORD|/geheim' 'DB_PASSWORD|"true geheim"' 'DB_PASSWORD_FILE|geheim' \
    'DB_PASSWORD_FILE|"geheim"' 'DB_PASSWORD|geheim # note: value' \
    'DB_PASSWORD|"geheim" # note: value' 'DB_PASSWORD|two geheim # note:'; do
    refuses secret-variable docker-compose.yml "      ${pair%%|*}: ${pair#*|}"
    git commit -q --no-verify -m inline
    run ci_scan
    [ "$status" -ne 0 ]
    git reset -q --hard HEAD~1
    refuses secret-on-next-line docker-compose.yml "      ${pair%%|*}:"$'\n'"        ${pair#*|}"
    refuses secret-on-next-line docker-compose.yml \
      "      ${pair%%|*}:"$'\n\n'"        # note"$'\n'"        ${pair#*|}"
    git commit -q --no-verify -m next-line
    run ci_scan
    [ "$status" -ne 0 ]
    git reset -q --hard HEAD~1
    if [[ "$pair" == *'|"'* ]]; then
      refuses secret-on-next-line docker-compose.yml \
        "      ${pair%%|*}: \""$'\n'"        ${pair#*|\"}"
      git commit -q --no-verify -m quote
      run ci_scan
      [ "$status" -ne 0 ]
      git reset -q --hard HEAD~1
    fi
  done
}

@test "secret check: an assignment in a shell command is found, a reference passes" {
  try_commit 'services: {}' docker-compose.yml
  refuses secret-in-shell-command docker-compose.yml \
    '    command: sh -c "DB_PASSWORD=geheim exec app"' \
    "    command: sh -c 'cd /; export TOKEN=geheim; app'" \
    '    command: sh -c "DB_PASSWORD=\"two geheim\" app"' \
    '    command: DB_PASSWORD=geheim app' \
    '    command: docker run -e DB_PASSWORD=geheim app' \
    '    command: sh -c "DB_PASSWORD=$${A:-geheim} app"' \
    '    command: sh -c "A_FILE=/etc/x DB_PASSWORD=geheim app"' \
    '    command: sh -c "DB_PASSWORD=geheim_FILE=/etc/x app"' \
    '    command: sh -c "DB_PASSWORD=${DB_PASSWORD} TOKEN=geheim app"' \
    '    command: sh -c "A_TOKEN=$$A_TOKEN B_TOKEN=$${B_TOKEN} TOKEN=geheim app"' \
    '    command: sh -c "cd /;DB_PASSWORD=geheim app"' \
    '    command: sh -c "cd /&&DB_PASSWORD=geheim app"' \
    '    command: sh -c "(DB_PASSWORD=geheim app)"' \
    '    command: sh -c "TOKEN=$$TOKEN;DB_PASSWORD=geheim app"'
  git commit -q --no-verify -m shell
  run ci_scan
  [ "$status" -ne 0 ]
  git reset -q --hard HEAD~1
  try_commit '    command: sh -c "DB_PASSWORD=${DB_PASSWORD} exec app"
  a:
    command: sh -c "PGPASSWORD=$$POSTGRES_PASSWORD psql; TOKEN=$${TOKEN}; app"
  b:
    command: sh -c "PGPASSWORD=$$(cat /run/secrets/db) psql"
  c:
    command: sh -c "PGPASSWORD=\"$$POSTGRES_PASSWORD\" psql"
  d:
    command: sh -c "DB_PASSWORD_FILE=/run/secrets/db ALLOW_EMPTY_PASSWORD=true app"
  e:
    command: app --set name=x tls.passthrough=true
  f:
    command: sh -c "DB_PASSWORD=${DB_PASSWORD} TOKEN=$$TOKEN app;TOKEN=$$TOKEN;app"
    environment:
      # DB_PASSWORD=...
      - DB_PASSWORD=${DB_PASSWORD:?missing} # from secrets.env' docker-compose.yml
  try_commit '  DB_PASSWORD=...' .env
  ci_scan
}

@test "secret check: escaped quotes around a reference pass, around a password not" {
  local option
  for option in 'redis-server --requirepass ' 'app --password=' 'redis-cli -a ' 'mysql -p'; do
    try_commit "    command: [\"sh\", \"-c\", \"$option"'\"$${REDIS_PASSWORD}\" --port 1"]' docker-compose.yml
    try_commit "    command: sh -c \"$option"'\"$$REDIS_PASSWORD\""' docker-compose.yml
  done
  ci_scan
  refuses password-in-command docker-compose.yml \
    '    command: sh -c "redis-server --requirepass \"geheim\""' \
    '    command: sh -c "app --password=\"$${A:-geheim}\" --port 1"'
  refuses password-in-short-option docker-compose.yml \
    '    command: sh -c "redis-cli -a \"geheim\" ping"' \
    '    command: sh -c "mysql -p\"$${A}geheim\""'
}

@test "secret check: references for the shell in the container pass, passwords with two dollar signs do not" {
  try_commit '    command: ["sh", "-c", "exec app redis://:$${REDIS_PASSWORD}@cache"]
    environment: ["DB_PASSWORD=$${X}", "API_TOKEN=$${Y}"]
  job:
    command: |
      export DB_PASSWORD=$${MYSQL_PASSWORD}
    environment:
      API_TOKEN:
        $${API_TOKEN}' docker-compose.yml
  refuses secret-variable docker-compose.yml \
    '      DB_PASSWORD: $$ecret123' '      DB_PASSWORD: $$ECRET123' '      DB_PASSWORD: $${X:-geheim}'
  refuses password-in-url docker-compose.yml \
    '    command: app redis://:$${X:-geheim}@cache' '    command: app redis://:$${X}geheim@cache'
  refuses password-in-short-option docker-compose.yml \
    $'    command: ["mysql",\n      "-pgeheim"]'
}

@test "secret check: GITLEAKS_CONFIG does not replace the rules in the hook" {
  printf '[extend]\nuseDefault = true\n' >"$T/other.toml"
  GITLEAKS_CONFIG="$T/other.toml" run try_commit 'DB_PASSWORD=sommer2019'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Rule: secret-variable"* ]]
  GITLEAKS_CONFIG_TOML="$(cat "$T/other.toml")" run try_commit 'DB_PASSWORD=sommer2019'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Rule: secret-variable"* ]]
}

@test "secret check: a byte order mark does not hide the first line" {
  refuses secret-variable .env $'\xEF\xBB\xBFDB_PASSWORD=geheim'
  refuses secret-on-next-line docker-compose.yml $'\xEF\xBB\xBFDB_PASSWORD:\n  geheim'
}

@test "secret check: the hook finds passwords when git colors its output" {
  local name
  for name in color.ui color.diff; do
    git config "$name" always
    refuses secret-variable .env 'DB_PASSWORD=geheim'
    git config --unset "$name"
    run git -c "$name=always" commit -qm test
    [ "$status" -ne 0 ]
    [[ "$output" == *"Rule: secret-variable"* ]]
  done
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
