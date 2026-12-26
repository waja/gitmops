# SPDX-License-Identifier: GPL-3.0-or-later
# Shared setup for the bats tests. Everything lives under /tmp/mopstest.

# /tmp is shared, so do not trust a pre-existing /tmp/mopstest blindly: it must be a
# real directory (not a symlink), owned by the user running the tests, and not writable by others.
# Usage: mopstest_root DIR
mopstest_root() {
  local root=$1 st owner mode
  if [[ ! -e $root && ! -L $root ]]; then
    # Another test process may create it first: that is fine, but the checks
    # below still run on whatever is there.
    mkdir -m 700 "$root" 2>/dev/null || true
  fi
  if [[ -L $root || ! -d $root ]]; then
    echo "$root must be a real directory, not a symlink" >&2
    return 1
  fi
  st=$(stat -c '%u %a' "$root")
  read -r owner mode <<<"$st"
  if ((owner != EUID)); then
    echo "$root is owned by uid $owner, expected $EUID" >&2
    return 1
  fi
  if ((8#$mode & 8#022)); then
    echo "$root is writable by group or others (mode $mode); run: chmod 700 $root" >&2
    return 1
  fi
}

setup() {
  # A T from the caller's environment must never reach teardown's rm -rf, not
  # even if the check below fails.
  unset T
  mopstest_root /tmp/mopstest
  T=$(mktemp -d -p /tmp/mopstest)
  export T
  export PATH="$T/mocks:$BATS_TEST_DIRNAME/mocks:$PATH"
  export LOGGER_LOG="$T/journal.log"
  export DOCKER_LOG="$T/docker.log"
  export DOCKER_MOCK_DIR="$T/docker-mock"
  export FINDMNT_OUT="$T/findmnt.json"
  mkdir -p "$DOCKER_MOCK_DIR" "$T/mocks"
  # gitmops calls compose with a clean environment, so the mock needs its paths from here.
  cat >"$T/mocks/docker" <<FAKE
#!/usr/bin/env bash
export DOCKER_LOG="$DOCKER_LOG" DOCKER_MOCK_DIR="$DOCKER_MOCK_DIR"
exec $(printf '%q' "$BATS_TEST_DIRNAME/mocks/docker") "\$@"
FAKE
  chmod +x "$T/mocks/docker"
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
  # Only remove what this setup allocated.
  # Exactly one plain directory name below the root: no "..", no trailing slash.
  if [[ -n ${T:-} && $T =~ ^/tmp/mopstest/[^/.][^/]*$ ]]; then
    rm -rf -- "$T"
  fi
}

gm() {
  "$BATS_TEST_DIRNAME/../bin/gitmops" -c "$T/gitmops.conf" "$@"
}

# add_stack NAME [CONTENT]: write a stack (with an empty production.yml) into the working copy of the stacks repo
add_stack() {
  mkdir -p "$WORK/hosts/host01/$1/container.conf"
  printf '%s\n' "${2:-v1}" >"$WORK/hosts/host01/$1/container.conf/docker-compose.yml"
  : >"$WORK/hosts/host01/$1/container.conf/production.yml"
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

# gmfn FUNCTION [ARGS]: call one function of bin/gitmops with the test config loaded.
gmfn() {
  bash -c 'source "$1"; CONFIG_FILE=$2; shift 2; load_config; "$@"' _ \
    "$BATS_TEST_DIRNAME/../bin/gitmops" "$T/gitmops.conf" "$@"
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
