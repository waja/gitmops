<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# AGENTS.md

The global guidelines in
[waja/waja/AGENTS.md](https://github.com/waja/waja/blob/main/AGENTS.md)
apply to this repository. Before making changes, retrieve and read the
current central `AGENTS.md`; the link alone does not load its instructions.

This file only adds project-specific details.

## Project

gitmops is a small pull-based reconciler for Docker Compose stacks. A systemd
timer runs it on each host. It compares a Git repository (the desired state)
with the deployed stacks, redeploys changed stacks, checks that the containers
are healthy afterwards, rolls back on failure and reports via journal, Icinga,
mail and optionally Pushover.

It is not a Docker orchestrator, a management platform or a replacement for
Portainer or Komodo. There is deliberately no web UI, no database and no
daemon: plain Bash plus systemd.

Always write the name as `gitmops` (lowercase, ASCII).

## Layout

- `bin/` – `gitmops` (reconciler) and `check_gitmops` (Icinga plugin)
- `etc/` – example configuration and secrets template
- `systemd/` – `gitmops.service` and `gitmops.timer`
- `install.sh` – copies files into place, never enables units
- `tests/` – bats unit tests with a fake `docker`, `integration.sh`, fixtures
- `docs/` – documentation and `open-questions.md`

## Validation

- `shellcheck` must report no findings for all shell scripts.
- `bats tests/` runs the unit tests against a fake `docker` in `PATH`.
- `tests/integration.sh` runs against real Docker. It only touches resources
  prefixed `mopstest-` and uses temporary directories under `/tmp/mopstest/`.
- `--help` and `dry-run` must never change anything.

## Branching and versioning

- `master` contains only published releases, `development` is the default
  integration branch. Work happens on short-lived branches with a Draft pull
  request against `development`.
- Pull requests into `master` must come from `development` of this repository.
  The `release-source` check enforces that. It runs on `pull_request_target`,
  so the workflow comes from the default branch and a pull request cannot
  change it; it must never check out or execute pull request code.
- Versioning follows Semantic Versioning 2.0.0 (`MAJOR.MINOR.PATCH`).

## Security

- Treat everything in this repository as publicly visible, whatever its current
  visibility setting. That covers code, docs, commit messages, issues and pull
  requests, test fixtures, example configs and Git history. History cannot be
  cleaned up afterwards; whatever was committed counts as published. When in
  doubt, ask before committing, and check `git diff --staged` for private data
  before every commit.
- Do not commit real hostnames, domains, IP addresses, email addresses,
  credentials, tokens, keys or real stack configuration. Use placeholders such
  as `example.org`, `host01`, `192.0.2.0/24` and `user@example.org`.
- The reconciler does not touch a stack's `data/` directory. The only exceptions
  are the opt-in per-stack copy of `data/` between `down` and `up` (read only)
  and the manual restore `gitmops rollback <stack> --with-data` (the only write
  into `data/`). Sync, deploy, automatic rollback, `retry`, `dry-run` and the
  timer never write to `data/`. The reconciler never writes
  `secrets.env`; it only passes the path to Compose.
- The optional veto hook is a local script. Its path comes only from the local
  config file, never from the stacks repository, the environment or a stack
  file, and it must pass the same permission checks as the config file.
- Never print secrets to the journal, mail or console.

## Language and tone

Everything in the repository is English. Messages and logs are factual and
precise. Humour is limited to the README, the tagline and `--help`.

The one exception is `CLAUDE.md`, the maintainer's working briefing for Claude
Code, which is written in German. The exception covers only that file; code,
documentation, commit messages, issues and pull requests stay English.

## License

GPL-3.0-or-later, see `LICENSE`. Files that can carry comments start with
`SPDX-License-Identifier: GPL-3.0-or-later` (below the shebang in scripts). No
copyright lines are added.
