#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later

load test_helper

@test "--help prints usage, exits 0 and creates nothing" {
  run gm --help
  [ "$status" -eq 0 ]
  [[ $output == *"Your stacks, swept into shape."* ]]
  [ ! -e "$STATE_DIR" ]
}

@test "unknown command exits 2" {
  run gm frobnicate
  [ "$status" -eq 2 ]
}

@test "missing explicit config file is an error" {
  run "$BATS_TEST_DIRNAME/../bin/gitmops" -c "$T/nope.conf" status
  [ "$status" -eq 1 ]
}

@test "dry-run without local clone fails and creates nothing" {
  run gm dry-run
  [ "$status" -eq 1 ]
  [ ! -e "$STATE_DIR" ]
}

@test "adopt records stacks present on the host and skips absent ones" {
  add_stack app
  add_stack other
  commit_push init
  host_has app
  run gm adopt
  [ "$status" -eq 0 ]
  [ "$(jq -r .status "$STATE_DIR/state/app.json")" = ok ]
  [ "$(jq -r .tree "$STATE_DIR/state/app.json")" = "$(git -C "$WORK" rev-parse HEAD:hosts/host01/app)" ]
  [ ! -e "$STATE_DIR/state/other.json" ]
}

@test "adopt leaves the stack directory untouched" {
  add_stack app
  commit_push init
  host_has app
  echo secret >"$STACK_ROOT/app/secrets.env"
  before=$(find "$STACK_ROOT" -printf '%p %s %T@\n' | sort)
  gm adopt
  after=$(find "$STACK_ROOT" -printf '%p %s %T@\n' | sort)
  [ "$before" = "$after" ]
}

@test "run is a no-op when nothing changed" {
  add_stack app
  commit_push init
  host_has app
  gm adopt
  run gm run
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "only the changed stack is planned" {
  add_stack app
  add_stack db
  commit_push init
  host_has app
  host_has db
  gm adopt
  add_stack app v2
  commit_push "change app"
  git -C "$STATE_DIR/repo" pull -q
  run gm dry-run
  [[ $output == *"app: would deploy (changed)"* ]]
  [[ $output == *"db: unchanged"* ]]
}

@test "new stacks are planned in priority order, then alphabetical" {
  for s in zeta alpha watchtower traefik; do add_stack "$s"; done
  commit_push init
  gm adopt
  run gm dry-run
  names=$(echo "$output" | grep 'would deploy (new)' | cut -d: -f1 | paste -sd' ')
  [ "$names" = "traefik watchtower alpha zeta" ]
}

@test "missing priority stack is skipped without error" {
  add_stack alpha
  commit_push init
  gm adopt
  run gm dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"alpha: would deploy (new)"* ]]
}

@test "removed stack becomes orphan and is left alone" {
  add_stack app
  add_stack gone
  commit_push init
  host_has app
  host_has gone
  gm adopt
  git -C "$WORK" rm -rq hosts/host01/gone
  commit_push "remove gone"
  run gm run
  [ "$status" -eq 0 ]
  [ "$(jq -r .status "$STATE_DIR/state/gone.json")" = orphan ]
  [ -d "$STACK_ROOT/gone/data" ]
  run gm dry-run
  [[ $output == *"gone: orphan"* ]]
}

@test "unreachable remote gives fetch_failed and keeps stack state" {
  add_stack app
  commit_push init
  host_has app
  gm adopt
  before=$(cat "$STATE_DIR/state/app.json")
  rm -rf "$ORIGIN"
  run gm run
  [ "$status" -eq 1 ]
  [ "$(jq -r .status "$STATE_DIR/state/_repo.json")" = fetch_failed ]
  [ "$(cat "$STATE_DIR/state/app.json")" = "$before" ]
}

@test "diverged local clone is not merged" {
  add_stack app
  commit_push init
  gm adopt
  git -C "$STATE_DIR/repo" -c user.name=x -c user.email=x@example.org commit -q --allow-empty -m local
  add_stack app v2
  commit_push "remote change"
  run gm run
  [ "$status" -eq 1 ]
  [ "$(jq -r .status "$STATE_DIR/state/_repo.json")" = fetch_failed ]
}

@test "a second run exits silently while the lock is held" {
  add_stack app
  commit_push init
  mkdir -p "$STATE_DIR"
  (
    flock 9
    touch "$T/lock-held"
    exec sleep 5
  ) 9>"$STATE_DIR/gitmops.lock" &
  holder=$!
  for _ in $(seq 100); do
    [ -e "$T/lock-held" ] && break
    sleep 0.05
  done
  [ -e "$T/lock-held" ]
  run gm run
  kill "$holder"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$STATE_DIR/repo" ]
}

@test "dry-run and status change nothing" {
  add_stack app
  commit_push init
  host_has app
  gm adopt
  add_stack app v2
  commit_push change
  gm run || true
  before=$(snapshot)
  run gm dry-run
  [ "$status" -eq 0 ]
  run gm status
  [ "$status" -eq 0 ]
  [ "$before" = "$(snapshot)" ]
}

@test "status lists stacks with state and plan" {
  add_stack app
  commit_push init
  host_has app
  gm adopt
  run gm status
  [[ $output == *"repo: ok"* ]]
  [[ $output == *"app"*"ok"*"unchanged"* ]]
}

@test "journal lines carry the stack name" {
  add_stack app
  commit_push init
  host_has app
  gm adopt
  grep -q 'stack=app adopted' "$LOGGER_LOG"
}

@test "orphan that returns unchanged is no longer orphan" {
  add_stack app
  commit_push init
  host_has app
  gm adopt
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push "remove app"
  gm run
  [ "$(jq -r .status "$STATE_DIR/state/app.json")" = orphan ]
  add_stack app
  commit_push "bring app back"
  run gm run
  [ "$status" -eq 0 ]
  [ "$(jq -r .status "$STATE_DIR/state/app.json")" = ok ]
  run gm dry-run
  [[ $output == *"app: unchanged"* ]]
}

@test "orphan that returns changed is planned for deploy" {
  add_stack app
  commit_push init
  host_has app
  gm adopt
  git -C "$WORK" rm -rq hosts/host01/app
  commit_push "remove app"
  gm run
  add_stack app v2
  commit_push "bring app back changed"
  git -C "$STATE_DIR/repo" pull -q
  run gm dry-run
  [[ $output == *"app: would deploy (changed)"* ]]
}

@test "git errors while planning fail instead of reporting orphans" {
  add_stack app
  commit_push init
  host_has app
  gm adopt
  rm -rf "$STATE_DIR/repo/.git/objects"
  run gm dry-run
  [ "$status" -ne 0 ]
  [[ $output != *orphan* ]]
  run gm status
  [ "$status" -ne 0 ]
}

@test "adopt fails and writes no state when stack discovery fails" {
  add_stack app
  commit_push init
  host_has app
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/git" <<'FAKE'
#!/usr/bin/env bash
for a in "$@"; do [[ $a == ls-tree ]] && exit 128; done
exec /usr/bin/git "$@"
FAKE
  chmod +x "$T/fakebin/git"
  PATH="$T/fakebin:$PATH" run gm adopt
  [ "$status" -ne 0 ]
  [[ $output != *adopted* ]]
  [ ! -e "$STATE_DIR/state/app.json" ]
}

@test "stacks with unsafe names are ignored and logged" {
  add_stack app
  add_stack "bad name"
  add_stack "-dash"
  add_stack Upper
  add_stack .hidden
  add_stack ok-1.2_x
  commit_push init
  gm adopt
  run gm dry-run
  [[ $output == *"app: would deploy (new)"* ]]
  [[ $output == *"ok-1.2_x: would deploy (new)"* ]]
  [[ $output != *"bad name: "* && $output != *"-dash: "* && $output != *"Upper: "* && $output != *".hidden: "* ]]
  [[ $output == *"ignoring stack with invalid name"* ]]
  grep -q "ignoring stack with invalid name" "$LOGGER_LOG"
}

@test "adopt skips stacks with unsafe names" {
  add_stack app
  add_stack "bad name"
  commit_push init
  host_has app
  mkdir -p "$STACK_ROOT/bad name"
  run gm adopt
  [ "$status" -eq 0 ]
  [[ $output == *"adopted app"* ]]
  [[ $output != *"adopted bad"* ]]
  [ ! -e "$STATE_DIR/state/bad name.json" ]
}

@test "config file writable by group or others is refused" {
  chmod 664 "$T/gitmops.conf"
  run gm status
  [ "$status" -ne 0 ]
  [[ $output == *"must not be writable"* ]]
  chmod 646 "$T/gitmops.conf"
  run gm status
  [ "$status" -ne 0 ]
  [[ $output == *"must not be writable"* ]]
  chmod 600 "$T/gitmops.conf"
  run gm status
  [ "$status" -eq 0 ]
}

@test "unsafe config is not sourced" {
  chmod 666 "$T/gitmops.conf"
  echo "touch '$T/pwned'" >>"$T/gitmops.conf"
  run gm status
  [ "$status" -ne 0 ]
  [ ! -e "$T/pwned" ]
}

@test "config file owned by someone else is refused" {
  [ "$(id -u)" -eq 0 ] || skip "needs root to create a file owned by another user"
  chown 65534 "$T/gitmops.conf"
  run gm status
  [ "$status" -ne 0 ]
  [[ $output == *"must be owned by"* ]]
}

@test "missing tools are reported in one message" {
  mkdir -p "$T/minbin"
  for t in bash git flock logger hostname stat; do
    ln -s "$(command -v "$t")" "$T/minbin/$t"
  done
  PATH="$T/minbin" run gm status
  [ "$status" -ne 0 ]
  [[ $output == *"missing required tool(s): jq"* ]]
}

@test "--help works without the required tools" {
  mkdir -p "$T/minbin"
  ln -s "$(command -v bash)" "$T/minbin/bash"
  ln -s "$(command -v cat)" "$T/minbin/cat"
  PATH="$T/minbin" run gm --help
  [ "$status" -eq 0 ]
}

@test "git does not inherit the lock descriptor" {
  add_stack app
  commit_push init
  mkdir -p "$T/fakebin"
  cat >"$T/fakebin/git" <<FAKE
#!/usr/bin/env bash
if [[ -e /proc/self/fd/9 ]]; then echo open >>"$T/fd9.log"; else echo closed >>"$T/fd9.log"; fi
exec /usr/bin/git "\$@"
FAKE
  chmod +x "$T/fakebin/git"
  PATH="$T/fakebin:$PATH" run gm run
  PATH="$T/fakebin:$PATH" run gm run
  [ -s "$T/fd9.log" ]
  [ "$(grep -c open "$T/fd9.log")" -eq 0 ]
}

@test "missing stat is reported, since the config check needs it" {
  mkdir -p "$T/minbin"
  for t in bash git jq flock logger hostname; do
    ln -s "$(command -v "$t")" "$T/minbin/$t"
  done
  PATH="$T/minbin" run gm status
  [ "$status" -ne 0 ]
  [[ $output == *"missing required tool(s): stat"* ]]
}

@test "a failed fetch logs git's reason" {
  add_stack app
  commit_push init
  gm adopt
  rm -rf "$ORIGIN"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"fetch or fast-forward failed:"*"fatal"* ]]
  grep -q "status=fetch_failed: .*fatal" "$LOGGER_LOG"
}

@test "a failed clone logs git's reason and hides credentials in the URL" {
  sed -i 's#^REPO_URL=.*#REPO_URL="http://user:s3cretpw@127.0.0.1:1/stacks.git"#' "$T/gitmops.conf"
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"clone of http://***@127.0.0.1:1/stacks.git failed:"* ]]
  grep -q "status=fetch_failed: " "$LOGGER_LOG"
  [[ $output != *s3cretpw* ]]
  [ -s "$LOGGER_LOG" ]
  [ "$(grep -c s3cretpw "$LOGGER_LOG")" -eq 0 ]
}

@test "redaction hides credentials in every URL of a message" {
  out=$(bash -c 'source <(sed -n "/^redact() {/,/^}/p" "$1"); printf "%s\n" "a https://u:p@h/x and ssh://git:t0k@h2/y" | redact' _ "$BATS_TEST_DIRNAME/../bin/gitmops")
  [ "$out" = "a https://***@h/x and ssh://***@h2/y" ]
}

@test "install.sh installs into DESTDIR, keeps an existing config and enables nothing" {
  d="$T/dest"
  DESTDIR="$d" run "$BATS_TEST_DIRNAME/../install.sh"
  [ "$status" -eq 0 ]
  [ -x "$d/usr/local/bin/gitmops" ]
  [ -f "$d/etc/systemd/system/gitmops.service" ]
  [ -f "$d/etc/systemd/system/gitmops.timer" ]
  [ -f "$d/etc/gitmops/gitmops.conf.example" ]
  [ "$(stat -c %a "$d/etc/gitmops")" = 750 ]
  [ "$(stat -c %a "$d/etc/gitmops/secrets.example")" = 600 ]
  [ ! -e "$d/etc/gitmops/gitmops.conf" ]
  # no unit is enabled: no *.wants directories are created
  [ -z "$(find "$d/etc/systemd/system" -name '*.wants')" ]
  # the installed script works
  run "$d/usr/local/bin/gitmops" --help
  [ "$status" -eq 0 ]
  # a second run keeps the admin's config
  echo keep >"$d/etc/gitmops/gitmops.conf"
  DESTDIR="$d" run "$BATS_TEST_DIRNAME/../install.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$d/etc/gitmops/gitmops.conf")" = keep ]
}

# shellcheck disable=SC2030 # every test has its own status
@test "install.sh installs the writable paths once and keeps the admin's" {
  d="$T/dest"
  paths="$d/etc/systemd/system/gitmops.service.d/10-paths.conf"
  DESTDIR="$d" run "$BATS_TEST_DIRNAME/../install.sh"
  [ "$status" -eq 0 ]
  cmp "$BATS_TEST_DIRNAME/../systemd/gitmops.service.d/10-paths.conf" "$paths"
  [ "$(stat -c %a "$paths")" = 644 ]
  echo keep >"$paths"
  DESTDIR="$d" run "$BATS_TEST_DIRNAME/../install.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$paths")" = keep ]
}

# install_with LINE...: runs install.sh over an existing gitmops.conf and 10-paths.conf.
# Both must stay as they are.
install_with() {
  local d="$T/dest"
  local conf="$d/etc/gitmops/gitmops.conf" paths="$d/etc/systemd/system/gitmops.service.d/10-paths.conf"
  mkdir -p "${conf%/*}" "${paths%/*}"
  printf '%s\n' "$@" >"$conf"
  printf '%s\n' '[Service]' 'ReadWritePaths=/data' >"$paths"
  cp "$conf" "$T/conf.before"
  cp "$paths" "$T/paths.before"
  DESTDIR="$d" run "$BATS_TEST_DIRNAME/../install.sh"
  # shellcheck disable=SC2031 # the caller's own test sets it
  [ "$status" -eq 0 ]
  cmp "$conf" "$T/conf.before"
  cmp "$paths" "$T/paths.before"
}

@test "install.sh does not warn about default and other permanent paths" {
  DESTDIR="$T/new" run "$BATS_TEST_DIRNAME/../install.sh"
  [ "$status" -eq 0 ]
  [[ $output != *WARNING* ]]
  # The hint for paths that install.sh cannot see is always there.
  [[ $output == *docs/temporary-paths.md* ]]

  install_with "$(cat "$BATS_TEST_DIRNAME/../etc/gitmops.conf.example")"
  [[ $output != *WARNING* ]]
  install_with 'STATE_DIR=/data/gitmops' 'REPO_DIR="/data/tmp/repo"' "STACK_ROOT='/srv/stacks'"
  [[ $output != *WARNING* ]]
  install_with 'STATE_DIR=/tmpfiles/gitmops' 'STACK_ROOT=/var/tmpdata' '#STATE_DIR=/tmp/old' \
    'OTHER_DIR=/tmp/other' 'MY_STATE_DIR=/tmp/x'
  [[ $output != *WARNING* ]]
}

@test "install.sh warns about paths below /tmp and /var/tmp" {
  local line
  for line in 'STATE_DIR=/tmp/gitmops' 'REPO_DIR="/var/tmp/repo"' "STACK_ROOT='/tmp'" \
    '  export STATE_DIR=/var/tmp/state # comment' 'STACK_ROOT=/tmp;'; do
    install_with 'REPO_URL=x' "$line"
    echo "$line: $output"
    [[ $line =~ (STATE_DIR|REPO_DIR|STACK_ROOT) ]]
    [[ $output == *"WARNING: gitmops.conf has a path below /tmp or /var/tmp: ${BASH_REMATCH[1]}"$'\n'* ]]
  done
  # A failed search does not make the installation fail.
  printf '#!/bin/sh\nexit 1\n' >"$T/mocks/sed"
  chmod +x "$T/mocks/sed"
  install_with 'STATE_DIR=/tmp/a'
  rm "$T/mocks/sed"
  install_with 'STATE_DIR=/tmp/a' 'REPO_DIR=/srv/repo' 'STACK_ROOT=/var/tmp/b'
  [[ $output == *"/var/tmp: STACK_ROOT STATE_DIR"$'\n'* ]]
}

@test "install.sh does not run gitmops.conf" {
  install_with "touch '$T/ran'" "STATE_DIR=/tmp/\$(touch '$T/ran')" 'exit 3'
  [[ $output == *WARNING*STATE_DIR* ]]
  [ ! -e "$T/ran" ]
}

# What systemd makes of these files is tested in systemd.bats.
@test "gitmops.service is read-only, only 10-paths.conf allows the default paths" {
  units="$BATS_TEST_DIRNAME/../systemd"
  settings='^(ReadWritePaths|BindPaths|[A-Z][a-z]+Directory|Protect|Private|CapabilityBoundingSet)'
  # Every write permission and restriction, so that no line is added, changed or
  # lost unnoticed.
  run grep -E "$settings" "$units/gitmops.service"
  [ "$status" -eq 0 ]
  [ "$output" = 'ProtectSystem=strict
ProtectHome=read-only
PrivateTmp=yes
CapabilityBoundingSet=~CAP_SYS_ADMIN' ]
  run grep -vE '^(#|$)' "$units/gitmops.service.d/10-paths.conf"
  [ "$output" = '[Service]
StateDirectory=gitmops
StateDirectoryMode=0711
ReadWritePaths=-/srv/docker' ]
  # No other drop-in is shipped, and these are the paths of the example config.
  [ "$(ls "$units/gitmops.service.d")" = 10-paths.conf ]
  conf="$BATS_TEST_DIRNAME/../etc/gitmops.conf.example"
  grep -qx 'STATE_DIR="/var/lib/gitmops"' "$conf"
  grep -qx 'REPO_DIR="/var/lib/gitmops/repo"' "$conf"
  grep -qx 'STACK_ROOT="/srv/docker"' "$conf"
}

@test "SECURITY.md describes /root/.docker as an optional drop-in for build:" {
  doc="$BATS_TEST_DIRNAME/../SECURITY.md"
  # The list item about /root/.docker, up to the next one.
  item=$(awk '/^- /{p = /\/root\/\.docker/} /^#/{p = 0} p' "$doc")
  [[ "$item" == *$'`build:`'* ]]
  [[ "$item" == *'systemctl edit gitmops.service'* ]]
  [[ "$item" == *$'[Service]\n  ReadWritePaths=/root/.docker\n'* ]]
  [[ "$item" == *'runs as root'* ]]
  # It is mentioned nowhere else, for example as writable by default.
  [ "$(grep -cF /root/.docker "$doc")" -eq "$(grep -cF /root/.docker <<<"$item")" ]
}
