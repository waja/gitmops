# SPDX-License-Identifier: GPL-3.0-or-later
# Shared setup for the bats tests. Everything lives under /tmp/mopstest.

setup() {
  mkdir -p /tmp/mopstest
  T=$(mktemp -d -p /tmp/mopstest)
  export T
  export PATH="$BATS_TEST_DIRNAME/mocks:$PATH"
  export LOGGER_LOG="$T/journal.log"
  export DOCKER_LOG="$T/docker.log"
  export DOCKER_MOCK_DIR="$T/docker-mock"
  mkdir -p "$DOCKER_MOCK_DIR"
  : >"$DOCKER_LOG"
  export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.org
  export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.org
  ORIGIN="$T/origin.git"
  WORK="$T/work"
  STACK_ROOT="$T/srv"
  STATE_DIR="$T/state"
  git init -q --bare -b main "$ORIGIN"
  git clone -q "$ORIGIN" "$WORK" 2>/dev/null
  mkdir -p "$STACK_ROOT"
  cat >"$T/gitmops.conf" <<CONF
REPO_URL="$ORIGIN"
BRANCH="main"
STACK_ROOT="$STACK_ROOT"
STATE_DIR="$STATE_DIR"
HOST_NAME="host01"
CONF
  # gitmops refuses config files that group or others can write.
  chmod 600 "$T/gitmops.conf"
}

teardown() {
  rm -rf "$T"
}

gm() {
  "$BATS_TEST_DIRNAME/../bin/gitmops" -c "$T/gitmops.conf" "$@"
}

# add_stack NAME [CONTENT]: write a stack into the working copy of the stacks repo
add_stack() {
  mkdir -p "$WORK/hosts/host01/$1/container.conf"
  printf '%s\n' "${2:-v1}" >"$WORK/hosts/host01/$1/container.conf/docker-compose.yml"
}

# commit_push MESSAGE: commit everything in the working copy and push to origin
commit_push() {
  git -C "$WORK" add -A
  git -C "$WORK" commit -qm "$1"
  git -C "$WORK" push -q origin HEAD:main
}

# Present stack directories on the "host", as a running host would have them.
host_has() {
  mkdir -p "$STACK_ROOT/$1/data"
}

# Listing of everything under $T except the journal mock, for before/after checks.
snapshot() {
  find "$T" -path "$LOGGER_LOG" -prune -o -printf '%p %s %T@\n' | sort
}

# docker_script STACK SUBCOMMAND CODE...: script the exit codes of the fake docker.
# STACK "*" applies to every stack. Each call consumes one code, the last repeats.
docker_script() {
  local stack=$1 sub=$2 name
  shift 2
  name=$sub
  [[ $stack == '*' ]] || name=$stack.$sub
  printf '%s\n' "$@" >"$DOCKER_MOCK_DIR/$name"
}
