# SPDX-License-Identifier: GPL-3.0-or-later
# shellcheck shell=bash
# Run the shell commands of docs/temporary-paths.md as they are in the page.

PAGE="$BATS_TEST_DIRNAME/../docs/temporary-paths.md"

# block TEXT: the first sh block of the page that contains TEXT.
block() {
  awk -v text="$1" '
    /^ *```sh$/ { inside = 1; code = ""; next }
    /^ *```$/ { if (inside && index(code, text)) { printf "%s", code; found = 1; exit } inside = 0; next }
    inside { code = code $0 "\n" }
    END { exit !found }' "$PAGE"
}

# run_block TEXT [SED]: runs that block in this shell, changed by the sed script. Fails if
# the page has no such block.
run_block() {
  local code
  code=$(block "$1") || {
    echo "no block with: $1"
    return 1
  }
  eval "$(sed "${2:-}" <<<"$code")"
}
