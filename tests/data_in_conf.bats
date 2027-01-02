#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# Data that containers keep in container.conf/, where a deployment would delete it.

load test_helper

field() { jq -r --arg k "$2" '.[$k] // "none"' "$STATE_DIR/state/$1.json"; }

# mounted SOURCE [true|false [TYPE [NAME]]]: one container more on the host, that may write
# to SOURCE or not. PROJECT is its compose project and WD the directory it was started from,
# both empty for "docker run".
mounted() {
  local id
  n=$((${n:-0} + 1))
  id=$(printf '%064d' "$n")
  echo "$id ${PROJECT-app} ${WD-$STACK_ROOT/app}" >>"$DOCKER_MOCK_DIR/-.ps-id.out"
  [[ -z ${PROJECT-app} ]] || echo "${PROJECT-app} ${WD-$STACK_ROOT/app}" >>"$DOCKER_MOCK_DIR/-.ps.out"
  jq -cn --arg id "$id" --arg s "$1" --argjson rw "${2:-true}" --arg t "${3:-bind}" --arg name "${4:-}" \
    '{id: $id, service: "web", oneoff: "False", mounts: [{Type: $t, Name: $name, Source: $s, Destination: "/x", RW: $rw}]}' \
    >>"$DOCKER_MOCK_DIR/-.inspect.out"
}

no_containers() { rm -f "$DOCKER_MOCK_DIR"/-.{ps-id,ps,inspect}.out; }

# running_v1: v1 is deployed, with data in container.conf/data, and v2 waits. v1 has a file
# that v2 does not have any more.
running_v1() {
  conf=$STACK_ROOT/app/container.conf
  add_stack app v1
  echo old >"$WORK/hosts/host01/app/container.conf/old.conf"
  commit_push v1
  gm run
  mkdir "$conf/data"
  echo precious >"$conf/data/db"
  waits
}

waits() {
  add_stack app v2
  rm -f "$WORK/hosts/host01/app/container.conf/old.conf"
  commit_push v2
  git -C "$STATE_DIR/repo" fetch -q
  git -C "$STATE_DIR/repo" merge -q --ff-only FETCH_HEAD
}

# everything about the files of the stack, also inodes and times
files() { find "$STACK_ROOT" -printf '%p %i %s %T@ %C@ %l\n' | sort && find "$STACK_ROOT" -type f -exec sha256sum {} + | sort; }

# refused TEXT: neither dry-run nor run would deploy, for this reason, and nothing was
# touched: no file, no backup, no container.
refused() {
  local before backups
  before=$(files)
  backups=$(find "$STATE_DIR/backups" "$STATE_DIR/inflight" 2>/dev/null | sort)
  : >"$DOCKER_LOG"
  for command in dry-run run; do
    run gm "$command"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *"$1"*'see "Data in container.conf" in the README'* ]]
    [[ $output != *"would deploy"* ]]
    [ "$(files)" = "$before" ]
    [ "$(find "$STATE_DIR/backups" "$STATE_DIR/inflight" 2>/dev/null | sort)" = "$backups" ]
    [ -z "$(grep -v '^stdin ' "$DOCKER_LOG" | grep -vE '^- (context inspect|ps|inspect|volume inspect) |^[^ ]+ compose version$')" ]
  done
  [[ $output == *"stack app: invalid: no files changed, nothing restarted: "* ]]
  [ "$(field app status)" = invalid ]
}

deploys() {
  gm dry-run | grep '^app: would deploy'
  gm run
  [ "$(field app status)" = ok ]
  [ "$(cat "$conf/docker-compose.yml")" = v2 ]
}

@test "data of a running container in container.conf/data is not deleted" {
  running_v1
  mounted "$conf/data"
  refused "container 000000000000 can write to the directory container.conf/data;"
  [ "$(field app failed_tree)" = none ]
  # and it is deployed once the data has moved
  no_containers
  mv "$conf/data" "$STACK_ROOT/app/data"
  mounted "$STACK_ROOT/app/data"
  deploys
  [ "$(cat "$STACK_ROOT/app/data/db")" = precious ]
}

@test "a container of another compose project counts, also one started in container.conf" {
  running_v1
  PROJECT=containerconf WD=$conf mounted "$conf/data"
  refused "container.conf/data;"
  no_containers
  PROJECT=other WD=/srv/elsewhere mounted "$conf/data"
  refused "container.conf/data;"
}

@test "a container that was started without compose counts" {
  running_v1
  PROJECT="" WD="" mounted "$conf/data"
  refused "container.conf/data;"
}

@test "a container that does not run counts" {
  running_v1
  mounted "$conf/data"
  : >"$DOCKER_MOCK_DIR/stopped"
  refused "container.conf/data;"
}

@test "data of a stack that gitmops has never deployed is not deleted" {
  conf=$STACK_ROOT/app/container.conf
  add_stack app v1
  commit_push v1
  gm run
  rm "$STATE_DIR/state/app.json"
  mkdir "$conf/data"
  PROJECT=containerconf WD=$conf mounted "$conf/data"
  refused "container.conf/data;"
}

@test "a directory that a container may write to counts while it is empty, and all of container.conf" {
  running_v1
  rm "$conf/data/db"
  mounted "$conf/data"
  refused "container.conf/data;"
  no_containers
  rmdir "$conf/data"
  mounted "$conf"
  refused "container.conf/;"
}

@test "a container that may write to container.conf counts while nothing is in there" {
  conf=$STACK_ROOT/app/container.conf
  add_stack app v1
  commit_push v1
  gm run
  rm "$conf"/*
  waits
  mounted "$conf"
  refused "can write to the directory container.conf/"
  # one that only reads loses nothing
  no_containers
  mounted "$conf" false
  deploys
}

@test "links and other names for the same directory do not hide it" {
  running_v1
  ln -s "$conf/data" "$STACK_ROOT/link"
  mounted "$STACK_ROOT/link"
  refused "container.conf/data;"
  no_containers
  # the config names STACK_ROOT through a link, docker the real path, and the other way round
  ln -s "$STACK_ROOT" "$T/root"
  mounted "$T/root/app/container.conf/data"
  refused "container.conf/data;"
  no_containers
  sed -i "s|^STACK_ROOT=.*|STACK_ROOT=\"$T/root\"|" "$T/gitmops.conf"
  mounted "$conf/data"
  refused "container.conf/data;"
}

@test "a running container counts with the directory it has, also if its link points elsewhere by now" {
  running_v1
  mkdir "$T/elsewhere"
  ln -s "$T/elsewhere" "$T/link"
  mounted "$T/link"
  # the test itself plays the container, which has the directory at this path
  jq -c --argjson pid "$$" --arg d "$conf/data" '.pid = $pid | .mounts[0].Destination = $d' \
    "$DOCKER_MOCK_DIR/-.inspect.out" >"$T/inspect"
  mv "$T/inspect" "$DOCKER_MOCK_DIR/-.inspect.out"
  refused "container 000000000000 can write to the directory container.conf/data;"
}

@test "a link in a container is followed in the container, not on the host" {
  root=$T/root
  mkdir -p "$root/run/app" "$root/var" "$T/host"
  ln -s /run "$root/var/run"
  ln -s ../var/./run/app "$root/run/link"
  ln -s "$T/host" "$root/out"
  ln -s loop "$root/loop"
  # shellcheck disable=SC1090
  source <(sed -n '/^path_in_root() {/,/^}/p' "$BATS_TEST_DIRNAME/../bin/gitmops")
  [ "$(path_in_root "$root" /var/run/app)" = "$root/run/app" ]
  [ "$(path_in_root "$root" /run/link)" = "$root/run/app" ]
  [ "$(path_in_root "$root" /out/x)" = "$root$T/host/x" ]
  [ "$(path_in_root "$root" /../../run//app/)" = "$root/run/app" ]
  run path_in_root "$root" /loop
  [ "$status" -ne 0 ]
}

@test "a volume that is a bind mount in disguise counts" {
  running_v1
  jq -cn --arg d "$conf/data" '{Name: "db", Driver: "local", Mountpoint: "/var/lib/docker/volumes/db/_data",
    Options: {type: "none", o: "bind", device: $d}}' >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  mounted /var/lib/docker/volumes/db/_data true volume db
  refused "container.conf/data;"
}

@test "a directory in such a volume counts as well, but only where it is mounted" {
  running_v1
  jq -cn --arg d "$STACK_ROOT/app" '{Name: "db", Driver: "local", Mountpoint: "/var/lib/docker/volumes/db/_data",
    Options: {type: "none", o: "bind", device: $d}}' >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  mounted /var/lib/docker/volumes/db/_data true volume db
  jq -c '.mounts[0].Destination = "/db" | .asked = [
    {Type: "volume", Source: "db", Target: "/other", VolumeOptions: {Subpath: "container.conf/data"}},
    {Type: "volume", Source: "db", Target: "/db/", VolumeOptions: {Subpath: "logs"}}]' \
    "$DOCKER_MOCK_DIR/-.inspect.out" >"$T/inspect"
  cp "$T/inspect" "$DOCKER_MOCK_DIR/-.inspect.out"
  gm dry-run | grep '^app: would deploy'
  # docker keeps the target as it was typed
  for target in /db/ //db /./x/../db; do
    jq -c --arg t "$target" '.asked[1] |= (.VolumeOptions.Subpath = "container.conf/data" | .Target = $t)' \
      "$T/inspect" >"$DOCKER_MOCK_DIR/-.inspect.out"
    refused "container.conf/data;"
  done
}

@test "the directory of an ordinary volume counts if it is also mounted in container.conf" {
  running_v1
  # a bind mount needs root, so the mount of the container is another path to the same directory
  mkdir "$T/volume"
  mounted "$T/volume" true volume db
  gm dry-run | grep '^app: would deploy'
  rmdir "$T/volume"
  ln -s "$conf/data" "$T/volume"
  refused "container.conf/data;"
}

@test "a file that a container has written or only reads is kept unless it is from Git" {
  running_v1
  # not in Git at all
  mounted "$conf/data/db" false
  refused "uses a file that is not in Git, container.conf/data/db;"
  no_containers
  mounted "$conf/data" false
  refused "uses a file that is not in Git, container.conf/data/db;"
  no_containers
  # in Git, but the container has changed it
  echo changed >"$conf/old.conf"
  mounted "$conf/old.conf"
  refused "can write to a file whose content is not from Git, container.conf/old.conf;"
}

@test "with a secrets.env the path is not shown" {
  running_v1
  echo A=b >"$STACK_ROOT/app/secrets.env"
  mounted "$conf/data"
  refused "container 000000000000 can write to the directory container.conf/...;"
  [[ $output$(cat "$LOGGER_LOG") != *container.conf/data* ]]
}

@test "without an answer from docker nothing is written" {
  running_v1
  mounted "$conf/data"
  for call in ps inspect; do
    docker_script - "$call" 1
    before=$(files)
    for command in dry-run run; do
      run gm "$command"
      [ "$status" -eq 1 ]
      [[ $output == *"cannot look at the mounts of the containers on this host"* ]]
      [ "$(files)" = "$before" ]
    done
    rm "$DOCKER_MOCK_DIR/-.$call"
  done
}

@test "a container that goes away during the look is no reason to refuse" {
  running_v1
  rm -r "$conf/data"
  mounted "$STACK_ROOT/app/data"
  docker_script - inspect 1 0
  deploys
}

@test "files from Git are deployed and removed as before, also while containers use them" {
  running_v1
  # nobody uses this directory, so it is only what is not in Git
  mounted "$conf/docker-compose.yml"
  mounted "$conf/old.conf" false
  mounted "$STACK_ROOT/app/data"
  mounted "$STACK_ROOT/app/container.conf-old"
  deploys
  [ ! -e "$conf/old.conf" ]
  [ ! -e "$conf/data" ]
}

@test "a container that starts during the backup is noticed before the sync" {
  running_v1
  mounted "$conf/data"
  mkdir "$T/later"
  mv "$DOCKER_MOCK_DIR"/-.{ps-id,ps,inspect}.out "$T/later/"
  cat >"$T/mocks/cp" <<FAKE
#!/usr/bin/env bash
/bin/cp "\$@" && /bin/mv "$T"/later/-.* "$DOCKER_MOCK_DIR/"
FAKE
  chmod +x "$T/mocks/cp"
  before=$(files)
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"not syncing stack app: container 000000000000 can write to the directory container.conf/data;"* ]]
  [ "$(field app status)" = sync_failed ]
  [ "$(files)" = "$before" ]
  [ -z "$(ls -A "$STATE_DIR/inflight")" ]
}

@test "the files of an interrupted sync are not put back over data" {
  running_v1
  rm -r "$conf/data"
  docker_script app up 1
  run gm run
  [ -e "$STATE_DIR/inflight/app" ]
  # v2 runs in part, and v3 would first bring back v1
  mkdir "$conf/data"
  echo precious >"$conf/data/db"
  mounted "$conf/data"
  add_stack app v3
  commit_push v3
  git -C "$STATE_DIR/repo" pull -q
  refused "container.conf/data;"
  [ "$(cat "$conf/docker-compose.yml")" = v2 ]
}

@test "a file from an interrupted sync is from Git" {
  running_v1
  rm -r "$conf/data"
  docker_script app up 1 0
  run gm run
  [ -e "$STATE_DIR/inflight/app" ]
  # the container of v2 uses a file that neither v1 nor v3 has like this
  mounted "$conf/docker-compose.yml"
  add_stack app v3
  commit_push v3
  gm run
  [ "$(field app status)" = ok ]
  [ "$(cat "$conf/docker-compose.yml")" = v3 ]
}
