#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# The test helper must not trust a hijacked or sloppy /tmp/mopstest.

load test_helper

@test "a missing test root is created with mode 700" {
  mopstest_root "$T/root"
  [ "$(stat -c %a "$T/root")" = 700 ]
}

@test "a good existing test root is accepted" {
  mkdir -m 700 "$T/root"
  mopstest_root "$T/root"
}

@test "a symlink as test root is refused" {
  mkdir -m 700 "$T/real"
  ln -s "$T/real" "$T/root"
  run mopstest_root "$T/root"
  [ "$status" -ne 0 ]
  [[ $output == *"symlink"* ]]
}

@test "a file as test root is refused" {
  : >"$T/root"
  run mopstest_root "$T/root"
  [ "$status" -ne 0 ]
}

@test "a test root writable by group or others is refused" {
  mkdir "$T/root"
  chmod 775 "$T/root"
  run mopstest_root "$T/root"
  [ "$status" -ne 0 ]
  [[ $output == *"chmod 700"* ]]
  chmod 757 "$T/root"
  run mopstest_root "$T/root"
  [ "$status" -ne 0 ]
}

@test "a test root owned by someone else is refused" {
  [ "$(id -u)" -eq 0 ] || skip "needs root to create a directory owned by another user"
  mkdir -m 700 "$T/root"
  chown 65534 "$T/root"
  run mopstest_root "$T/root"
  [ "$status" -ne 0 ]
  [[ $output == *"owned by uid"* ]]
}

@test "a root-owned directory is refused for a normal user" {
  [ "$(id -u)" -ne 0 ] || skip "only meaningful for a normal user"
  run mopstest_root /usr
  [ "$status" -ne 0 ]
  [[ $output == *"owned by uid 0"* ]]
}

@test "an inherited T is not deleted when the test root check fails" {
  mkdir "$T/victim"
  echo keep >"$T/victim/file"
  run env VICTIM="$T/victim" HELPER="$BATS_TEST_DIRNAME/test_helper.bash" bash -c '
    set -e
    source "$HELPER"
    mopstest_root() { return 1; }
    export T=$VICTIM
    trap teardown EXIT
    setup'
  [ "$status" -ne 0 ]
  [ "$(cat "$T/victim/file")" = keep ]
}

@test "teardown only removes one plain directory directly below /tmp/mopstest" {
  # A fake rm records its arguments, so nothing real is at risk.
  try() {
    env HELPER="$BATS_TEST_DIRNAME/test_helper.bash" VALUE="$1" bash -c '
      source "$HELPER"
      rm() { echo "rm $*"; }
      T=$VALUE
      teardown'
  }
  for bad in /tmp/mopstest /tmp/mopstest/ /tmp/mopstest/../x /tmp/mopstest/.hidden \
    /tmp/mopstest/a/b /tmp/mopstest/a/ /tmp/other/x /etc ""; do
    run try "$bad"
    [ "$status" -eq 0 ]
    [ -z "$output" ] || {
      echo "removed ${bad@Q}: $output"
      false
    }
  done
  run try /tmp/mopstest/tmp.abc123
  [ "$output" = "rm -rf -- /tmp/mopstest/tmp.abc123" ]
}

@test "a test root created by someone else in the meantime is still checked" {
  # Like bats, run with errexit. The fake mkdir loses the race: the directory
  # appears, but mkdir reports failure.
  race() {
    env HELPER="$BATS_TEST_DIRNAME/test_helper.bash" MODE="$1" DIR="$2" bash -c '
      set -e
      source "$HELPER"
      mkdir() { command mkdir -m "$MODE" "${@: -1}"; return 1; }
      mopstest_root "$DIR"'
  }
  run race 700 "$T/raced"
  [ "$status" -eq 0 ]
  run race 777 "$T/raced2"
  [ "$status" -ne 0 ]
  [[ $output == *"writable by group or others"* ]]
}
