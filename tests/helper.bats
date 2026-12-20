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
