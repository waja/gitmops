#!/usr/bin/env bats
# SPDX-License-Identifier: GPL-3.0-or-later
# The example stacks repository has to follow the rules it documents.
load test_helper

EXAMPLE="$BATS_TEST_DIRNAME/fixtures/stacks-repo"

@test "example repo: gitmops accepts every stack, in the documented order" {
  cp -r "$EXAMPLE/." "$WORK/"
  commit_push "example"
  gm adopt
  run gm dry-run
  [ "$status" -eq 0 ]
  [ "$output" = "traefik: would deploy (new)
watchtower: would deploy (new)
database: would deploy (new)
whoami: would deploy (new)" ]
}

@test "example repo: every stack on every host has both compose files" {
  local d n=0
  for d in "$EXAMPLE"/hosts/*/*; do
    [ -f "$d/container.conf/docker-compose.yml" ]
    [ -f "$d/container.conf/production.yml" ]
    n=$((n + 1))
  done
  [ "$n" -gt 0 ]
}

# "stack service image label" of every service, merged from both compose files.
example_services() {
  local dir
  for dir in "$EXAMPLE"/hosts/*/*/container.conf; do
    awk -v stack="${dir#"$EXAMPLE"/hosts/}" '
      /^[^ #]/ { section = $1 }
      section == "services:" && /^  [^ #]/ { name = $1; if (!(name in image)) image[name] = "none" }
      section == "services:" && $1 == "image:" { image[name] = $2 }
      section == "services:" && $1 == "com.centurylinklabs.watchtower.enable:" { label[name] = $2 }
      END { for (n in image) print stack, n, image[n], (label[n] == "\"true\"" ? "yes" : "no") }
    ' "$dir/docker-compose.yml" "$dir/production.yml"
  done
}

@test "example repo: only services with the Watchtower label use a moving tag" {
  local stack service image label moving=0
  while read -r stack service image label; do
    echo "$stack $service $image label=$label"
    # Not even a moving tag goes without a minor version.
    [[ $image =~ :v?[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]
    if [[ ! $image =~ :v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      moving=$((moving + 1))
      [ "$label" = yes ]
    fi
  done < <(example_services)
  [ "$moving" -gt 0 ]
}

@test "example repo: no secrets.env is committed" {
  run find "$EXAMPLE" -name 'secrets.env*'
  [ -z "$output" ]
}

@test "example repo: renovate.json is valid and the database rule comes last" {
  jq -e '.packageRules[-1] | .automerge == false and (.matchPackageNames[0] | contains("mariadb"))' \
    "$EXAMPLE/renovate.json"
}

@test "example repo: a newer minor version does not hide a patch update" {
  # by default Renovate proposes only the newest version that is not a major one
  jq -e '.separateMinorPatch == true' "$EXAMPLE/renovate.json"
}

@test "example repo: the Renovate file pattern covers every production.yml" {
  local pattern files
  pattern=$(jq -r '."docker-compose".managerFilePatterns[0]' "$EXAMPLE/renovate.json")
  # Renovate treats "/.../" as a regular expression, matched against the path in the repo.
  [[ $pattern == /*/ ]]
  pattern=${pattern#/}
  pattern=${pattern%/}
  files=$(cd "$EXAMPLE" && find hosts -name production.yml)
  [ -n "$files" ]
  jq -Rne --arg p "$pattern" '[inputs | test($p)] | all' <<<"$files"
}

# Needs Renovate itself, so CI skips it. To run it, with a Node.js version that
# Renovate supports: npm install -g renovate
@test "example repo: Renovate finds an image in production.yml" {
  command -v renovate >/dev/null || skip "renovate is not installed"
  cp -r "$EXAMPLE/." "$WORK/"
  printf 'services:\n  extra:\n    image: example/extra:1.2.3\n' \
    >"$WORK/hosts/host01/database/container.conf/production.yml"
  git -C "$WORK" add -A
  (cd "$WORK" && RENOVATE_BASE_DIR="$T/renovate" LOG_LEVEL=debug LOG_FORMAT=json \
    renovate --platform=local --dry-run=extract) >"$T/renovate.log"
  jq -se '[.[] | select(.msg == "Extracted dependencies")
    | .packageFiles["docker-compose"][]
    | select(.packageFile == "hosts/host01/database/container.conf/production.yml")
    | .deps[] | "\(.depName):\(.currentValue)"] == ["example/extra:1.2.3"]' "$T/renovate.log"
}
