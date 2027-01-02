#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# What keeps a stack from starting with the wrong data: a Docker daemon on another
# host, a volume of another stack, and a move from another host in Git.

load test_helper

field() { jq -r --arg k "$2" '.[$k] // "none"' "$STATE_DIR/state/$1.json"; }

# restarted: gitmops has stopped or started app
restarted() { grep -qE '^app .* (down|up) ' "$DOCKER_LOG"; }

# refused TEXT: "run" fails with TEXT, the stack app is invalid and was not touched
refused() {
  : >"$DOCKER_LOG"
  run gm run
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"$1"* ]]
  [ "$(field app status)" = invalid ]
  ! restarted
}

# runs: "run" deploys the stack app
runs() {
  : >"$DOCKER_LOG"
  gm run
  [ "$(field app status)" = ok ]
  restarted
}

# mounts [VOLUME_NAME [PATH]]: what compose resolves for app, a volume and a bind mount
mounts() {
  jq -n --arg v "${1:-app_db}" --arg p "${2:-$STACK_ROOT/app/data}" '{
    services: {web: {volumes: [
      {type: "volume", source: "db", target: "/db"}, {type: "bind", source: $p, target: "/data"}]}},
    volumes: {db: {name: $v}}}' >"$DOCKER_MOCK_DIR/app.config-json.out"
}

# volumes LINE...: the volumes on this host, "name project"
volumes() { printf '%s\n' "$@" >"$DOCKER_MOCK_DIR/-.volume.out"; }

# move FROM TO: move app between the hosts in one commit
move() {
  mkdir -p "$WORK/hosts/$2"
  git -C "$WORK" mv "hosts/$1/app" "hosts/$2/app"
  commit_push "move app from $1 to $2"
}

# moved: app was moved here from host02, its data is in place
moved() {
  add_stack app v1
  add_stack other v1
  commit_push init
  move host01 host02
  gm run
  mounts
  volumes "app_db "
  mkdir -p "$STACK_ROOT/app/data"
  move host02 host01
}

# confirm: run the command from the last message
confirm() {
  local cmd
  cmd=$(sed -n 's/.*confirm with: \(echo [0-9a-f]* > .*\)$/\1/p' <<<"$output")
  [ -n "$cmd" ]
  bash -c "$cmd"
}

# ---- the daemon ------------------------------------------------------------

@test "a Docker daemon on another host is refused before anything is written" {
  add_stack app
  commit_push init
  mkdir -p "$STACK_ROOT/app"
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  for endpoint in ssh://user@example.org tcp://192.0.2.1:2376 tcp://127.0.0.1:2375 ""; do
    : >"$DOCKER_LOG"
    echo "$endpoint" >"$DOCKER_MOCK_DIR/-.context.out"
    run gm run
    [ "$status" -eq 1 ]
    [[ $output == *"not reached through a local socket (${endpoint:-unknown endpoint}), deploying nothing"* ]]
    # only asked for the endpoint
    [ "$(wc -l <"$DOCKER_LOG")" -eq 1 ]
    [ ! -e "$STACK_ROOT/app/container.conf" ]
    [[ $output != *hunter2* ]]
  done
  echo unix:///run/user/1000/docker.sock >"$DOCKER_MOCK_DIR/-.context.out"
  runs
}

@test "a daemon from the config file counts for all calls, also without export" {
  add_stack app
  commit_push init
  # shellcheck disable=SC2016 # for the hook
  printf '#!/usr/bin/env bash\necho "$2 ${DOCKER_HOST-unset}" >>"%s"\n' "$T/hosts" >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
  echo 'DOCKER_HOST=unix:///run/second.sock' >>"$T/gitmops.conf"
  runs
  grep -q '^context unix' "$T/hosts"
  grep -q '^up unix' "$T/hosts"
  run grep -v ' unix:///run/second.sock$' "$T/hosts"
  [ "$status" -eq 1 ]
}

@test "nothing is deployed if docker does not name its endpoint" {
  add_stack app
  commit_push init
  docker_script - context 1
  run gm run
  [ "$status" -eq 1 ]
  [[ $output == *"cannot tell which Docker daemon is in use"* ]]
  ! restarted
}

@test "the real docker names the endpoint from DOCKER_HOST and DOCKER_CONTEXT" {
  real=$(PATH=${PATH#"$T/mocks:$BATS_TEST_DIRNAME/mocks:"} command -v docker) || skip "needs docker"
  export DOCKER_CONFIG="$T/docker-config"
  mkdir "$DOCKER_CONFIG"
  "$real" context create other --docker host=ssh://user@example.org >/dev/null
  ln -sf "$real" "$T/mocks/docker"
  add_stack app
  commit_push init
  DOCKER_HOST=tcp://192.0.2.1:2376 run gm run
  [[ $output == *"local socket (tcp://192.0.2.1:2376), deploying nothing"* ]]
  DOCKER_CONTEXT=other run gm run
  [[ $output == *"local socket (ssh://user@example.org), deploying nothing"* ]]
  "$real" context use other >/dev/null
  run gm run
  [[ $output == *"local socket (ssh://user@example.org), deploying nothing"* ]]
  [ ! -e "$STACK_ROOT/app/container.conf" ]
}

# ---- volumes of others -----------------------------------------------------

@test "a new stack does not start with a volume of another compose project" {
  add_stack app
  commit_push init
  mounts shared
  volumes "shared blog"
  refused "volume db of service web (shared on /db) is already used by something else on this host; give it another name, or declare it as external"
  # whose it is stays out of the journal
  [[ $output != *blog* ]]
  run grep -r blog "$LOGGER_LOG" "$STATE_DIR/state"
  [ "$status" -eq 1 ]
  [ ! -e "$STACK_ROOT/app/container.conf/docker-compose.yml" ]
  # its own volume, or one made by hand
  volumes "shared app"
  runs
}

@test "a new stack does not start with a volume that a container of another project uses" {
  add_stack app
  commit_push init
  mounts
  volumes "app_db "
  printf 'app.\nblog.\n' >"$DOCKER_MOCK_DIR/-.ps-volume.out"
  refused "volume db of service web (app_db on /db) is already used by something else on this host"
  echo . >"$DOCKER_MOCK_DIR/-.ps-volume.out"
  refused "volume db of service web (app_db on /db) is already used by something else on this host"
  echo app. >"$DOCKER_MOCK_DIR/-.ps-volume.out"
  runs
}

@test "with a secrets.env the refusal names neither the volume nor the other compose project" {
  add_stack app
  commit_push init
  mkdir "$STACK_ROOT/app"
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  mounts db_hunter2
  for from in volume container; do
    if [ "$from" = volume ]; then
      volumes "db_hunter2 blog-hunter2"
    else
      volumes "db_hunter2 "
      echo blog-hunter2. >"$DOCKER_MOCK_DIR/-.ps-volume.out"
    fi
    refused "volume db of service web is already used by something else on this host; give it another name, or declare it as external"
    [[ $output != *blog* && $output != *hunter2* ]]
  done
  run grep -rE 'blog|hunter2' "$LOGGER_LOG" "$STATE_DIR/state"
  [ "$status" -eq 1 ]
}

@test "a new stack may use a volume of another project that it declares as external" {
  add_stack app
  commit_push init
  echo '{"services": {"web": {"volumes": [{"type": "volume", "source": "db", "target": "/db"}]}},
    "volumes": {"db": {"name": "shared", "external": true}}}' >"$DOCKER_MOCK_DIR/app.config-json.out"
  volumes "shared blog"
  runs
}

@test "a new stack does not start if its volumes cannot be checked" {
  add_stack app
  commit_push init
  mounts
  docker_script - volume 1
  refused "cannot list the volumes on this host"
  docker_script - volume 0
  docker_script app config-json 1
  refused "cannot read its volumes from docker compose config"
}

@test "a stack that already runs here is deployed as before, whatever its volumes are" {
  add_stack app v1
  commit_push init
  gm run
  mounts shared
  volumes "shared blog"
  add_stack app v2
  commit_push v2
  runs
  ! grep -qE 'format json|^- volume' "$DOCKER_LOG"
}

@test "a new stack that was not moved starts with missing directories and volumes, as before" {
  add_stack app
  mkdir -p "$WORK/hosts/host02"
  cp -r "$WORK/hosts/host01/app" "$WORK/hosts/host02/"
  commit_push "app on two hosts"
  mounts
  runs
}

# ---- a move ----------------------------------------------------------------

@test "a moved stack starts only after its volumes and paths were confirmed" {
  moved
  refused "moved here from host host02, waiting for a confirmation; it will use: bind mount of service web ($STACK_ROOT/app/data on /data), volume db of service web (app_db on /db);"
  run gm dry-run
  [[ $output == *"app: would deploy (new), but if it has data, only once that is confirmed: moved here from host host02"* ]]
  # neither the next run nor another content of the file will do
  echo yes >"$STATE_DIR/moved/app"
  refused "waiting for a confirmation"
  [ "$(stat -c %a "$STATE_DIR/moved")" = 700 ]
  confirm
  runs
  [ ! -e "$STATE_DIR/moved/app" ]
  # from then on it is a stack like any other
  add_stack app v2
  commit_push v2
  runs
}

@test "a moved stack does not start while data is missing, even if confirmed" {
  moved
  refused "waiting for a confirmation"
  confirm
  rmdir "$STACK_ROOT/app/data"
  refused "this data is missing: bind mount of service web ($STACK_ROOT/app/data on /data);"
  mkdir "$STACK_ROOT/app/data"
  : >"$DOCKER_MOCK_DIR/-.volume.out"
  refused "this data is missing: volume db of service web (app_db on /db);"
  volumes "app_db "
  runs
}

@test "a moved stack does not start with a volume of another project, even if confirmed" {
  moved
  refused "waiting for a confirmation"
  confirm
  volumes "app_db blog"
  refused "volume db of service web (app_db on /db) is already used by something else on this host"
}

@test "a confirmation is void when the version in Git changes" {
  moved
  refused "waiting for a confirmation"
  confirm
  add_stack app v2
  commit_push "change of someone else"
  refused "waiting for a confirmation"
  confirm
  runs
}

@test "a confirmation is void when compose resolves another volume or path" {
  moved
  mkdir "$STACK_ROOT/app/old"
  refused "waiting for a confirmation"
  confirm
  # for example because secrets.env has changed
  mounts app_db "$STACK_ROOT/app/old"
  refused "bind mount of service web ($STACK_ROOT/app/old on /data)"
  mounts app_old
  volumes "app_db " "app_old "
  refused "volume db of service web (app_old on /db)"
}

# paths A B: the paths A and B of app on /db and /log, both exist
paths() {
  mkdir -p "$1" "$2"
  jq -n --arg a "$1" --arg b "$2" '{services: {web: {volumes: [
    {type: "bind", source: $a, target: "/db"}, {type: "bind", source: $b, target: "/log"}]}}}' \
    >"$DOCKER_MOCK_DIR/app.config-json.out"
}

@test "a confirmation is void when two existing paths are swapped" {
  moved
  a=$STACK_ROOT/app/data b=$STACK_ROOT/app/log
  paths "$a" "$b"
  refused "it will use: bind mount of service web ($a on /db), bind mount of service web ($b on /log);"
  confirm
  # everything exists, and it is the same version in Git
  paths "$b" "$a"
  refused "it will use: bind mount of service web ($a on /log), bind mount of service web ($b on /db);"
  paths "$a" "$b"
  runs
}

@test "a confirmation is void when another service gets the data" {
  moved
  refused "waiting for a confirmation"
  confirm
  sed -i 's/"web"/"job"/' "$DOCKER_MOCK_DIR/app.config-json.out"
  refused "volume db of service job (app_db on /db)"
}

@test "with an active timer a moved stack does not start before the confirmation, there and back" {
  moved
  rmdir "$STACK_ROOT/app/data"
  for way in "host01 host02" back; do
    # the timer runs before, while and after the data is copied
    refused "this data is missing"
    mkdir -p "$STACK_ROOT/app/data"
    refused "waiting for a confirmation"
    echo half >"$STACK_ROOT/app/data/file"
    refused "waiting for a confirmation"
    confirm
    runs
    [ "$way" != back ] || break
    # to host02 and back again, the old data is moved aside
    # shellcheck disable=SC2086 # two words
    move $way
    gm run
    [ "$(field app status)" = orphan ]
    rm "$STATE_DIR/state/app.json"
    mv "$STACK_ROOT/app/data" "$STACK_ROOT/app/data.old"
    move host02 host01
  done
}

@test "a moved stack does not start if a mounted secrets.env is not at its path" {
  moved
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  jq -n --arg p "$STACK_ROOT/app/conf/secrets.env" '{services: {web: {volumes: [
    {type: "bind", source: $p, target: "/run/secrets.env"}]}}}' >"$DOCKER_MOCK_DIR/app.config-json.out"
  refused "this data is missing: bind mount of service web;"
  mkdir "$STACK_ROOT/app/conf"
  cp "$STACK_ROOT/app/secrets.env" "$STACK_ROOT/app/conf/"
  refused "waiting for a confirmation"
  confirm
  runs
}

@test "with a secrets.env the message names neither the volumes nor the paths" {
  moved
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  mounts db_hunter2 "$STACK_ROOT/app/hunter2"
  refused "this data is missing: bind mount of service web, volume db of service web;"
  [[ $output != *hunter2* ]]
  volumes "db_hunter2 "
  mkdir "$STACK_ROOT/app/hunter2"
  refused "it will use: bind mount of service web, volume db of service web;"
  confirm
  runs
  run grep -r hunter2 "$LOGGER_LOG" "$STATE_DIR/state"
  [ "$status" -eq 1 ]
}

@test "a moved stack without data starts without a confirmation" {
  moved
  python3 - "$STACK_ROOT/app/s" <<'PY'
import socket, sys
socket.socket(socket.AF_UNIX).bind(sys.argv[1])
PY
  jq -n --arg d "$STACK_ROOT/app" '{services: {web: {volumes: [
    {type: "bind", source: "\($d)/s", target: "/s"},
    {type: "bind", source: "\($d)/container.conf/production.yml", target: "/c"}, {type: "tmpfs", target: "/t"}]}}}' >"$DOCKER_MOCK_DIR/app.config-json.out"
  runs
}

@test "a moved stack does not start with a directory in container.conf that is not in Git" {
  moved
  mounts app_db "$STACK_ROOT/app/container.conf/data"
  refused "moved here from host host02, but this is not in Git: bind mount of service web ($STACK_ROOT/app/container.conf/data on /data);"
  echo A=b >"$STACK_ROOT/app/secrets.env"
  refused "but this is not in Git: bind mount of service web;"
}

@test "a moved stack does not start with a directory from Git that it may write to" {
  add_stack app v1
  mkdir "$WORK/hosts/host01/app/container.conf/data"
  : >"$WORK/hosts/host01/app/container.conf/data/.gitkeep"
  moved
  # copied here before the first run
  mkdir -p "$STACK_ROOT/app/container.conf/data"
  echo precious >"$STACK_ROOT/app/container.conf/data/db"
  mounts app_db "$STACK_ROOT/app/container.conf/data"
  refused "but this is a directory from Git that is not mounted read-only: bind mount of service web ($STACK_ROOT/app/container.conf/data on /data);"
  [ "$(cat "$STACK_ROOT/app/container.conf/data/db")" = precious ]
  # only read, it is configuration
  jq '.services.web.volumes |= [.[1] + {read_only: true}]' "$DOCKER_MOCK_DIR/app.config-json.out" >"$T/config"
  cp "$T/config" "$DOCKER_MOCK_DIR/app.config-json.out"
  runs
}

@test "a moved stack does not start with container.conf as its data, by any way there" {
  moved
  conf=$STACK_ROOT/app/container.conf
  mkdir -p "$conf/data"
  echo precious >"$conf/data/db"
  ln -s container.conf/data "$STACK_ROOT/app/link"
  ln -s "$conf" "$T/conf"
  for path in "$conf" "$conf/" "$STACK_ROOT/app/link" "$T/conf" "$T/conf/data"; do
    mounts app_db "$path"
    refused "moved here from host host02, but this is "
    [[ $output == *"container.conf/ is only for files from Git"* && $output != *"confirm with"* ]]
    [ "$(cat "$conf/data/db")" = precious ]
  done
  # a volume that is a directory of the host
  mounts
  jq -n --arg d "$conf/data" '{Name: "app_db", Driver: "local", Options: {type: "none", o: "bind", device: $d}}' \
    >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  refused "but this is not in Git: volume db of service web"
  [ "$(cat "$conf/data/db")" = precious ]
}

@test "a path that leaves container.conf again is no file from Git" {
  moved
  mounts app_db "$STACK_ROOT/app/container.conf/../data"
  refused "moved here from host host02, waiting for a confirmation"
  [[ $output == *"container.conf/../data on /data"* ]]
  rmdir "$STACK_ROOT/app/data"
  refused "but this data is missing: bind mount of service web"
}

@test "a move that was merged from a branch with several commits is recognized" {
  moved
  git -C "$WORK" reset -q --hard HEAD^
  git -C "$WORK" push -q --force origin HEAD:main
  rm -rf "${STATE_DIR:?}"
  git -C "$WORK" switch -qc branch
  git -C "$WORK" rm -rq hosts/host02
  git -C "$WORK" commit -qm "remove app"
  add_stack app v1
  git -C "$WORK" add -A
  git -C "$WORK" commit -qm "add app"
  git -C "$WORK" switch -q -
  git -C "$WORK" merge -q --no-ff -m merge branch
  git -C "$WORK" push -q origin HEAD:main
  refused "moved here from host host02, waiting for a confirmation"
}

@test "a move in two commits, the old host first, is recognized" {
  moved
  git -C "$WORK" reset -q --hard HEAD^
  git -C "$WORK" rm -rq hosts/host02
  git -C "$WORK" commit -qm "remove app"
  add_stack other v2
  git -C "$WORK" commit -qam "something else"
  add_stack app v1
  git -C "$WORK" add -A
  git -C "$WORK" commit -qm "add app"
  git -C "$WORK" push -q --force origin HEAD:main
  rm -rf "${STATE_DIR:?}"
  refused "moved here from host host02, waiting for a confirmation"
  confirm
  runs
}

@test "a confirmation does not count for a later move of the same stack" {
  moved
  refused "waiting for a confirmation"
  confirm
  # given up, and tried again with the same version and the same volumes
  move host01 host02
  gm run
  move host02 host01
  [ -e "$STATE_DIR/moved/app" ]
  refused "waiting for a confirmation"
}

@test "a volume without a name is listed, also if it is the only one" {
  moved
  jq -n '{services: {web: {volumes: [{type: "volume", target: "/db", volume: {}}]}}}' \
    >"$DOCKER_MOCK_DIR/app.config-json.out"
  refused "it will use: volume without a name of service web (on /db), which starts empty;"
  confirm
  runs
}

@test "volumes that only the image declares are listed, those with a mount are not" {
  moved
  jq -n '{services: {web: {image: "db:1", volumes: [{type: "volume", source: "db", target: "/db/"}], tmpfs: ["/tmp:size=1m"]}},
    volumes: {db: {name: "app_db"}}}' >"$DOCKER_MOCK_DIR/app.config-json.out"
  echo '{"/db": {}, "/tmp": {}, "/db/log": {}}' >"$DOCKER_MOCK_DIR/-.image.out"
  refused "it will use: volume db of service web (app_db on /db/), volume without a name of service web (on /db/log), which starts empty;"
  grep -q '^- image inspect .* db:1$' "$DOCKER_LOG"
  # without any mount in the files
  jq -n '{services: {web: {image: "db:1"}}}' >"$DOCKER_MOCK_DIR/app.config-json.out"
  echo '{"/db": {}}' >"$DOCKER_MOCK_DIR/-.image.out"
  refused "it will use: volume without a name of service web (on /db), which starts empty;"
  confirm
  # another one in a new image with the same tag
  echo '{"/db2": {}}' >"$DOCKER_MOCK_DIR/-.image.out"
  refused "(on /db2)"
  confirm
  runs
}

@test "a moved stack with an image that is not here yet waits as well" {
  moved
  jq -n '{services: {web: {build: "."}}}' >"$DOCKER_MOCK_DIR/app.config-json.out"
  docker_script - image 1
  refused "it will use: volumes that the image of service web declares (the image is not here yet), which start empty;"
  grep -q '^- image inspect .* app-web$' "$DOCKER_LOG"
  confirm
  runs
}

@test "a confirmation is void when another directory of the volume is used" {
  moved
  sub() {
    jq --arg s "$1" '.services.web.volumes[0].volume.subpath = $s' "$DOCKER_MOCK_DIR/app.config-json.out" >"$T/sub"
    cp "$T/sub" "$DOCKER_MOCK_DIR/app.config-json.out"
  }
  sub one
  refused "volume db of service web (app_db, directory one, on /db)"
  confirm
  sub two
  refused "volume db of service web (app_db, directory two, on /db)"
  confirm
  runs
}

@test "the directory that is used in a volume must be there, and a link to another one is another one" {
  moved
  vol=$T/vol
  mkdir -p "$vol/one" "$vol/two"
  jq -n --arg d "$vol" '{Name: "app_db", Driver: "local", Mountpoint: $d, Options: null}' >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  jq '.services.web.volumes[0].volume.subpath = "my db"' "$DOCKER_MOCK_DIR/app.config-json.out" >"$T/sub"
  cp "$T/sub" "$DOCKER_MOCK_DIR/app.config-json.out"
  refused "this data is missing: volume db of service web (app_db, directory my db, on /db)"
  ln -s one "$vol/my db"
  refused "waiting for a confirmation; "
  confirm
  ln -sfn two "$vol/my db"
  refused "waiting for a confirmation (the one that is there does not fit"
  confirm
  # gone again after the confirmation: refused before "down", and tried again
  mv "$vol/two" "$vol/three"
  refused "this data is missing: volume db of service web"
  [ "$(field app failed_tree)" = none ]
  mv "$vol/three" "$vol/two"
  runs
}

@test "the confirmation works with a space in the path of STATE_DIR" {
  STATE_DIR="$T/state dir"
  sed -i "s|^STATE_DIR=.*|STATE_DIR='$STATE_DIR'|" "$T/gitmops.conf"
  moved
  refused "waiting for a confirmation"
  confirm
  [ -e "$STATE_DIR/moved/app" ]
  runs
}

@test "on the way back the old host asks as well, even with its old state file" {
  add_stack app v1
  add_stack other v1
  commit_push init
  gm run
  mounts
  volumes "app_db app"
  move host01 host02
  gm run
  [ "$(field app status)" = orphan ]
  add_stack app v2
  rm -r "$WORK/hosts/host02/app"
  commit_push "back, with a change"
  refused "moved here from host host02, but this data is missing"
  mkdir -p "$STACK_ROOT/app/data"
  refused "moved here from host host02, waiting for a confirmation"
  confirm
  runs
}

@test "adopt settles a move, the next change is deployed as usual" {
  moved
  gm adopt
  add_stack app v2
  commit_push v2
  runs
}

# ---- the filesystem behind a path ------------------------------------------

# mounted [MOUNT...]: the mounts of this host, "target fstype source uuid fsroot" below
# a local "/", "-" for no uuid
mounted() {
  printf '%s\n' "$@" | jq -Rn '{filesystems: [{target: "/", fstype: "ext4", source: "/dev/vda1", uuid: "11-root", fsroot: "/",
    children: [inputs | select(. != "") | split(" ") |
      {target: .[0], fstype: .[1], source: .[2], uuid: (if .[3] == "-" then null else .[3] end), fsroot: .[4]}]}]}' >"$FINDMNT_OUT"
}

@test "a confirmation is void when a mount is gone and only the directory below it is left" {
  moved
  data=$STACK_ROOT/app/data
  for mount in "$data nfs4 nas:/export - /" "$data cifs //nas/share - /sub" "$data xfs /dev/sdb1 22-disk /" \
    "$data btrfs /dev/vdb 33-pool /@data" "$data zfs tank/app - /" "$data fuse.sshfs user@nas:/x - /" \
    "$STACK_ROOT nfs4 nas:/srv - /" "$data ext4 /dev/vda1 11-root /elsewhere"; do
    mounted "$mount"
    refused "waiting for a confirmation"
    read -r _ type source _ <<<"$mount"
    [[ $output == *"stored on: "*"$type $source"*"; if these hold"* ]]
    confirm
    mounted
    [ -d "$data" ]
    refused "waiting for a confirmation (the one that is there does not fit"
    [[ $output == *"stored on: ext4 /dev/vda1;"* ]]
  done
  # the same one is back
  mounted "$mount"
  runs
}

@test "a confirmation is void when another filesystem is mounted at the same place" {
  moved
  mounted "$STACK_ROOT/app/data ext4 /dev/sdb1 22-disk /"
  refused "waiting for a confirmation"
  confirm
  mounted "$STACK_ROOT/app/data ext4 /dev/sdb1 33-disk /"
  refused "waiting for a confirmation (the one that is there does not fit"
  # the same disk with another device name after a reboot is no other filesystem
  mounted "$STACK_ROOT/app/data ext4 /dev/sdc1 22-disk /"
  runs
}

@test "a confirmation still counts in a mount namespace such as that of a systemd unit" {
  moved
  refused "waiting for a confirmation"
  confirm
  # STACK_ROOT is mounted onto itself there
  mounted "$STACK_ROOT ext4 /dev/vda1 11-root $STACK_ROOT"
  runs
}

# during SUBCOMMAND COMMAND: run COMMAND right before that docker compose call for app
during() {
  printf '#!/usr/bin/env bash\nif [[ "$1 $2" == "app %s" ]]; then %s; fi\n' "$1" "$2" >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
}

# calls: the compose calls that change app, in order
calls() { sed -nE 's/^app .* (down|up) .*/\1/p' "$DOCKER_LOG" | xargs; }

@test "an image that is only built during up does not make the data of a moved stack look changed" {
  moved
  jq -n --arg d "$STACK_ROOT/app/data" '{services: {web: {build: ".",
    volumes: [{type: "bind", source: $d, target: "/data"}]}}}' >"$DOCKER_MOCK_DIR/app.config-json.out"
  docker_script - image 1
  refused "it will use: bind mount of service web"
  [[ $output == *"the image is not here yet"* ]]
  confirm
  echo '{"/cache": {}}' >"$DOCKER_MOCK_DIR/-.image.out"
  during up "rm '$DOCKER_MOCK_DIR/-.image'"
  runs
  [ "$(calls)" = "down up" ]
}

@test "a data directory that gitmops cannot keep open during the start is reported" {
  moved
  refused "waiting for a confirmation"
  confirm
  # as on a network share where root has no rights
  chmod 0300 "$STACK_ROOT/app/data"
  as=()
  [ "$(id -u)" -ne 0 ] || as=(setpriv "--bounding-set=-dac_override,-dac_read_search")
  run "${as[@]}" "$BATS_TEST_DIRNAME/../bin/gitmops" -c "$T/gitmops.conf" run
  chmod 0700 "$STACK_ROOT/app/data"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(field app status)" = ok ]
  [[ $output == *"stack app: cannot keep the bind mount of service web open during the start, so an unmount is not prevented"* ]]
  [[ $output != *"$STACK_ROOT/app/data"* ]]
}

# mounts_change: a confirmed move with its data on a disk, and in $T the mount tables
# "right" and others that could take its place
mounts_change() {
  local data=$STACK_ROOT/app/data
  moved
  mounted
  cp "$FINDMNT_OUT" "$T/gone"
  mounted "$data ext4 /dev/sdb1 33-disk /"
  cp "$FINDMNT_OUT" "$T/swapped"
  # one mount in the other, as findmnt shows it
  mounted "$data ext4 /dev/sdb1 22-disk /" "$data/media nfs4 nas:/media - /"
  jq '.filesystems[0].children |= [.[0] + {children: .[1:]}]' "$FINDMNT_OUT" >"$T/right"
  sed 's|nas:/media|nas:/other|' "$T/right" >"$T/below"
  cp "$T/right" "$FINDMNT_OUT"
  refused "waiting for a confirmation"
  confirm
}

@test "a mount that goes away or is replaced during down: the stack does not start" {
  mounts_change
  for other in gone swapped below; do
    during down "cp '$T/$other' '$FINDMNT_OUT'"
    : >"$DOCKER_LOG"
    run gm run
    echo "$output"
    [ "$status" -eq 1 ]
    [ "$(calls)" = down ]
    [[ $output == *"app: failed: not started, its data has changed during docker compose down: moved here from"*"does not fit"* ]]
    [ "$(field app status)" = failed ]
    [ "$(field app failed_tree)" = none ]
    # not started later either
    rm "$DOCKER_MOCK_DIR/hook"
    refused "does not fit"
    cp "$T/right" "$FINDMNT_OUT"
  done
  # the same one is back: the confirmation still counts
  runs
}

@test "a directory that goes away during down is not created by the start" {
  moved
  refused "waiting for a confirmation"
  confirm
  during down "rmdir '$STACK_ROOT/app/data'"
  run gm run
  [ "$status" -eq 1 ]
  [ "$(calls)" = down ]
  [[ $output == *"changed during docker compose down: "*"this data is missing"* ]]
  [ ! -e "$STACK_ROOT/app/data" ]
}

@test "a mount that goes away or is replaced during up: the stack is taken down again" {
  mounts_change
  for other in gone swapped below; do
    for code in 0 1; do
      docker_script app up "$code"
      during up "cp '$T/$other' '$FINDMNT_OUT'"
      : >"$DOCKER_LOG"
      run gm run
      echo "$output"
      [ "$status" -eq 1 ]
      [ "$(calls)" = "down up down" ]
      [[ $output == *"app: failed: its data has changed during docker compose up, taken down again: moved here from"* ]]
      [ "$(field app status)" = failed ]
      [ "$(field app failed_tree)" = none ]
      [ -e "$STATE_DIR/moved/app" ]
      rm "$DOCKER_MOCK_DIR/hook"
      refused "does not fit"
      cp "$T/right" "$FINDMNT_OUT"
    done
  done
  docker_script app up 0
  # it says so if the containers may still run
  during up "cp '$T/gone' '$FINDMNT_OUT'"
  docker_script app down 0 1
  run gm run
  [[ $output == *"docker compose down failed as well, so its containers may still run"* ]]
  rm "$DOCKER_MOCK_DIR/hook"
  docker_script app down 0
  cp "$T/right" "$FINDMNT_OUT"
  runs
}

@test "a failed start of a moved stack whose data is still there is an ordinary failure" {
  mounts_change
  docker_script app up 1
  run gm run
  [ "$status" -eq 1 ]
  [ "$(calls)" = "down up" ]
  [[ $output == *"app: failed: docker compose up"* ]]
  [ "$(field app failed_tree)" != none ]
}

@test "with a secrets.env a change during the deployment does not show the paths" {
  moved
  touch "$STACK_ROOT/app/secrets.env"
  refused "waiting for a confirmation"
  confirm
  mounted "$STACK_ROOT/app/data ext4 /dev/private 33-disk /"
  cp "$FINDMNT_OUT" "$T/other"
  mounted
  for step in down up; do
    during "$step" "cp '$T/other' '$FINDMNT_OUT'"
    run gm run
    [ "$status" -eq 1 ]
    [[ $output == *"changed during docker compose $step"* ]]
    [[ $output != */dev/private* && $output != *"$STACK_ROOT/app/data"* ]]
    mounted
  done
}

@test "with real mounts: no unmount while the stack starts, a forced one is noticed" {
  real=$(PATH=${PATH#"$T/mocks:$BATS_TEST_DIRNAME/mocks:"} command -v findmnt)
  unshare -rm true 2>/dev/null || skip "needs user namespaces"
  moved
  printf '#!/usr/bin/env bash\necho 11-disk\n' >"$T/mocks/blkid"
  chmod +x "$T/mocks/blkid"
  ln -s "$real" "$T/mocks/findmnt"
  mkdir -p "$T/disk/data"
  # the volume is a directory as well, on a disk of its own
  mkdir -p "$T/disk/db" "$T/db"
  jq -n --arg d "$T/db" '{Driver: "local", Mountpoint: $d}' >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  data=$STACK_ROOT/app/data
  in_namespace() {
    run unshare -rm bash -euc 'mount --bind "$1/disk/data" "$2"; mount --bind "$1/disk/db" "$1/db"
      shift 2; "$@"' _ "$T" "$data" "$BATS_TEST_DIRNAME/../bin/gitmops" -c "$T/gitmops.conf" run
    echo "$output"
  }
  in_namespace
  [ "$status" -eq 1 ]
  confirm
  # in use between the last look and the end of "up"
  during up "umount '$data' 2>'$T/data.err' || true; umount '$T/db' 2>'$T/db.err' || true"
  in_namespace
  [ "$status" -eq 0 ]
  grep -q busy "$T/data.err"
  grep -q busy "$T/db.err"
  [ "$(field app status)" = ok ]
  # these the kernel does not refuse
  rm "$STATE_DIR/state/app.json" "$DOCKER_MOCK_DIR/hook"
  in_namespace
  confirm
  for how in "umount -l '$data'" "mount -t tmpfs tmpfs '$data'" "umount -l '$T/db'"; do
    during up "$how"
    in_namespace
    [ "$status" -eq 1 ]
    [[ $output == *"changed during docker compose up, taken down again"* ]]
  done
}

@test "volumes that docker mounts for running containers do not count below a path" {
  moved
  mounted
  refused "waiting for a confirmation"
  confirm
  mounted "$STACK_ROOT/app/data/docker/volumes/nfs/_data nfs4 nas:/x - /"
  echo "$STACK_ROOT/app/data/docker" >"$DOCKER_MOCK_DIR/-.info-root.out"
  runs
}

@test "a mount that only looks like a volume of docker counts" {
  moved
  mounted "$STACK_ROOT/app/data/volumes/archive/_data nfs4 nas:/archive - /"
  refused "waiting for a confirmation"
  confirm
  cp "$FINDMNT_OUT" "$T/right"
  mounted
  refused "does not fit"
  # also if docker does not name its directory
  docker_script - info 1
  cp "$T/right" "$FINDMNT_OUT"
  runs
}

@test "a confirmation is void when a mount below the path is gone" {
  moved
  mounted "$STACK_ROOT/app/data/media nfs4 nas:/media - /" "$STACK_ROOT/app/data/run tmpfs tmpfs - /"
  refused "waiting for a confirmation"
  confirm
  mounted
  refused "waiting for a confirmation (the one that is there does not fit"
  mounted "$STACK_ROOT/app/data/media nfs4 nas:/media - /"
  runs
}

@test "a squashfs below the path counts, installed snaps do not" {
  moved
  mounted "$STACK_ROOT/app/data/set squashfs /dev/mopstest-none - /"
  refused "cannot tell for sure which filesystem holds this data"
  mounted "$STACK_ROOT/app/data/set squashfs nas:/set - /"
  refused "waiting for a confirmation"
  confirm
  mounted
  refused "waiting for a confirmation (the one that is there does not fit"
  # a stack that mounts the whole host
  mounts app_db /
  mounted "/snap/core/1 squashfs /dev/loop1 - /" "/var/lib/snapd/snap/core/1 squashfs /dev/loop1 - /"
  refused "waiting for a confirmation"
  confirm
  mounted "/snap/core/2 squashfs /dev/loop2 - /"
  runs
}

@test "an overlay below the path cannot be confirmed, those of containers do not count" {
  moved
  refused "waiting for a confirmation"
  confirm
  mounted "$STACK_ROOT/app/data/db overlay overlay - /"
  refused "cannot tell for sure which filesystem holds this data"
  mounted "$STACK_ROOT/app/data/docker/overlay2/abc/merged overlay overlay - /" \
    "$STACK_ROOT/app/data/docker/rootfs/overlayfs/abc overlay overlay - /" \
    "$STACK_ROOT/app/data/io.containerd.runtime.v2.task/moby/abc/rootfs overlay overlay - /"
  runs
}

@test "with a secrets.env the message does not name the source of a filesystem" {
  moved
  echo PW=hunter2 >"$STACK_ROOT/app/secrets.env"
  echo '{"Name": "app_db", "Driver": "local", "Mountpoint": "/x", "Options": {"type": "nfs", "o": "addr=192.0.2.1",
    "device": ":/hunter2"}}' >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  mounted "$STACK_ROOT/app/data nfs4 nas:/hunter2 - /"
  refused "it will use: bind mount of service web, volume db of service web; if these hold"
  [[ $output != *hunter2* ]]
  run grep hunter2 "$LOGGER_LOG"
  [ "$status" -eq 1 ]
  refused "waiting for a confirmation"
  confirm
  # it still counts
  mounted
  refused "waiting for a confirmation (the one that is there does not fit"
}

@test "a mount that another one hides does not count" {
  moved
  mounted "$STACK_ROOT/app/data nfs4 nas:/export - /"
  refused "waiting for a confirmation"
  confirm
  mounted "$STACK_ROOT/app/data nfs4 nas:/export - /" "$STACK_ROOT xfs /dev/sdb1 22-disk /"
  refused "waiting for a confirmation (the one that is there does not fit"
  [[ $output == *"xfs /dev/sdb1"* ]]
}

@test "a moved stack does not start if its filesystem cannot be identified" {
  moved
  refused "waiting for a confirmation"
  confirm
  for mount in "ext4 /dev/mopstest-none - /" "overlay overlay - /" "fuse none - /" "autofs systemd-1 - /"; do
    mounted "$STACK_ROOT/app/data $mount"
    refused "cannot tell for sure which filesystem holds this data, so it cannot be confirmed: bind mount of service web ($STACK_ROOT/app/data on /data);"
  done
  echo broken >"$FINDMNT_OUT"
  refused "cannot tell for sure which filesystem"
  mounted
  runs
}

@test "a volume that is a bind mount in disguise is checked like one" {
  moved
  disk=$T/disk
  mkdir "$disk"
  jq -n --arg d "$disk" '{Name: "app_db", Driver: "local", Mountpoint: "/var/lib/docker/volumes/app_db/_data",
    Options: {type: "none", o: "bind", device: $d}}' >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  mounted "$disk nfs4 nas:/export - /"
  refused "stored on: ext4 /dev/vda1, nfs4 nas:/export;"
  confirm
  mounted
  refused "waiting for a confirmation (the one that is there does not fit"
  mounted "$disk nfs4 nas:/export - /"
  # its directory is gone: docker would only notice after "down"
  mv "$disk" "$T/gone"
  refused "this data is missing: volume db of service web"
  mv "$T/gone" "$disk"
  runs
}

@test "a volume that docker mounts itself needs no filesystem on the host" {
  moved
  echo '{"Name": "app_db", "Driver": "local", "Mountpoint": "/x", "Options": {"type": "nfs", "o": "addr=192.0.2.1,password=hunter2",
    "device": ":/export"}}' >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  refused "nfs :/export"
  [[ $output != *hunter2* ]]
  confirm
  sed -i 's/export/other/' "$DOCKER_MOCK_DIR/-.volume-inspect.out"
  refused "waiting for a confirmation (the one that is there does not fit"
  confirm
  # another server, with the same export
  sed -i 's/192.0.2.1/192.0.2.2/' "$DOCKER_MOCK_DIR/-.volume-inspect.out"
  refused "waiting for a confirmation (the one that is there does not fit"
  confirm
  # a password does not select anything
  sed -i 's/hunter2/hunter3/' "$DOCKER_MOCK_DIR/-.volume-inspect.out"
  runs
}

@test "a volume on a disk that docker mounts itself is known by the UUID of the disk" {
  moved
  echo '{"Name": "app_db", "Driver": "local", "Mountpoint": "/x", "Options": {"type": "ext4", "device": "/dev/sdb1"}}' \
    >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  disk() {
    printf '#!/usr/bin/env bash\n[[ ${!#} != /dev/sdb1 ]] || echo %s\n' "$1" >"$T/mocks/blkid"
    chmod +x "$T/mocks/blkid"
  }
  disk 22-disk
  refused "ext4 /dev/sdb1"
  confirm
  # another disk has this name now
  disk 33-disk
  refused "waiting for a confirmation (the one that is there does not fit"
  disk ""
  refused "cannot tell for sure which filesystem holds this data, so it cannot be confirmed: volume db of service web"
  disk 22-disk
  runs
}

@test "a mount at a path that ends in a newline counts, also behind a volume" {
  moved
  dir=$STACK_ROOT/app/data$'\n'
  mkdir "$dir"
  mounts app_db "$dir"
  one() {
    jq -n --arg t "$dir" --arg uuid "$1" '{filesystems: [{target: "/", fstype: "ext4", source: "/dev/vda1", uuid: "11-root",
      fsroot: "/", children: [{target: $t, fstype: "xfs", source: "/dev/sdb1", uuid: $uuid, fsroot: "/"}]}]}' >"$FINDMNT_OUT"
  }
  one 22-disk
  refused "xfs /dev/sdb1"
  confirm
  one 33-disk
  refused "waiting for a confirmation (the one that is there does not fit"
  one 22-disk
  runs
  # a volume that is a bind mount of that path
  rm -rf "${STATE_DIR:?}"
  mounts
  jq -n --arg d "$dir" '{Name: "app_db", Driver: "local", Mountpoint: "/x", Options: {type: "none", o: "bind", device: $d}}' \
    >"$DOCKER_MOCK_DIR/-.volume-inspect.out"
  refused "xfs /dev/sdb1"
  confirm
  one 33-disk
  refused "waiting for a confirmation (the one that is there does not fit"
}

@test "a volume that cannot be inspected is not confirmed" {
  moved
  docker_script - volume-inspect 1
  refused "cannot tell for sure which filesystem holds this data, so it cannot be confirmed: volume db of service web"
}

@test "with real mounts: another mount at the same path is another place" {
  real=$(PATH=${PATH#"$T/mocks:$BATS_TEST_DIRNAME/mocks:"} command -v findmnt)
  unshare -rm true 2>/dev/null || skip "needs user namespaces"
  # shellcheck source=bin/gitmops
  source "$BATS_TEST_DIRNAME/../bin/gitmops"
  mkdir -p "$T/disk/a" "$T/data dir"
  export -f storage_of mount_table
  # the filesystem below may have no UUID that can be read here
  printf '#!/usr/bin/env bash\necho 11-disk\n' >"$T/mocks/blkid"
  chmod +x "$T/mocks/blkid"
  ln -s "$real" "$T/mocks/findmnt"
  # shellcheck disable=SC2016 # for the inner shell
  T="$T" run unshare -rm bash -euc '
    cd "$T"
    storage_of "$T/data dir" >none
    mount --bind disk/a "data dir"
    storage_of "$T/data dir" >bind
    umount "data dir"
    storage_of "$T/data dir" >none2
    mount -t tmpfs tmpfs "data dir"
    storage_of "$T/data dir" >tmpfs
    cat none bind tmpfs
    cmp none none2
    grep -q "/disk/a$" bind
    grep -q "/data dir$" none
    grep -q "^boot " tmpfs'
  echo "$output"
  [ "$status" -eq 0 ]
}

# ---- cleaning up an orphan -------------------------------------------------

# cleanup: the command from the README, for the stack app
cleanup() {
  local block
  block=$(sed -n '/^  cd \/var\/lib\/gitmops$/,/^  ```$/p' "$BATS_TEST_DIRNAME/../README.md" | grep -v '```')
  [[ $block == *flock*orphan* ]]
  block=${block//<stack>/app}
  block=${block/<stack without dots>/app}
  block=${block/\/srv\/docker/$STACK_ROOT}
  bash -c "${block/\/var\/lib\/gitmops/$STATE_DIR}"
}

@test "the README command deletes the state file of an orphan" {
  add_stack app
  add_stack other
  commit_push init
  gm run
  rm -r "$WORK/hosts/host01/app"
  commit_push "remove app"
  gm run
  cleanup
  [ ! -e "$STATE_DIR/state/app.json" ]
}

@test "the README command keeps the state of an orphan that still has containers" {
  add_stack app
  add_stack other
  commit_push init
  gm run
  rm -r "$WORK/hosts/host01/app"
  commit_push "remove app"
  gm run
  # it came back and was removed again after the operator had taken it down
  echo "app $STACK_ROOT/app" >"$DOCKER_MOCK_DIR/-.ps.out"
  run cleanup
  [ "$status" -ne 0 ]
  [ -e "$STATE_DIR/state/app.json" ]
  # a backslash in the line before it, which some shells interpret
  printf '%s\n' 'x /srv/old\cache' "app $STACK_ROOT/app" >"$DOCKER_MOCK_DIR/-.ps.out"
  run cleanup
  [ "$status" -ne 0 ]
  [ -e "$STATE_DIR/state/app.json" ]
  # nothing is known about the containers
  rm "$DOCKER_MOCK_DIR/-.ps.out"
  docker_script - ps 1
  run cleanup
  [ "$status" -ne 0 ]
  [ -e "$STATE_DIR/state/app.json" ]
}

@test "the README command keeps the state of an adopted orphan that runs under another project name" {
  add_stack app
  add_stack other
  commit_push init
  mkdir -p "$STACK_ROOT/app" "$STACK_ROOT/other" "$T/elsewhere"
  gm adopt
  rm -r "$WORK/hosts/host01/app"
  commit_push "remove app"
  gm run
  [ "$(field app status)" = orphan ]
  # STACK_ROOT can be a link, and Compose records the path that was used
  ln -s "$STACK_ROOT" "$T/link"
  for dir in "$STACK_ROOT/app" "$STACK_ROOT/app/container.conf" "$T/link/app"; do
    printf '%s\n' "other $STACK_ROOT/other" "oldname $dir" "nodir " >"$DOCKER_MOCK_DIR/-.ps.out"
    run cleanup
    [ "$status" -ne 0 ]
    [[ $output == *"still there: oldname $dir"* && $output != *"still there: other"* ]]
    [ "$(field app status)" = orphan ]
  done
  # only others are left, also one whose directory starts with the same name
  printf '%s\n' "other $STACK_ROOT/other" "app2 $STACK_ROOT/app2" "x $T/elsewhere" "nodir " >"$DOCKER_MOCK_DIR/-.ps.out"
  cleanup
  [ ! -e "$STATE_DIR/state/app.json" ]
}

@test "an old state on the new host is an orphan after a run, whatever its status was" {
  add_stack app v1
  add_stack other v1
  commit_push init
  gm run
  move host01 host02
  for status in ok failed; do
    jq --arg s "$status" '.status = $s' "$STATE_DIR/state/app.json" >"$T/state.json"
    cp "$T/state.json" "$STATE_DIR/state/app.json"
    run cleanup
    [ "$status" -ne 0 ]
    gm run
    [ "$(field app status)" = orphan ]
  done
  cleanup
  mounts
  volumes "app_db "
  mkdir -p "$STACK_ROOT/app/data"
  move host02 host01
  refused "waiting for a confirmation"
}

@test "the README command keeps the state of a stack that came back in the meantime" {
  add_stack app v1
  add_stack other
  commit_push init
  gm run
  rm -r "$WORK/hosts/host01/app"
  commit_push "remove app"
  gm run
  [ "$(field app status)" = orphan ]
  add_stack app v2
  commit_push "app is back"
  # the run stays busy with the stack until the command has been started
  # shellcheck disable=SC2016 # for the hook
  printf '#!/usr/bin/env bash\n[[ "$1 $2" == "app up" ]] || exit 0\ntouch "%s"\nfor _ in $(seq 300); do [ ! -e "%s" ] || exit 0; sleep 0.1; done\nexit 1\n' \
    "$T/busy" "$T/release" >"$DOCKER_MOCK_DIR/hook"
  chmod +x "$DOCKER_MOCK_DIR/hook"
  gm run 3>&- &
  run_pid=$!
  for _ in $(seq 100); do
    [ ! -e "$T/busy" ] || break
    sleep 0.1
  done
  [ -e "$T/busy" ]
  [ "$(field app status)" = orphan ]
  cleanup 3>&- &
  cleanup_pid=$!
  sleep 0.5
  # it waits for the run
  kill -0 "$cleanup_pid"
  touch "$T/release"
  wait "$run_pid"
  # not with "run", which has no access to the child of this shell
  cleanup_status=0
  wait "$cleanup_pid" || cleanup_status=$?
  [ "$cleanup_status" -eq 1 ]
  [ "$(field app status)" = ok ]
  [ "$(field app tree)" = "$(git -C "$WORK" rev-parse HEAD:hosts/host01/app)" ]
}
