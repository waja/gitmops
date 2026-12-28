#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# What gitmops.service can really write to, asked from inside the unit. Runs the
# shipped unit files under another name, with a probe instead of gitmops.
#
# This installs units and creates directories outside /tmp, so it only runs on
# request, as root and with a running systemd (CI does that):
#   sudo MOPSTEST_SYSTEMD=1 bats tests/systemd.bats

load page_helper

UNIT=mopstest-gitmops
ETC=/etc/systemd/system
BASE=/srv/mopstest-gitmops

cleanup() {
  systemctl stop "$UNIT.service" 2>/dev/null || true
  rm -rf "$ETC/$UNIT.service" "$ETC/$UNIT.service.d" "/var/lib/$UNIT" "$BASE" \
    "/root/$UNIT" "/var/tmp/$UNIT"
  systemctl daemon-reload
}

# Never touch files or a unit that this test did not create.
unused() {
  local path
  for path in "$ETC/$UNIT.service" "$ETC/$UNIT.service.d" "/var/lib/$UNIT" "$BASE" \
    "/root/$UNIT" "/var/tmp/$UNIT"; do
    [[ ! -e $path && ! -L $path ]] || {
      echo "$path already exists, delete it first if it is left from an earlier test"
      return 1
    }
  done
  ! systemctl cat "$UNIT.service" >/dev/null 2>&1 || {
    echo "$UNIT.service already exists"
    return 1
  }
}

setup() {
  [[ -n ${MOPSTEST_SYSTEMD:-} ]] || skip "set MOPSTEST_SYSTEMD=1 to test with the systemd of this host"
  # Asked for, so a host that cannot do it is an error and not a skipped test.
  ((EUID == 0)) && [[ -d /run/systemd/system ]]
  unused
  created=1
  src="$BATS_TEST_DIRNAME/../systemd"
  paths="$ETC/$UNIT.service.d/10-paths.conf"
  mkdir -p "$ETC/$UNIT.service.d" "$BASE/docker" "$BASE/stacks" "$BASE/state" "/root/$UNIT"
  cp "$src/gitmops.service" "$ETC/$UNIT.service"
  # The same paths under a test name.
  sed -e "s|^StateDirectory=gitmops$|StateDirectory=$UNIT|" \
    -e "s|/srv/docker|$BASE/docker|" "$src/gitmops.service.d/10-paths.conf" >"$paths"
  cat >"$BASE/probe" <<'PROBE'
#!/bin/bash
# Print the directories that can be written to, also after trying to remount them.
for d in "$@"; do
  mount -o remount,bind,rw "$d" 2>/dev/null
  mount -o remount,bind,rw / 2>/dev/null
  if [[ ! -d $d ]]; then
    echo "$d missing"
  elif touch "$d/.probe" 2>/dev/null; then
    rm -f "$d/.probe"
    echo "$d"
  fi
done
PROBE
  chmod 755 "$BASE/probe"
}

teardown() {
  [[ -z ${created:-} ]] || cleanup
}

# Start the unit with the probe and set $output to the writable directories.
# Usage: writable [EXTRA_DIR]...
writable() {
  cat >"$ETC/$UNIT.service.d/99-probe.conf" <<CONF
[Service]
ExecStart=
ExecStart=$BASE/probe / /etc /usr/local/bin /var/lib /var/lib/$UNIT /srv $BASE $BASE/docker $BASE/stacks $BASE/state /root /root/$UNIT $*
StandardOutput=truncate:$BASE/out
CONF
  systemctl daemon-reload
  systemctl start "$UNIT.service" || return 1
  output=$(cat "$BASE/out")
}

@test "default paths: only the state directory and the stack root are writable" {
  writable
  [ "$output" = "/var/lib/$UNIT
$BASE/docker" ]
  [ "$(stat -c %a "/var/lib/$UNIT")" = 711 ]
}

@test "default paths: a missing stack root is skipped and nothing else becomes writable" {
  rmdir "$BASE/docker"
  writable
  [ "$output" = "/var/lib/$UNIT
$BASE/docker missing" ]
}

@test "without 10-paths.conf nothing is writable" {
  rm "$paths"
  mkdir "/var/lib/$UNIT"
  writable
  [ -z "$output" ]
}

@test "own paths as in SECURITY.md replace the defaults" {
  # The example of the documentation, with the paths of this test.
  awk '/^  `STATE_DIR=\/data\/gitmops`/{p = 1} p && /^  ```$/{exit} p && c {print} /^  ```ini$/{c = p}' \
    "$BATS_TEST_DIRNAME/../SECURITY.md" |
    sed -e 's/^  //' -e "s|/data/gitmops|$BASE/state|" -e "s|/srv/stacks|$BASE/stacks|" >"$paths"
  [ "$(cat "$paths")" = "[Service]
ReadWritePaths=$BASE/state $BASE/stacks" ]
  # The default directories exist, but are not used and stay read-only.
  mkdir "/var/lib/$UNIT"
  writable
  [ "$output" = "$BASE/stacks
$BASE/state" ]
}

@test "only another stack root: the default one becomes read-only" {
  sed -i "s|$BASE/docker|$BASE/stacks|" "$paths"
  writable
  [ "$output" = "/var/lib/$UNIT
$BASE/stacks" ]
}

@test "a missing path without - stops the service" {
  sed -i "s|-$BASE/docker|$BASE/none|" "$paths"
  run writable
  [ "$status" -ne 0 ]
  [ "$(systemctl show "$UNIT.service" -p ExecMainStatus --value)" = 226 ]
}

@test "a drop-in for one directory in /root adds only that one" {
  printf '[Service]\nReadWritePaths=/root/%s\n' "$UNIT" >"$ETC/$UNIT.service.d/override.conf"
  writable
  [ "$output" = "/var/lib/$UNIT
$BASE/docker
/root/$UNIT" ]
}

@test "directories below /var/tmp are hidden from the service or stop it" {
  mkdir "/var/tmp/$UNIT"
  writable "/var/tmp/$UNIT"
  [ "$output" = "/var/lib/$UNIT
$BASE/docker
/var/tmp/$UNIT missing" ]
  sed -i "s|-$BASE/docker|/var/tmp/$UNIT|" "$paths"
  run writable
  [ "$status" -ne 0 ]
  [ "$(systemctl show "$UNIT.service" -p ExecMainStatus --value)" = 226 ]
}

@test "the docker check of temporary-paths.md finds the settings of the unit" {
  local rename="s|/etc/gitmops/gitmops.conf|$BASE/conf|; s|gitmops\.service|$UNIT.service|g; s|gitmops-check|$UNIT-check|g"
  mkdir "$BASE/bin"
  cat >"$BASE/bin/docker" <<'EOF'
#!/bin/bash
[[ ${DOCKER_HOST:-} != unix://* || -e ${DOCKER_HOST#unix://} ]] || exit 1
echo "id:${DOCKER_HOST-unset}:${DOCKER_CONTEXT-unset}:${DOCKER_CERT_PATH-unset}"
EOF
  chmod 755 "$BASE/bin/docker"
  echo "PATH=$BASE/bin:\$PATH" >"$BASE/conf"
  echo 'DOCKER_CERT_PATH=/from/a file' >"$BASE/env"
  # The directory is missing: it stops the service, but must not stop the check.
  cat >"$ETC/$UNIT.service.d/20-docker.conf" <<CONF
[Service]
Environment="DOCKER_CONTEXT=a 50%% \\"b\\""
EnvironmentFile=$BASE/env
ReadWritePaths=/srv/$UNIT-missing
ExecStartPre=/bin/false
CONF
  export DOCKER_HOST=tcp://shell
  PATH=$BASE/bin:$PATH
  run_block 'service_docker=' "$rename" >"$BASE/out"
  cat "$BASE/out"
  [ "$(cat "$BASE/out")" = 'SAME DOCKER, go on: id:unset:a 50% "b":/from/a file' ]
  [ -z "${DOCKER_HOST+x}" ]
  # A socket below /tmp: there for the shell, hidden from the service.
  mkdir "/var/tmp/$UNIT"
  : >"/var/tmp/$UNIT/sock"
  echo "DOCKER_HOST=unix:///var/tmp/$UNIT/sock" >>"$BASE/conf"
  run_block 'service_docker=' "$rename" >"$BASE/out"
  cat "$BASE/out"
  [[ $(cat "$BASE/out") == "STOP: service reaches no Docker, shell id:unix://"* ]]
  [ ! -e "/run/systemd/system/$UNIT-check.service" ]
}
